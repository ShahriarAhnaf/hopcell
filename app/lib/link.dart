// HopCell's own part of the connection: what a HopCell radio or tower says beyond MeshCore's protocol
// (frames 0xC0 and up). Voice, files, live talk, typed commands and firmware updates. The other half is
// Handset::from_app and TowerPanel::from_app in core/src/handset.cpp. MeshCore's part is radio/radio.dart.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_pcm_sound/flutter_pcm_sound.dart';
import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';

import 'files.dart';
import 'opus.dart';
import 'radio/frames.dart';
import 'radio/radio.dart';

const int winternetPublic = 8;
const int firstGroup = 9;
const List<String> levelNames = ['No key', 'User', 'Announcer', 'Broadcaster', 'Operator', 'Admin'];

/// Firmware's version is the date and that day's release number, sent as one whole number: 2026122701 is
/// 2026.12.27-1. The first releases had plain numbers, 1 to 8. The same as version_name() in core/src/update.cpp.
String firmwareName(int n) {
  if (n < 1000000000) return '$n';
  String two(int x) => '${x % 100}'.padLeft(2, '0');
  return '${n ~/ 1000000}.${two(n ~/ 10000)}.${two(n ~/ 100)}-${n % 100}';
}

class RadioStatus {
  final bool connected, transmits, hasOwner, hasKey, lora, updateReady, automatic, updateWaiting, isTower;
  final int level, percent, version, millivolts, selected;
  final String tower, readings;

  RadioStatus(Uint8List f)
    : isTower = f[3] == 0xFF,
      connected = f[2] & 1 != 0,
      transmits = f[2] & 2 != 0,
      hasOwner = f[2] & 4 != 0,
      hasKey = f[2] & 8 != 0,
      lora = f[2] & 16 != 0,
      updateReady = f[2] & 32 != 0,
      automatic = f[2] & 64 != 0,
      updateWaiting = f[3] != 0xFF && f[2] & 128 != 0,
      level = f[3] == 0xFF ? 0 : f[3],
      percent = f[4],
      version = ByteData.sublistView(f).getUint32(5, Endian.little),
      millivolts = ByteData.sublistView(f).getUint16(9, Endian.little),
      selected = f[11],
      tower = _split(f).$1,
      readings = _split(f).$2;

  static (String, String) _split(Uint8List f) {
    final z = f.indexOf(0, 12);
    if (z < 0) return (utf8.decode(f.sublist(12), allowMalformed: true), '');
    return (utf8.decode(f.sublist(12, z), allowMalformed: true), utf8.decode(f.sublist(z + 1), allowMalformed: true));
  }
}

/// Something that can be wired to the radio's pins.
class WiredPart {
  final String name, title, option, current;
  final List<String> wires;
  WiredPart(this.name, this.title, this.wires, this.option, this.current);
  List<int> get numbers => current.isEmpty ? [] : current.split(' ').skip(1).map(int.parse).toList();
}

class Signal {
  final int method, quality, rssi, age;
  final double? snr;
  final String id, name;
  Signal(Uint8List f)
    : method = f[1],
      quality = f[2],
      rssi = ByteData.sublistView(f).getInt8(3),
      snr = f[4] == 127 ? null : ByteData.sublistView(f).getInt8(4) / 4,
      age = f[5] | f[6] << 8,
      id = latin1.decode(f.sublist(7, f.indexOf(0, 7))),
      name = utf8.decode(f.sublist(f.indexOf(0, 7) + 1), allowMalformed: true);
}

class ReadyMessage {
  final int number;
  final int type; // 0: empty
  final String to, text;
  ReadyMessage(this.number, this.type, this.to, this.text);

  /// What the radio's own command needs to find the same place again.
  String get target => type == 4 || type == 5 ? 'mesh $to' : to;
}

class Recording {
  final String id;
  final Uint8List idBytes, from;
  final int place, seconds;
  final bool emergency, mine;
  final DateTime sent;
  final Uint8List sound;
  int have;
  int state; // mine: as the radio reports it. Others': 3 once played
  bool seen; // its conversation was open since it came
  final int? hops; // towers it came through
  Recording({
    required this.id,
    required this.idBytes,
    required this.from,
    required this.place,
    required this.seconds,
    required this.emergency,
    required this.mine,
    required this.sent,
    required this.sound,
    this.have = 0,
    this.state = 0,
    this.seen = false,
    this.hops,
  });
  bool get complete => have == sound.length;
  bool get unseen => complete && !mine && !seen && state != 3;
}

/// A typed line that the radio hasn't finished answering.
class _Typed {
  final bool secret; // the answer holds a key
  final said = <String>[];
  final done = Completer<void>();
  _Typed({this.secret = false});
}

/// Everything a HopCell radio can do beyond MeshCore's protocol. It only talks to
/// radios that say they are HopCell, so MeshCore radios never notice it.
class HopCellLink extends ChangeNotifier {
  static final HopCellLink instance = HopCellLink._();
  HopCellLink._();

  final MeshRadio radio = MeshRadio.instance;
  bool isHopCell = false;
  bool _wasConnected = false;
  RadioStatus? status;
  final List<String> lines = [];
  final Map<String, (bool here, int level)> people = {};
  List<WiredPart> devices = [];
  List<ReadyMessage> ready = []; // one for each place of the rotary switch, the empty ones too
  List<ReadyMessage> get written => [for (final m in ready) if (m.type != 0) m];
  List<int> freePins = [];
  final List<Recording> recordings = [];
  String? emergencyFrom;
  bool emergencyOpen = false;
  final _done = StreamController<(int, bool)>.broadcast();
  final _uploaded = StreamController<Uint8List>.broadcast();

  StreamSubscription<Uint8List>? _frames;

  /// Once, when the app starts.
  Future<void> attach() async {
    listen();
    await _load();
    await _loadFiles();
  }

  void listen() {
    unawaited(_frames?.cancel());
    _frames = radio.frames.listen(_take);
    radio.onEvent = event;
    radio.removeListener(_look);
    radio.addListener(_look);
  }

  void _look() {
    if (_wasConnected && !radio.isOn) {
      isHopCell = false;
      status = null;
      devices = [];
      ready = [];
      voiceMost = 30;
      fileMost = maxFile;
      people.clear();
      _typed.clear();
      _part.clear();
      _file = null;
      updateProgress = null;
      sendingFile = null;
      _pulling?.cancel();
      event('Radio disconnected');
      notifyListeners();
    } else if (!_wasConnected && radio.isOn) {
      _typing = Future.value(); // a line that got stuck in the last connection must not hold up this one
      event('Radio connected');
    }
    _wasConnected = radio.isOn;
  }

  // --- App events, for bug reports. Never names, keys, places or messages. ---
  final List<String> events = [];
  void event(String s) {
    final t = DateTime.now().toUtc().toIso8601String().substring(11, 19);
    events.add('$t  $s');
    if (events.length > 150) events.removeAt(0);
  }

  // --- Frames ---
  Future<void> _send(List<int> b) => radio.send(b);

  Future<bool> _ask(List<int> b) async {
    final answer = _done.stream.firstWhere((d) => d.$1 == b[0]).timeout(const Duration(seconds: 8), onTimeout: () => (b[0], false));
    await _send(b);
    return (await answer).$2;
  }

  /// The lines the radio is still busy with, oldest first. It does them one by one, and says after each that it
  /// is done (0xDF). So whatever it says belongs to the first one here, also if two pages ask at the same time.
  final _typed = <_Typed>[];
  int _heardLines = 0; // to see whether it is still talking
  Future<void> _typing = Future.value();

  /// Setup lines are longer than one Bluetooth message. Their parts must not mix with those of another line.
  Future<void> _line(String line, _Typed t) {
    final sent = _typing.then((_) async {
      var b = utf8.encode(line);
      while (b.length > 160) {
        await _send([0xCB, ...b.sublist(0, 160)]);
        b = b.sublist(160);
      }
      _typed.add(t);
      try {
        await _send([0xC1, ...b]);
      } catch (_) {
        _typed.remove(t);
        rethrow;
      }
    });
    _typing = sent.catchError((Object _) {});
    return sent;
  }

  Future<void> command(String line) async {
    if (!isHopCell) return;
    try {
      await _line(line, _Typed());
    } catch (e) {
      event('Command not sent: ${e.runtimeType}');
    }
  }

  /// Runs a command and returns what the radio said to it.
  /// The answer to a [secret] one holds a key: it doesn't stay in the command line's list.
  /// Nothing said means no answer. That includes a radio that is just gone, so a page never has to catch that.
  Future<List<String>> ask(String line, {bool secret = false}) async {
    if (!isHopCell) return [];
    final t = _Typed(secret: secret);
    try {
      await _line(line, t);
    } catch (e) {
      event('Command not sent: ${e.runtimeType}');
      return [];
    }
    // A network with many people is a long answer: wait for as long as something still comes.
    for (var had = -1; !t.done.isCompleted && had != _heardLines;) {
      had = _heardLines;
      await t.done.future.timeout(const Duration(seconds: 8), onTimeout: () {});
    }
    // Silence: what was asked before this one gets no answer either.
    final at = _typed.indexOf(t);
    if (at >= 0) _typed.removeRange(0, at + 1);
    return t.said;
  }

  /// What the joined networks agreed on (networks.dart).
  int voiceMost = 30, fileMost = maxFile;
  void Function(String text)? onNews;
  final _part = BytesBuilder();

  /// Why the radio isn't on the network (0: it is), and the nearest tower's signal.
  int registration = 5, bars = 0, rssi = 0, meterMethod = 1;
  bool hasKey = false;
  List<Signal> heard = [];
  final List<Signal> _hearing = [];
  Future<void> listenAround() async {
    if (!isHopCell) return;
    _hearing.clear();
    if (await _ask([0xC4])) {
      heard = List.of(_hearing)..sort((a, b) => a.method != b.method ? a.method - b.method : b.rssi - a.rssi);
      notifyListeners();
    }
  }

  Future<void> refresh() async {
    if (!isHopCell) return;
    devices = [];
    ready = [];
    await _ask([0xC7]);
    await _ask([0xC8]);
  }

  void _take(Uint8List f) {
    if (f.isEmpty) return;
    try {
      switch (f[0]) {
        case 13:
          isHopCell = latin1.decode(f).contains('HopCell');
          if (isHopCell) {
            _greet?.cancel();
            _greet = Timer(const Duration(milliseconds: 700), () async {
              try {
                await _send([0xC0]);
                await command('time ${DateTime.now().millisecondsSinceEpoch ~/ 1000}');
                await Future<void>.delayed(const Duration(seconds: 3));
                await refresh();
              } catch (e) {
                event('Greeting failed: ${e.runtimeType}');
              }
            });
          }
        case 0xD0:
          final was = status;
          status = RadioStatus(f);
          if (was == null) event('HopCell firmware ${firmwareName(status!.version)}${status!.isTower ? ', tower' : ''}');
          if (was != null && was.connected != status!.connected && !status!.isTower) event(status!.connected ? 'Tower found' : 'Tower lost');
          notifyListeners();
        case 0xDC:
          _part.add(f.sublist(1));
        case 0xD1:
          _part.add(f.sublist(1));
          final said = utf8.decode(_part.takeBytes(), allowMalformed: true);
          if (said.startsWith('news|')) return onNews?.call(said.substring(5));
          _heardLines++;
          final asked = _typed.firstOrNull;
          asked?.said.add(said);
          if (asked != null && asked.secret) return;
          lines.add(said);
          if (lines.length > 400) lines.removeAt(0);
          notifyListeners();
        case 0xDF:
          if (f.length > 2 && f[1] == 0xC1 && _typed.isNotEmpty) {
            _heardLines++;
            _typed.removeAt(0).done.complete();
          }
          if (f.length > 2) _done.add((f[1], f[2] != 0));
        case 0xD2:
          _recordingStart(f);
        case 0xD3:
          _recordingPart(f);
        case 0xD4:
          final id = hex(f.sublist(1, 9));
          for (final r in recordings) {
            if (r.id == id && r.mine) { r.state = f[9]; unawaited(_save(r)); }
          }
          for (final x in files) {
            if (x.id == id && x.mine) { x.state = f[9]; unawaited(_saveFile(x)); }
          }
          notifyListeners();
        case 0xD5:
          final n = f[12];
          speaking = utf8.decode(f.sublist(13, 13 + n), allowMalformed: true);
          _speakingUntil = DateTime.now().add(const Duration(seconds: 2));
          unawaited(player.play(Opus.instance.decode(f.sublist(13 + n)), queue: true));
          notifyListeners();
        case 0xD6:
          emergencyOpen = f[1] == 1;
          emergencyFrom = utf8.decode(f.sublist(3), allowMalformed: true);
          if (f[1] == 2) helperComing = f[2] != 0 ? emergencyFrom : helperComing;
          notifyListeners();
        case 0xD7:
          _uploaded.add(f);
        case 0xD8:
          _describe(f);
        case 0xD9:
          people[hex(f.sublist(1, 33))] = (f[33] != 0, f[34]);
          notifyListeners();
        case 0xDB:
          registration = f[1];
          hasKey = f[2] != 0;
          meterMethod = f[3];
          bars = f[4];
          rssi = ByteData.sublistView(f).getInt8(5);
          notifyListeners();
        case 0xDA:
          _hearing.add(Signal(f));
        case 0xE0 when f.length == 10 && f[9] > 0: // of the recording or file that comes next
          _hops = (hex(f.sublist(1, 9)), f[9]);
        case 0xDD:
          _fileOffered(f);
        case 0xDE:
          _filePart(f);
        case 0xCA:
          unawaited(_updateStep(f));
      }
    } catch (e) {
      event('Bad frame ${f[0]}: ${e.runtimeType}');
    }
  }

  Timer? _greet;
  String? helperComing;
  String speaking = '';
  DateTime _speakingUntil = DateTime(2000);
  bool get someoneSpeaking => DateTime.now().isBefore(_speakingUntil);

  void _describe(Uint8List f) {
    if (f[1] == 0) {
      final p = utf8.decode(f.sublist(2), allowMalformed: true).split('|');
      if (p.length >= 5) devices = [...devices.where((d) => d.name != p[0]), WiredPart(p[0], p[1], p[2].split(','), p[3], p[4])];
    } else if (f[1] == 0xFF) {
      freePins = utf8.decode(f.sublist(2)).split(',').map(int.parse).toList();
    } else {
      final z = f.indexOf(0, 3);
      final m = ReadyMessage(f[1], f[2], utf8.decode(f.sublist(3, z), allowMalformed: true), utf8.decode(f.sublist(z + 1), allowMalformed: true));
      ready = [...ready.where((x) => x.number != m.number), m]..sort((a, b) => a.number - b.number);
    }
    notifyListeners();
  }

  String nameOf(Uint8List key) {
    if (_same(key, radio.myKey)) return 'You';
    return radio.contact(hex(key))?.name ?? 'Unknown';
  }

  String placeName(int place) {
    if (place == winternetPublic) return 'Public';
    for (final c in radio.channels) {
      if (c.number == place) return c.name;
    }
    return 'Group';
  }

  (String, int)? _hops;
  int? _hopsOf(String id) => _hops?.$1 == id ? _hops!.$2 : null;

  // --- Recordings ---
  void _recordingStart(Uint8List f) {
    final d = ByteData.sublistView(f);
    final size = d.getUint32(49, Endian.little);
    if (f.length != 53 || size > Opus.maxBytes) return;
    final id = hex(f.sublist(1, 9));
    final known = recordings.where((r) => r.id == id && r.complete).firstOrNull;
    if (known != null) {
      if (!known.mine) unawaited(_confirm(known)); // the radio offers it until it knows we have it
      return;
    }
    recordings.removeWhere((r) => r.id == id);
    recordings.add(
      Recording(
        id: id,
        idBytes: f.sublist(1, 9),
        from: f.sublist(9, 41),
        place: f[41],
        seconds: f[43],
        emergency: f[44] != 0,
        mine: false,
        sent: DateTime.fromMillisecondsSinceEpoch(d.getUint32(45, Endian.little) * 1000),
        sound: Uint8List(size),
        hops: _hopsOf(id),
      ),
    );
    // Only the ones that never came completely: the others stay until the person erases them.
    final half = recordings.where((r) => !r.complete).toList();
    if (half.length > 20) recordings.remove(half.first);
  }

  void _recordingPart(Uint8List f) {
    final id = hex(f.sublist(1, 9));
    final at = ByteData.sublistView(f).getUint32(9, Endian.little);
    for (final r in recordings) {
      if (r.id != id || r.mine || at != r.have || at + f.length - 13 > r.sound.length) continue;
      r.sound.setAll(at, f.sublist(13));
      r.have += f.length - 13;
      if (r.complete) {
        event('Recording received');
        unawaited(_confirm(r));
        notifyListeners();
      }
    }
  }

  /// The sender is told it was delivered only once it is saved here.
  Future<void> _confirm(Recording r) async {
    if (!await _save(r)) return;
    try {
      await _send([0xCE, ...r.idBytes]);
    } catch (_) {} // the radio sends it again the next time, and is answered then
  }

  Future<void> playSound(Uint8List sound) => player.play(Opus.instance.decode(sound));

  Future<void> playRecording(Recording r) async {
    if (!r.complete) return;
    await playSound(r.sound);
    if (!r.mine && r.state != 3) {
      r.state = 3;
      unawaited(_save(r));
      if (isHopCell) await _send([0xC6, ...r.idBytes, ...r.from]);
    }
    notifyListeners();
  }

  Future<void> deleteRecording(Recording r) async {
    recordings.remove(r);
    final f = File('${(await _folder()).path}/${r.id}.rec');
    if (await f.exists()) await f.delete();
    notifyListeners();
  }

  /// Returns an error to show, or null. [place] is 255 for a person.
  Future<String?> sendRecording(int place, Uint8List? person, int range, bool emergency, int seconds, Uint8List sound) async {
    if (!isHopCell) return 'Connect to a HopCell radio first.';
    if (sound.isEmpty) return 'Nothing was recorded.';
    try {
      await radio.hurry(true);
      return await _upload(place, person, range, emergency, seconds, sound);
    } catch (e) {
      event('Recording not sent: ${e.runtimeType}');
      return 'The radio disconnected. It was not sent.';
    } finally {
      unawaited(radio.hurry(false));
    }
  }

  Future<String?> _upload(int place, Uint8List? person, int range, bool emergency, int seconds, Uint8List sound) async {
    for (var attempt = 0; attempt < 2; attempt++) {
      final token = _random(8);
      final key = person ?? Uint8List(32);
      final n = sound.length;
      final good = await _ask([0xC2, ...token, place, ...key, 1, seconds, range, emergency ? 1 : 0, n & 255, n >> 8 & 255, n >> 16]);
      if (!good) return 'The radio refused it.';
      final answer = _uploaded.stream.firstWhere((f) => _same(f.sublist(1, 9), token)).timeout(const Duration(seconds: 20), onTimeout: () => Uint8List(0));
      for (var at = 0; at < n; at += 150) {
        await _send([0xC3, at & 255, at >> 8 & 255, at >> 16 & 255, 0, ...sound.sublist(at, min(n, at + 150))]);
      }
      final f = await answer;
      if (f.isEmpty) { event('Recording upload failed, attempt ${attempt + 1}'); continue; }
      final id = f.sublist(9, 17);
      if (id.every((b) => b == 0)) return 'Not sent. You may not have permission for that range, or there is no tower.';
      final r = Recording(
        id: hex(id),
        idBytes: id,
        from: person ?? radio.myKey ?? Uint8List(32),
        place: place,
        seconds: seconds,
        emergency: emergency,
        mine: true,
        sent: DateTime.now(),
        sound: sound,
        have: n,
        state: 1,
      );
      recordings.add(r);
      unawaited(_save(r));
      notifyListeners();
      return null;
    }
    return 'The radio did not get all of it. Try again.';
  }

  Iterable<Recording> _unseenVoice(int place, String? person) => recordings.where((r) => r.unseen && r.place == place && (person == null || hex(r.from) == person.toLowerCase()));

  /// New voice messages and files in one conversation. [person] is a key in hex, or null for a group.
  int unseen(int place, String? person) => unseenFiles(place, person) + _unseenVoice(place, person).length;
  void see(int place, String? person) {
    final voices = _unseenVoice(place, person).toList();
    for (final r in voices) {
      r.seen = true;
      unawaited(_save(r));
    }
    if (voices.isNotEmpty) notifyListeners();
    seeFiles(place, person);
  }

  // --- Small files ---
  final List<SmallFile> files = [];
  double? sendingFile; // how much of it the radio has
  Timer? _pulling;
  int _tries = 0;
  static const _window = 16; // parts asked for at a time

  /// The files of one conversation. [person] is a key in hex, or null for a group.
  Iterable<SmallFile> filesIn(int place, String? person) => files.where((f) => f.complete && f.place == place && (person == null || hex(f.from) == person.toLowerCase()));
  int unseenFiles(int place, String? person) => filesIn(place, person).where((f) => !f.mine && !f.seen).length;
  void seeFiles(int place, String? person) {
    var news = false;
    for (final f in filesIn(place, person)) {
      if (f.mine || f.seen) continue;
      f.seen = news = true;
      unawaited(_saveFile(f));
    }
    if (news) notifyListeners();
  }

  /// Returns an error to show, or null.
  Future<String?> sendFile(int place, Uint8List? person, String name, Uint8List content) async {
    if (!isHopCell) return 'Connect to a HopCell radio first.';
    if ((status?.version ?? 0) < 2) return 'Your radio needs newer firmware for files. See Settings > Updates.';
    if (status?.connected != true) return 'Files need a HopCell tower in range.';
    if (sendingFile != null) return 'Another file is still going to your radio.';
    if (content.isEmpty || content.length > fileMost || !goodFileName(name)) return 'That file can\'t be sent.';
    sendingFile = 0;
    notifyListeners();
    try {
      await radio.hurry(true);
      final token = _random(8), n = content.length;
      if (!await _ask([0xCC, ...token, place, ...(person ?? Uint8List(32)), n & 255, n >> 8 & 255, n >> 16, ...utf8.encode(name)])) return 'The radio refused it.';
      final answer = Completer<Uint8List>();
      final sub = _uploaded.stream.listen((f) {
        if (_same(f.sublist(1, 9), token) && !answer.isCompleted) answer.complete(f);
      });
      try {
        for (var at = 0; at < n; at += 150) {
          if (sendingFile == null) return 'The radio disconnected. The file was not sent.';
          await _send([0xCD, at & 255, at >> 8 & 255, at >> 16 & 255, 0, ...content.sublist(at, min(n, at + 150))]);
          sendingFile = at / n;
          if (at % 6000 == 0) notifyListeners();
        }
        final f = await answer.future.timeout(const Duration(seconds: 20));
        final id = f.sublist(9, 17);
        if (id.every((b) => b == 0)) return 'Not sent. Two files are already on their way, or there is no tower.';
        final x = SmallFile(id: hex(id), idBytes: id, from: person ?? radio.myKey ?? Uint8List(32), place: place, name: name, mine: true, sent: DateTime.now(), content: content, have: n, seen: true);
        files.add(x);
        unawaited(_saveFile(x));
        return null;
      } finally {
        unawaited(sub.cancel());
      }
    } catch (e) {
      event('File not sent: ${e.runtimeType}');
      return 'The radio did not get all of it. Try again.';
    } finally {
      unawaited(radio.hurry(false));
      sendingFile = null;
      notifyListeners();
    }
  }

  /// The radio has a file for this phone.
  void _fileOffered(Uint8List f) {
    if (f.length < 51) return;
    final d = ByteData.sublistView(f);
    final id = hex(f.sublist(1, 9)), size = d.getUint32(46, Endian.little), name = utf8.decode(f.sublist(50), allowMalformed: true);
    if (size == 0 || size > maxFile || !goodFileName(name)) return;
    final known = files.where((x) => x.id == id && !x.mine).firstOrNull;
    if (known != null && known.complete) {
      unawaited(_keep(known));
      return;
    }
    if (known == null) {
      files.add(SmallFile(id: id, idBytes: f.sublist(1, 9), from: f.sublist(9, 41), place: f[41], name: cleanFileName(name), mine: false, sent: DateTime.fromMillisecondsSinceEpoch(d.getUint32(42, Endian.little) * 1000), content: Uint8List(size), hops: _hopsOf(id)));
    }
    if (_pulling?.isActive != true) _pull();
  }

  /// Asks for the next few parts, and again if they don't come. One file at a time.
  void _pull({bool again = false}) {
    _pulling?.cancel();
    final x = files.where((f) => !f.mine && !f.complete).firstOrNull;
    if (x == null || !isHopCell) return;
    _tries = again ? _tries + 1 : 0;
    if (_tries > 5) {
      files.remove(x); // the radio offers it again the next time the app connects
      event('File not received');
      return _pull();
    }
    _pulling = Timer(const Duration(seconds: 4), () => _pull(again: true));
    final at = x.have;
    unawaited(_send([0xC9, ...x.idBytes, at & 255, at >> 8 & 255, at >> 16 & 255, 0, _window]).catchError((Object _) {}));
  }

  void _filePart(Uint8List f) {
    if (f.length < 14) return;
    final id = hex(f.sublist(1, 9)), at = ByteData.sublistView(f).getUint32(9, Endian.little);
    final x = files.where((x) => x.id == id && !x.mine && !x.complete).firstOrNull;
    if (x == null || at != x.have || at + f.length - 13 > x.content.length) return;
    x.content.setAll(at, f.sublist(13));
    x.have += f.length - 13;
    if (x.complete) {
      _pulling?.cancel();
      event('File received');
      unawaited(_keep(x));
      notifyListeners();
      _pull();
    } else if (x.have ~/ 150 % _window == 0) {
      _pull();
    }
  }

  /// The sender is told it was delivered only once it is saved here.
  Future<void> _keep(SmallFile x) async {
    if (!await _saveFile(x)) return;
    try {
      await _send([0xC9, ...x.idBytes]);
    } catch (_) {} // the radio offers it again, and is answered then
  }

  Future<void> deleteFile(SmallFile x) async {
    files.remove(x);
    final f = File('${(await _folder('files')).path}/${x.id}.file');
    if (await f.exists()) await f.delete();
    notifyListeners();
  }

  Future<bool> _saveFile(SmallFile x) async {
    try {
      final head = utf8.encode(jsonEncode({'id': x.id, 'from': hex(x.from), 'place': x.place, 'name': x.name, 'mine': x.mine, 'sent': x.sent.millisecondsSinceEpoch, 'state': x.state, 'seen': x.seen, if (x.hops != null) 'hops': x.hops}));
      await File('${(await _folder('files')).path}/${x.id}.file').writeAsBytes([head.length & 255, head.length >> 8, ...head, ...x.content], flush: true);
      return true;
    } catch (e) {
      event('File not saved: ${e.runtimeType}');
      return false;
    }
  }

  Future<void> _loadFiles() async {
    try {
      await for (final f in (await _folder('files')).list()) {
        if (f is! File) continue;
        try {
          final b = await f.readAsBytes();
          final n = b[0] | b[1] << 8;
          final h = jsonDecode(utf8.decode(b.sublist(2, 2 + n))) as Map<String, dynamic>;
          final id = h['id'] as String, content = b.sublist(2 + n);
          if (files.any((x) => x.id == id)) continue;
          files.add(SmallFile(id: id, idBytes: unhex(id), from: unhex(h['from'] as String), place: h['place'] as int, name: h['name'] as String, mine: h['mine'] as bool, sent: DateTime.fromMillisecondsSinceEpoch(h['sent'] as int), content: content, have: content.length, state: h['state'] as int, seen: h['seen'] as bool, hops: h['hops'] as int?));
        } catch (e) {
          event('A saved file is damaged');
        }
      }
      notifyListeners();
    } catch (e) {
      event('Files not loaded: ${e.runtimeType}');
    }
  }

  Future<void> sendLive(Uint8List talk, int number, Uint8List piece) => _send([0xC5, ...talk, number & 255, number >> 8, ...piece]);

  Future<Directory> _folder([String what = 'recordings']) async {
    final d = Directory('${(await getApplicationSupportDirectory()).path}/hopcell_$what');
    return d.create(recursive: true);
  }

  Future<bool> _save(Recording r) async {
    try {
      final head = utf8.encode(jsonEncode({
        'id': r.id, 'from': hex(r.from), 'place': r.place, 'seconds': r.seconds, 'emergency': r.emergency,
        'mine': r.mine, 'sent': r.sent.millisecondsSinceEpoch, 'state': r.state, 'seen': r.seen, if (r.hops != null) 'hops': r.hops,
      }));
      await File('${(await _folder()).path}/${r.id}.rec').writeAsBytes([head.length & 255, head.length >> 8, ...head, ...r.sound], flush: true);
      return true;
    } catch (e) {
      event('Recording not saved: ${e.runtimeType}');
      return false;
    }
  }

  Future<void> _load() async {
    try {
      await for (final f in (await _folder()).list()) {
        if (f is! File) continue;
        try {
          final b = await f.readAsBytes();
          final n = b[0] | b[1] << 8;
          final h = jsonDecode(utf8.decode(b.sublist(2, 2 + n))) as Map<String, dynamic>;
          final sound = b.sublist(2 + n);
          recordings.add(Recording(
            id: h['id'] as String, idBytes: unhex(h['id'] as String), from: unhex(h['from'] as String), place: h['place'] as int,
            seconds: h['seconds'] as int, emergency: h['emergency'] as bool, mine: h['mine'] as bool,
            sent: DateTime.fromMillisecondsSinceEpoch(h['sent'] as int), sound: sound, have: sound.length, state: h['state'] as int, seen: h['seen'] == true, hops: h['hops'] as int?,
          ));
        } catch (e) {
          event('A saved recording is damaged');
        }
      }
      recordings.sort((a, b) => a.sent.compareTo(b.sent));
      notifyListeners();
    } catch (e) {
      event('Recordings not loaded: ${e.runtimeType}');
    }
  }

  // --- Updates: the same steps as between towers ---
  Uint8List? _file; // the program itself
  Uint8List? _header;
  double? updateProgress;
  String updateNote = '';

  /// Takes a signed .hop file, or a plain .bin for this one radio only.
  Future<String?> pushUpdate(Uint8List file) async {
    if (!isHopCell) return 'Connect to a HopCell radio or tower first.';
    const headerSize = 106;
    if (file.length > 1000 && file[0] == 0xE9) {
      final v = programVersion(file);
      if (v == null) return 'That is not HopCell firmware.';
      final h = BytesBuilder()
        ..add([1, 1, ..._be32(v), ..._be32(file.length)])
        ..add(sha256.convert(file).bytes)
        ..add(Uint8List(64));
      _header = h.toBytes();
      _file = file;
      updateNote = 'For this device only. It is not signed, so it does not spread.';
    } else if (file.length > headerSize && file[headerSize] == 0xE9) {
      _header = file.sublist(0, headerSize);
      _file = file.sublist(headerSize);
      updateNote = 'Signed by the network owner. It spreads to other towers and radios.';
    } else {
      return 'That is not a HopCell update file.';
    }
    updateProgress = 0;
    event('Update sent to radio, ${_file!.length} bytes');
    notifyListeners();
    unawaited(radio.hurry(true));
    await _send([0xCA, 13, ..._header!]);
    return null;
  }

  /// The version is in the program's own description, 32 bytes into the file.
  static int? programVersion(Uint8List f) {
    final d = ByteData.sublistView(f);
    if (f.length < 288 || d.getUint32(32, Endian.little) != 0xABCD5432) return null;
    String text(int at) => latin1.decode(f.sublist(at, at + 32)).split('\u0000').first;
    if (text(80) != 'hopcell_halow') return null;
    return int.tryParse(text(48));
  }

  Future<void> _updateStep(Uint8List f) async {
    final file = _file;
    if (file == null || f.length < 12 || f[1] != 14) return;
    final d = ByteData.sublistView(f);
    final version = d.getUint32(2), at = d.getUint32(6);
    if (at >= file.length) return;
    final end = min(file.length, at + 160);
    updateProgress = end / file.length;
    if (at % 16000 < 160 || end == file.length) notifyListeners();
    await _send([0xCA, 15, ..._be32(version), ..._be32(at), ...file.sublist(at, end)]);
    if (end == file.length) {
      _file = null;
      unawaited(radio.hurry(false));
      event('Update fully sent');
    }
  }

  void stopUpdate() {
    if (_file != null) unawaited(radio.hurry(false));
    _file = null;
    updateProgress = null;
    notifyListeners();
  }

  static List<int> _be32(int v) => [v >> 24 & 255, v >> 16 & 255, v >> 8 & 255, v & 255];
  static Uint8List _random(int n) {
    final r = Random.secure();
    return Uint8List.fromList(List.generate(n, (_) => r.nextInt(256)));
  }

  final player = Player();
}

bool _same(Uint8List? a, Uint8List? b) => a != null && b != null && listEquals(a, b);
Uint8List randomToken() => HopCellLink._random(8);

class Player {
  bool _ready = false;
  Future<void> play(Int16List samples, {bool queue = false}) async {
    if (samples.isEmpty) return;
    if (_ready && !queue) {
      await FlutterPcmSound.release();
      _ready = false;
    }
    if (!_ready) {
      await FlutterPcmSound.setup(sampleRate: Opus.rate, channelCount: 1);
      _ready = true;
    }
    await FlutterPcmSound.feed(PcmArrayInt16.fromList(samples));
    FlutterPcmSound.start();
  }

  Future<void> stop() async {
    if (!_ready) return;
    _ready = false;
    try {
      await FlutterPcmSound.release();
    } catch (_) {} // it was silent already
  }
}

/// The phone's microphone, turned into Opus pieces as it goes.
class Recorder {
  final _mic = AudioRecorder();
  StreamSubscription<Uint8List>? _sub;
  final _left = BytesBuilder();
  final _sound = BytesBuilder();
  int _pieces = 0;
  void Function(Uint8List piece)? _live;
  void Function()? _full;

  int get seconds => (_pieces * 60 + 999) ~/ 1000;

  /// False if the person didn't allow the microphone.
  Future<bool> start({void Function(Uint8List piece)? live, void Function()? full}) async {
    if (!await _mic.hasPermission()) return false;
    _left.clear();
    _sound.clear();
    _pieces = 0;
    _live = live;
    _full = full;
    final s = await _mic.startStream(const RecordConfig(encoder: AudioEncoder.pcm16bits, sampleRate: Opus.rate, numChannels: 1, noiseSuppress: true));
    _sub = s.listen(_take);
    return true;
  }

  void _take(Uint8List pcm) {
    _left.add(pcm);
    final all = _left.takeBytes();
    const size = Opus.piece * 2;
    var at = 0;
    for (; at + size <= all.length; at += size) {
      final d = ByteData.sublistView(all, at, at + size);
      final piece = Opus.instance.encode(Int16List.fromList(List.generate(Opus.piece, (i) => d.getInt16(i * 2, Endian.little))));
      if (piece.isEmpty) continue;
      if (_live != null) {
        _live!(piece);
      } else if (_pieces < 500 && _sound.length + piece.length <= Opus.maxBytes) {
        _sound.add(piece);
        _pieces++;
      } else {
        _full?.call();
        _full = null;
      }
    }
    _left.add(Uint8List.sublistView(all, at));
  }

  Future<Uint8List> stop() async {
    await _mic.stop();
    await _sub?.cancel();
    _sub = null;
    return _sound.toBytes();
  }
}
