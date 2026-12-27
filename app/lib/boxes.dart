// Your own repeaters, and the relays and sensors on them. The other half is the radio's (core/src/box.cpp):
// it signs every order with its own key, so this app never holds anything that could open a relay by itself.
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'link.dart';
import 'radio/frames.dart';

final _link = HopCellLink.instance;
final _radio = _link.radio;

/// The first firmware that knows owners.
const boxFirmware = 6;

class BoxProblem implements Exception {
  final String words;
  const BoxProblem(this.words);
  @override
  String toString() => words;
}

/// A repeater or radio that knows this radio: as its owner, or as someone who may use a relay.
class Box {
  final Uint8List key;
  final String name;
  final bool owner, tower, kept;
  final int version;
  const Box(this.key, this.name, {this.owner = false, this.tower = true, this.kept = false, this.version = 0});
  String get id => hex(key);
  bool get isMyRadio => id == (_radio.myKey == null ? '' : hex(_radio.myKey!));
}

class Holder {
  final String key, name;
  const Holder(this.key, this.name);
}

/// One of the three connections.
class Port {
  final int number, seconds, pin, gap;
  final String use, name, mode, closed, opened; // use: off, relay or sensor. mode: switch, pulse or timed
  final bool low, tell;
  final bool? on; // a sensor: whether it is closed. Null: not known yet
  final List<Holder> may = [];
  Port(List<String> p)
    : number = int.parse(p[1]), use = p[2], name = p[3], mode = p[4], seconds = int.parse(p[5]), low = p[6] == 'low',
      on = p[7] == '?' ? null : p[7] == '1', pin = int.parse(p[8]), closed = p[9], opened = p[10], gap = int.parse(p[11]), tell = p[12] == '1';
  String get state => use == 'relay' ? (on == true ? 'On' : 'Off') : on == null ? 'Not known yet' : on! ? 'Closed' : 'Open';
}

/// What a box says about itself.
class BoxReport {
  String name = '';
  bool tower = true, locked = false, owner = false;
  int version = 0, seconds = 0;
  int? battery, connected;

  /// A new version that waits for its owner's yes: the version, the start of its hash, and whether
  /// the network's owner signed it.
  (int, String, bool)? update;

  /// How the program of its LoRa board is, in the tower's own words.
  String loraBoard = '';
  bool? recovery; // whether a recovery code was made. Null: older firmware
  final owners = <Holder>[];
  final ports = <Port>[];
  final used = <(DateTime, String)>[];

  /// Null: that wasn't a report.
  static BoxReport? read(List<String> lines) {
    BoxReport? r;
    for (final line in lines) {
      final p = line.trim().split('|');
      try {
        switch (p[0]) {
          case 'box':
            r = BoxReport()
              ..name = p[1]
              ..tower = p[2] == 'tower'
              ..version = int.parse(p[3])
              ..locked = p[4] == 'locked'
              ..owner = p[5] == 'owner'
              ..battery = int.tryParse(p[6])
              ..connected = int.tryParse(p[7])
              ..seconds = int.parse(p[8]);
          case 'owner':
            r?.owners.add(Holder(p[1], p[2]));
          case 'recovery':
            r?.recovery = p[1] == '1';
          case 'update':
            r?.update = (int.parse(p[1]), p[2], p[3] == '1');
          case 'lora':
            r?.loraBoard = p[1];
          case 'port':
            r?.ports.add(Port(p));
          case 'may':
            r?.ports.where((x) => x.number == int.parse(p[1])).firstOrNull?.may.add(Holder(p[2], p[3]));
          case 'used':
            r?.used.add((DateTime.fromMillisecondsSinceEpoch(int.parse(p[1]) * 1000), p.sublist(2).join('|')));
        }
      } catch (_) {
        // Newer firmware may say more than this app knows.
      }
    }
    return r;
  }
}

/// One hour of a repeater's battery, solar panel, people and signal.
class PastHour {
  final DateTime at;
  final int battery, connected, rssi, solarMa;
  final double solarVolts;
  PastHour._(this.at, this.battery, this.solarVolts, this.solarMa, this.connected, this.rssi);
  static List<PastHour> read(List<String> lines) => [
    for (final l in lines)
      if (l.trim().split('|') case ['past', final at, _, final b, final sv, final sa, final c, final r])
        if ([at, b, sv, sa, c, r].map(int.tryParse).toList() case [final at?, final b?, final sv?, final sa?, final c?, final r?])
          PastHour._(DateTime.fromMillisecondsSinceEpoch(at * 1000), b, sv / 10, sa, c, r),
  ];
}

class BoardNote {
  final List<int> id;
  final DateTime at, until;
  final bool mine;
  final String name, text;
  const BoardNote(this.id, this.at, this.until, this.mine, this.name, this.text);
}

class Boxes extends ChangeNotifier {
  Boxes._();
  static final Boxes instance = Boxes._();

  final List<Box> all = [];
  final Map<String, BoxReport> reports = {};
  final List<BoardNote> notes = [];
  void Function(String id, String name, String text)? onAlert;
  StreamSubscription<Uint8List>? _sub;

  bool get works => _radio.isOn && _link.isHopCell && _link.status?.isTower == false && (_link.status?.version ?? 0) >= boxFirmware;

  void start() {
    unawaited(_sub?.cancel());
    _sub = _radio.frames.listen((f) {
      try {
        _take(f);
      } catch (e) {
        _link.event('Bad frame ${f[0]}: ${e.runtimeType}');
      }
    });
  }

  /// Alerts from sensors and relays, newest first: time, box, words.
  List<(DateTime, String, String)> get alerts => [
    for (final a in _saved) (DateTime.fromMillisecondsSinceEpoch(a['at'] as int), a['name'] as String, a['text'] as String),
  ];
  List<Map<String, dynamic>> get _saved => [for (final a in _radio.saved.app['boxAlerts'] as List? ?? const []) (a as Map).cast<String, dynamic>()];

  void _take(Uint8List f) {
    if (f.isEmpty) return;
    final r = FrameReader(f);
    switch (f[0]) {
      case 0xE1:
        final what = r.u8();
        r.u8(); // which connections: its report says more
        final version = r.u32(), key = r.bytes(32);
        final b = Box(key, r.rest(), owner: what & 1 != 0, tower: what & 2 != 0, kept: what & 4 != 0, version: version);
        all.removeWhere((x) => x.id == b.id);
        all.add(b);
        _order();
        notifyListeners();
      case 0xE3:
        final from = hex(r.bytes(6)), state = r.u8();
        final q = _questions[from];
        if (q == null) return;
        q.said.add(f.sublist(8));
        if (state == 1) return;
        final text = utf8.decode(q.said.takeBytes(), allowMalformed: true);
        if (q.answer.isCompleted) return;
        final wrong = switch (state) {
          2 => null,
          3 => 'It didn\'t answer. It may be off or out of reach. Look at its state before you try again.',
          4 => 'Your radio has no tower in range. Relays and settings work over HaLow, not over LoRa.',
          _ => 'It is still busy with the last one.',
        };
        wrong == null ? q.answer.complete(text.isEmpty ? [] : text.split('\n')) : q.answer.completeError(BoxProblem(wrong));
      case 0xE5:
        r.bytes(6);
        final id = r.bytes(16), at = r.u32(), name = utf8.decode(r.bytes(r.u8()), allowMalformed: true), text = r.rest();
        unawaited(_radio.send([0xE5, ...id]).catchError((Object _) {}));
        final had = _saved;
        if (had.any((a) => a['id'] == hex(id))) return; // it is sent again until the radio knows we have it
        _radio.saved.app['boxAlerts'] = [
          {'id': hex(id), 'at': (at == 0 ? DateTime.now().millisecondsSinceEpoch : at * 1000), 'name': name, 'text': text},
          ...had.take(49),
        ];
        _radio.saved.changed('app');
        onAlert?.call(hex(id), name, text);
        notifyListeners();
      case 0xE6:
        if (r.u8() == 4) {
          final id = r.bytes(4), at = r.u32(), until = r.u32(), mine = r.u8() != 0, name = utf8.decode(r.bytes(r.u8()), allowMalformed: true);
          notes.removeWhere((n) => listEquals(n.id, id));
          notes.add(BoardNote(id, DateTime.fromMillisecondsSinceEpoch(at * 1000), DateTime.fromMillisecondsSinceEpoch(until * 1000), mine, name, r.rest()));
          notes.sort((a, b) => b.at.compareTo(a.at));
          notifyListeners();
        } else if (f[1] == 5) {
          _board.add(r.u8());
        }
    }
  }

  /// Your own first.
  void _order() => all.sort((a, b) => a.owner != b.owner ? (a.owner ? -1 : 1) : a.name.toLowerCase().compareTo(b.name.toLowerCase()));

  // --- Orders ---
  final Map<String, _Question> _questions = {};
  final Map<String, Future<void>> _turn = {};

  /// Everything it says to one line. One at a time for each box. Throws a [BoxProblem].
  Future<List<String>> order(Uint8List key, String line) async {
    if (!works) throw const BoxProblem('Connect to your own HopCell radio first.');
    final id = hex(key), mine = Completer<void>(), before = _turn[id];
    _turn[id] = mine.future;
    if (before != null) await before;
    final short = id.substring(0, 12), q = _questions[short] = _Question();
    try {
      final answer = q.answer.future.timeout(const Duration(seconds: 25), onTimeout: () => throw const BoxProblem('No answer. Look at its state before you try again.'));
      unawaited(answer.then((_) {}, onError: (Object _) {})); // sending may fail first
      await _radio.send([0xE2, ...key, ...utf8.encode(line)]);
      return await answer;
    } finally {
      _questions.remove(short);
      if (_turn[id] == mine.future) unawaited(_turn.remove(id));
      mine.complete();
    }
  }

  Future<BoxReport> look(Uint8List key) async {
    final r = BoxReport.read(await order(key, 'box'));
    if (r == null) throw const BoxProblem('It gave an answer that this app doesn\'t know.');
    reports[hex(key)] = r;
    notifyListeners();
    return r;
  }

  /// Asks every box that knows this radio to say so. They come in one by one.
  Future<void> find() async {
    if (!works) return;
    all.clear();
    notifyListeners();
    await _radio.send([0xE1]);
  }

  /// Only a box that is kept may send alerts.
  Future<void> keep(Box b, bool yes) async {
    await _radio.send([0xE4, ...b.key, yes ? 1 : 0]);
    all.removeWhere((x) => x.id == b.id);
    if (yes) all.add(Box(b.key, b.name, owner: b.owner, tower: b.tower, kept: true, version: b.version));
    _order();
    notifyListeners();
  }

  /// The short code of a key, as a box shows it when it is locked to someone.
  Future<String> codeOf(Uint8List key) async => (await _link.ask('code ${hex(key)}')).where((l) => RegExp(r'^[0-9A-Z]{5}-[0-9A-Z]{5}$').hasMatch(l.trim())).firstOrNull?.trim() ?? '';

  // --- The bulletin board ---
  final _board = StreamController<int>.broadcast();

  Future<void> _boardAsk(List<int> f) async {
    if (!works) throw const BoxProblem('Connect to your own HopCell radio first.');
    if (_link.status?.connected != true) throw const BoxProblem('No tower in range. The board is on the towers.');
    final answer = _board.stream.first.timeout(const Duration(seconds: 12), onTimeout: () => throw const BoxProblem('The tower didn\'t answer. It may need newer firmware.'));
    unawaited(answer.then((_) {}, onError: (Object _) {}));
    await _radio.send([0xE6, ...f]);
    final said = await answer;
    if (said != 0) throw BoxProblem(const {1: 'You have 5 notes on it already. Remove one first.', 2: 'The board is full.', 3: 'That note isn\'t yours.'}[said] ?? 'The tower refused it.');
  }

  Future<void> readBoard() async {
    notes.clear();
    await _boardAsk([1]);
    notifyListeners();
  }

  Future<void> post(String text, int days) => _boardAsk([2, days, ...utf8.encode(text)]);
  Future<void> unpost(BoardNote n) => _boardAsk([3, ...n.id]);
}

class _Question {
  final answer = Completer<List<String>>();
  final said = BytesBuilder();
}

/// Whether a typed command switches a relay. Those ask first, too.
bool switchesRelay(String line) => RegExp(r'^\s*relay\s+\S+\s+(on|off)\s*$').hasMatch(line);

/// Android asks for the fingerprint, face or PIN of this phone. Null: the phone has no screen lock.
Future<bool?> itIsYou(String why) async {
  try {
    return await const MethodChannel('hopcell/lock').invokeMethod<bool>('ask', why);
  } catch (e) {
    _link.event('Lock: ${e.runtimeType}');
    return false;
  }
}
