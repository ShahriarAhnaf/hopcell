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

import '../connector/meshcore_connector.dart';
import 'opus.dart';

const int winternetPublic = 8;
const int firstGroup = 9;
const List<String> levelNames = ['No key', 'User', 'Announcer', 'Broadcaster', 'Operator', 'Admin'];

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
class DeviceInfo {
  final String name, title, option, current;
  final List<String> wires;
  DeviceInfo(this.name, this.title, this.wires, this.option, this.current);
  List<int> get numbers => current.isEmpty ? [] : current.split(' ').skip(1).map(int.parse).toList();
}

class Heard {
  final int method, quality, rssi, age;
  final double? snr;
  final String id, name;
  Heard(Uint8List f)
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
  });
  bool get complete => have == sound.length;
}

/// Everything HopCell adds to MeshCore's own connection. It only talks to
/// radios that say they are HopCell, so MeshCore radios never notice it.
class HopCellLink extends ChangeNotifier {
  static final HopCellLink instance = HopCellLink._();
  HopCellLink._();

  late MeshCoreConnector connector;
  StreamSubscription<Uint8List>? _frames;
  bool isHopCell = false;
  bool _wasConnected = false;
  RadioStatus? status;
  final List<String> lines = [];
  final Map<String, (bool here, int level)> people = {};
  List<DeviceInfo> devices = [];
  List<ReadyMessage> ready = [];
  List<int> freePins = [];
  final List<Recording> recordings = [];
  String? emergencyFrom;
  bool emergencyOpen = false;
  final _done = StreamController<(int, bool)>.broadcast();
  final _uploaded = StreamController<Uint8List>.broadcast();

  void attach(MeshCoreConnector c) {
    connector = c;
    _frames?.cancel();
    _frames = c.receivedFrames.listen(_take);
    c.addListener(() {
      if (_wasConnected && !c.isConnected) {
        isHopCell = false;
        status = null;
        devices = [];
        ready = [];
        people.clear();
        _file = null;
        event('Radio disconnected');
        notifyListeners();
      } else if (!_wasConnected && c.isConnected) {
        event('Radio connected');
      }
      _wasConnected = c.isConnected;
    });
    unawaited(_load());
  }

  // --- App events, for bug reports. Never names, keys, places or messages. ---
  final List<String> events = [];
  void event(String s) {
    final t = DateTime.now().toUtc().toIso8601String().substring(11, 19);
    events.add('$t  $s');
    if (events.length > 150) events.removeAt(0);
  }

  // --- Frames ---
  Future<void> _send(List<int> b) => connector.sendFrame(Uint8List.fromList(b));

  Future<bool> _ask(List<int> b) async {
    final answer = _done.stream.firstWhere((d) => d.$1 == b[0]).timeout(const Duration(seconds: 8), onTimeout: () => (b[0], false));
    await _send(b);
    return (await answer).$2;
  }

  /// Setup lines are longer than one Bluetooth message.
  Future<void> _line(String line) async {
    var b = utf8.encode(line);
    while (b.length > 160) {
      await _send([0xCB, ...b.sublist(0, 160)]);
      b = b.sublist(160);
    }
    await _send([0xC1, ...b]);
  }

  Future<void> command(String line) async {
    if (!isHopCell) return;
    try {
      await _line(line);
    } catch (e) {
      event('Command not sent: ${e.runtimeType}');
    }
  }

  /// Runs a command and returns what the radio said to it.
  Future<List<String>> ask(String line) async {
    if (!isHopCell) return [];
    final before = _lineCount;
    final answer = _done.stream.firstWhere((d) => d.$1 == 0xC1).timeout(const Duration(seconds: 8), onTimeout: () => (0xC1, false));
    await _line(line);
    await answer;
    return lines.sublist(max(0, lines.length - (_lineCount - before)));
  }

  int _lineCount = 0;
  final _part = BytesBuilder();

  /// Why the radio isn't on the network (0: it is), and the nearest tower's signal.
  int registration = 5, bars = 0, rssi = 0, meterMethod = 1;
  bool hasKey = false;
  List<Heard> heard = [];
  final List<Heard> _hearing = [];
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
          if (!isHopCell && latin1.decode(f).contains('HopCell')) {
            isHopCell = true;
            Timer(const Duration(milliseconds: 700), () async {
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
          if (was == null) event('HopCell firmware ${status!.version}${status!.isTower ? ', tower' : ''}');
          if (was != null && was.connected != status!.connected && !status!.isTower) event(status!.connected ? 'Tower found' : 'Tower lost');
          notifyListeners();
        case 0xDC:
          _part.add(f.sublist(1));
        case 0xD1:
          _part.add(f.sublist(1));
          lines.add(utf8.decode(_part.takeBytes(), allowMalformed: true));
          _lineCount++;
          if (lines.length > 400) lines.removeAt(0);
          notifyListeners();
        case 0xDF:
          if (f.length > 2) _done.add((f[1], f[2] != 0));
        case 0xD2:
          _recordingStart(f);
        case 0xD3:
          _recordingPart(f);
        case 0xD4:
          final id = _hex(f.sublist(1, 9));
          for (final r in recordings) {
            if (r.id == id && r.mine) { r.state = f[9]; unawaited(_save(r)); }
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
          people[_hex(f.sublist(1, 33))] = (f[33] != 0, f[34]);
          notifyListeners();
        case 0xDB:
          registration = f[1];
          hasKey = f[2] != 0;
          meterMethod = f[3];
          bars = f[4];
          rssi = ByteData.sublistView(f).getInt8(5);
          notifyListeners();
        case 0xDA:
          _hearing.add(Heard(f));
        case 0xCA:
          unawaited(_updateStep(f));
      }
    } catch (e) {
      event('Bad frame ${f[0]}: ${e.runtimeType}');
    }
  }

  String? helperComing;
  String speaking = '';
  DateTime _speakingUntil = DateTime(2000);
  bool get someoneSpeaking => DateTime.now().isBefore(_speakingUntil);

  void _describe(Uint8List f) {
    if (f[1] == 0) {
      final p = utf8.decode(f.sublist(2), allowMalformed: true).split('|');
      if (p.length >= 5) devices = [...devices.where((d) => d.name != p[0]), DeviceInfo(p[0], p[1], p[2].split(','), p[3], p[4])];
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
    if (_same(key, connector.selfPublicKey)) return 'You';
    for (final c in connector.contacts) {
      if (_same(key, c.publicKey)) return c.name;
    }
    return 'Unknown';
  }

  String placeName(int place) {
    if (place == winternetPublic) return 'Public';
    for (final c in connector.channels) {
      if (c.index == place) return c.name;
    }
    return 'Group';
  }

  // --- Recordings ---
  void _recordingStart(Uint8List f) {
    final d = ByteData.sublistView(f);
    final size = d.getUint32(49, Endian.little);
    if (f.length != 53 || size > Opus.maxBytes) return;
    final id = _hex(f.sublist(1, 9));
    if (recordings.any((r) => r.id == id && r.complete)) return;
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
      ),
    );
    if (recordings.length > 200) recordings.removeAt(0);
  }

  void _recordingPart(Uint8List f) {
    final id = _hex(f.sublist(1, 9));
    final at = ByteData.sublistView(f).getUint32(9, Endian.little);
    for (final r in recordings) {
      if (r.id != id || r.mine || at != r.have || at + f.length - 13 > r.sound.length) continue;
      r.sound.setAll(at, f.sublist(13));
      r.have += f.length - 13;
      if (r.complete) {
        event('Recording received');
        unawaited(_save(r));
        notifyListeners();
      }
    }
  }

  Future<void> playRecording(Recording r) async {
    if (!r.complete) return;
    await player.play(Opus.instance.decode(r.sound));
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
        id: _hex(id),
        idBytes: id,
        from: person ?? connector.selfPublicKey ?? Uint8List(32),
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

  Future<void> sendLive(Uint8List talk, int number, Uint8List piece) => _send([0xC5, ...talk, number & 255, number >> 8, ...piece]);

  Future<Directory> _folder() async {
    final d = Directory('${(await getApplicationSupportDirectory()).path}/hopcell_recordings');
    return d.create(recursive: true);
  }

  Future<void> _save(Recording r) async {
    try {
      final head = utf8.encode(jsonEncode({
        'id': r.id, 'from': _hex(r.from), 'place': r.place, 'seconds': r.seconds, 'emergency': r.emergency,
        'mine': r.mine, 'sent': r.sent.millisecondsSinceEpoch, 'state': r.state,
      }));
      await File('${(await _folder()).path}/${r.id}.rec').writeAsBytes([head.length & 255, head.length >> 8, ...head, ...r.sound]);
    } catch (e) {
      event('Recording not saved: ${e.runtimeType}');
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
            id: h['id'] as String, idBytes: _unhex(h['id'] as String), from: _unhex(h['from'] as String), place: h['place'] as int,
            seconds: h['seconds'] as int, emergency: h['emergency'] as bool, mine: h['mine'] as bool,
            sent: DateTime.fromMillisecondsSinceEpoch(h['sent'] as int), sound: sound, have: sound.length, state: h['state'] as int,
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
      event('Update fully sent');
    }
  }

  void stopUpdate() {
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
String _hex(List<int> b) => b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();
Uint8List _unhex(String s) => Uint8List.fromList([for (var i = 0; i + 1 < s.length; i += 2) int.parse(s.substring(i, i + 2), radix: 16)]);
String keyHex(Uint8List b) => _hex(b);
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
