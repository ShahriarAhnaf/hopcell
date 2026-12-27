// What the tools ask of the air: the packets a radio hears, who is near, and the way to a repeater.
// The formats are those of MeshCore's own firmware (github.com/meshcore-dev/MeshCore, MIT licence).
import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/foundation.dart';

import 'radio/frames.dart';
import 'radio/radio.dart';

/// One LoRa packet, as the radio heard it.
class AirPacket {
  final DateTime at;
  final double snr;
  final int rssi, size, type, idSize;
  final bool flood;
  final List<String> way; // the repeaters it came through, or still has to go through
  AirPacket._(this.at, this.snr, this.rssi, this.size, this.type, this.idSize, this.flood, this.way);

  static const _names = {0: 'Request', 1: 'Answer', 2: 'Private message', 3: 'Confirmation', 4: 'Advert', 5: 'Channel message', 6: 'Channel data', 7: 'Sign-in', 8: 'Route', 9: 'Trace', 10: 'Several parts', 11: 'Discovery', 15: 'Other'};
  String get words => _names[type] ?? 'Unknown';

  /// Null if it is too short to be one.
  static AirPacket? read(Uint8List f, DateTime at) {
    if (f.length < 5) return null;
    final p = f.sublist(3), route = p[0] & 3, type = p[0] >> 2 & 15;
    final start = route == 0 || route == 3 ? 5 : 1;
    if (p.length <= start) return null;
    final size = (p[start] >> 6) + 1, hops = p[start] & 63;
    // A trace keeps signal readings where others keep the route.
    final way = type == 9 ? 0 : hops;
    if (size > 3 || p.length < start + 1 + size * way) return null;
    final r = FrameReader(f);
    return AirPacket._(at, r.i8() / 4, r.i8(), p.length, type, size, route < 2, [for (var i = 0; i < way; i++) hex(p.sublist(start + 1 + i * size, start + 1 + (i + 1) * size))]);
  }
}

/// A repeater that answered straight away.
class NearNode {
  final Uint8List key; // all of it, or the start
  final Kind kind;
  final double hearsMe, heard; // signal to noise: how well it hears this radio, and the other way
  final int rssi;
  NearNode(this.key, this.kind, this.hearsMe, this.heard, this.rssi);
}

/// A repeater that passed one's own message on.
class Echo {
  final String id; // the start of its key
  final double snr;
  final int rssi;
  Echo(this.id, this.snr, this.rssi);
}

class TraceStep {
  final String id;
  final double snr; // how well it heard the one before it
  TraceStep(this.id, this.snr);
}

class Air extends ChangeNotifier {
  Air._();
  static final Air instance = Air._();
  static const most = 500; // packets kept
  final MeshRadio _radio = MeshRadio.instance;

  final List<AirPacket> packets = []; // newest first
  bool paused = false;
  StreamSubscription<Uint8List>? _sub;

  void start() => _sub ??= _radio.frames.listen((f) {
    if (f.length < 4 || f[0] != 0x88) return;
    final tower = towerHeard(f.sublist(3));
    if (tower != null) _remember(hex([tower]), FrameReader(f).i8() / 4, DateTime.now());
    if (paused) return;
    final p = AirPacket.read(f, DateTime.now());
    if (p == null) return;
    packets.insert(0, p);
    if (packets.length > most) packets.removeLast();
    notifyListeners();
  });

  void pause(bool yes) {
    paused = yes;
    notifyListeners();
  }

  void clear() {
    packets.clear();
    notifyListeners();
  }

  // --- How well each repeater was heard, for 7 days: the best of every half hour ---

  static const _towers = 60; // the most repeaters kept

  Map<String, dynamic> get _signals => (_radio.saved.app['signals'] as Map?)?.cast<String, dynamic>() ?? {};

  void _remember(String id, double snr, DateTime at) {
    final minute = at.millisecondsSinceEpoch ~/ 60000, half = minute - minute % 30, all = _signals;
    final mine = [for (final x in all[id] as List? ?? const []) if (x case [final int t, final num v] when half - t < 7 * 24 * 60 && t <= half) [t, v]];
    if (mine.isNotEmpty && mine.last[0] == half) {
      if (mine.last[1] >= snr) return;
      mine.last[1] = snr;
    } else {
      mine.add([half, snr]);
    }
    all[id] = mine;
    if (all.length > _towers) {
      int last(String k) => ((all[k] as List).last as List).first as int;
      all.remove(all.keys.reduce((a, b) => last(a) <= last(b) ? a : b));
    }
    _radio.saved.app['signals'] = all;
    _radio.saved.changed('app');
    notifyListeners();
  }

  @visibleForTesting
  void remember(String id, double snr, DateTime at) => _remember(id, snr, at);

  List<(DateTime, double)> history(Contact c) {
    final now = DateTime.now();
    return [
      for (final x in _signals[c.id.substring(0, 2)] as List? ?? const [])
        if (x case [final int t, final num v] when now.millisecondsSinceEpoch ~/ 60000 - t < 7 * 24 * 60) (DateTime.fromMillisecondsSinceEpoch(t * 60000), v.toDouble()),
    ];
  }

  // --- Sending. Everyone shares the channel, so not too often ---

  static const rest = Duration(seconds: 15);
  DateTime _last = DateTime(1970);

  /// How long until the next one may go.
  Duration get left {
    final d = rest - DateTime.now().difference(_last);
    return d.isNegative || d > rest ? Duration.zero : d;
  }

  void _spend() {
    if (left > Duration.zero) throw TooSoon(left.inSeconds + 1);
    _last = DateTime.now();
  }

  @visibleForTesting
  void rested() => _last = DateTime(1970);

  static List<int> _newTag() {
    final r = Random.secure();
    return [for (var i = 0; i < 4; i++) r.nextInt(256)];
  }

  /// Asks repeaters, rooms and sensors in direct range to answer. Nobody passes it on.
  Future<List<NearNode>> whoIsNear({Duration wait = const Duration(seconds: 8), void Function(List<NearNode>)? soFar}) async {
    _spend();
    final tag = _newTag(), found = <String, NearNode>{};
    final sub = _radio.frames.listen((f) {
      if (f[0] != 0x8E || f.length < 18 || f[4] & 0xF0 != 0x90 || !listEquals(f.sublist(6, 10), tag)) return;
      final r = FrameReader(f), heard = r.i8() / 4, rssi = r.i8();
      r.at = 5;
      final n = NearNode(f.sublist(10), Kind.of(f[4] & 15), r.i8() / 4, heard, rssi);
      found[hex(n.key)] = n;
      soFar?.call(found.values.toList());
    });
    try {
      await _radio.order([55, 0x80, 1 << 2 | 1 << 3 | 1 << 4, ...tag]);
      await Future<void>.delayed(wait);
      return found.values.toList()..sort((a, b) => b.heard.compareTo(a.heard));
    } finally {
      unawaited(sub.cancel());
    }
  }

  /// Sends a short message to [c] and hears which repeaters pass it on within 5 seconds.
  Future<List<Echo>> echoes(Channel c, DateTime now, {Duration wait = const Duration(seconds: 5)}) async {
    _spend();
    final stamp = now.millisecondsSinceEpoch ~/ 1000, text = 'HC ${hex(_newTag())}', all = <Echo>[];
    final start = await firstBlock(c.secret, stamp, '${_radio.myName}: $text');
    final sub = _radio.frames.listen((f) {
      if (f.length < 4 || f[0] != 0x88) return;
      final p = AirPacket.read(f, now);
      if (p == null || p.type != 5 || !p.flood || p.way.isEmpty) return;
      // After the route: one byte for the channel and two that prove the key, then the locked text.
      final body = 3 + (f[3] & 3 == 0 ? 5 : 1) + 1 + p.idSize * p.way.length + 3;
      if (f.length >= body + 16 && listEquals(f.sublist(body, body + 16), start)) all.add(Echo(p.way.last, p.snr, p.rssi));
    });
    try {
      await _radio.ask([3, 0, c.number, ...le32(stamp), ...utf8.encode(text)], {0, 6});
      await Future<void>.delayed(wait);
      return all;
    } finally {
      unawaited(sub.cancel());
    }
  }

  /// How a channel message begins once it is locked. MeshCore locks every 16 bytes by themselves with AES-128,
  /// so its time and first letters are enough to know one's own message again.
  @visibleForTesting
  static Future<List<int>> firstBlock(List<int> secret, int stamp, String say) async {
    final open = [...le32(stamp), 0, ...utf8.encode(say), ...List.filled(16, 0)].sublist(0, 16);
    return oneBlock(secret, open);
  }

  @visibleForTesting
  static Future<List<int>> oneBlock(List<int> secret, List<int> open) async {
    // With an empty start, the first block of CBC is that same plain AES.
    final box = await AesCbc.with128bits(macAlgorithm: MacAlgorithm.empty).encrypt(open, secretKey: SecretKey(secret), nonce: List.filled(16, 0));
    return box.cipherText.sublist(0, 16);
  }

  /// Sends a packet along these repeaters, by their IDs, and back the same way. The last step is this
  /// radio itself. Null: it didn't come back.
  Future<List<TraceStep>?> trace(List<String> way) async {
    if (way.isEmpty || way.length > 20 || way.any((id) => !isHex(id, 1))) throw RadioRefused(6);
    _spend();
    final path = [...way, ...way.reversed.skip(1)], tag = _newTag(), back = Completer<Uint8List>();
    final sub = _radio.frames.listen((f) {
      if (f[0] == 0x89 && f.length >= 12 && listEquals(f.sublist(4, 8), tag) && !back.isCompleted) back.complete(f);
    });
    try {
      final wait = FrameReader(await _radio.ask([36, ...tag, 0, 0, 0, 0, 0, for (final id in path) ...unhex(id)], {6}), 6).u32();
      final f = await back.future.timeout(Duration(milliseconds: wait.clamp(1000, 60000) * 3 ~/ 2 + 2000)), n = f[2];
      if (f.length < 12 + n * 2 + 1) return null;
      final r = FrameReader(f, 12 + n);
      return [for (var i = 0; i < n; i++) TraceStep(hex([f[12 + i]]), r.i8() / 4), TraceStep('', r.i8() / 4)];
    } on TimeoutException catch (_) {
      return null;
    } finally {
      unawaited(sub.cancel());
    }
  }

  /// Whether they can be reached now. A repeater with a known route gets a trace. Anyone else is looked
  /// for through the whole network. Null: no answer.
  Future<Ping?> ping(Contact c) async {
    final clock = Stopwatch()..start(), hops = c.hops, size = (c.routeLength >> 6) + 1;
    if (c.repeats && hops != null && hops < 20 && hops * size <= c.route.length) {
      final way = [for (var i = 0; i < hops; i++) hex([c.route[i * size]]), c.id.substring(0, 2)];
      final steps = await trace(way);
      return steps == null ? null : Ping(clock.elapsed, hops, hops, steps[hops].snr);
    }
    _spend();
    final back = Completer<Uint8List>();
    final sub = _radio.frames.listen((f) {
      if (f[0] == 0x8D && f.length >= 10 && listEquals(f.sublist(2, 8), c.key.sublist(0, 6)) && !back.isCompleted) back.complete(f);
    });
    try {
      final wait = FrameReader(await _radio.ask([52, 0, ...c.key], {6}), 6).u32();
      final f = await back.future.timeout(Duration(milliseconds: wait.clamp(1000, 60000) * 3 ~/ 2 + 2000));
      final there = f[8], at = 9 + (there & 63) * ((there >> 6) + 1);
      return f.length <= at ? null : Ping(clock.elapsed, there & 63, f[at] & 63, null);
    } on TimeoutException catch (_) {
      return null;
    } finally {
      unawaited(sub.cancel());
    }
  }

  /// The regions a repeater passes messages on for. It tells anyone, without signing in, but only along
  /// a known route. Null: no answer.
  Future<List<String>?> regions(Contact c) async {
    final hops = c.hops, size = (c.routeLength >> 6) + 1;
    if (hops == null || hops * size > c.route.length) throw NoRoute();
    _spend();
    final back = Completer<Uint8List>(), early = <Uint8List>[];
    List<int>? tag;
    bool mine(Uint8List f) => listEquals(f.sublist(2, 6), tag);
    final sub = _radio.frames.listen((f) {
      if (f[0] != 0x8C || f.length < 10) return;
      if (tag == null) {
        early.add(f);
      } else if (mine(f) && !back.isCompleted) {
        back.complete(f);
      }
    });
    try {
      final home = [for (var i = hops - 1; i >= 0; i--) ...c.route.sublist(i * size, (i + 1) * size)];
      final sent = await _radio.ask([57, ...c.key, 1, c.routeLength, ...home], {6});
      tag = sent.sublist(2, 6);
      final f = early.where(mine).firstOrNull ?? await back.future.timeout(Duration(milliseconds: FrameReader(sent, 6).u32().clamp(1000, 60000) * 3 ~/ 2 + 2000));
      final r = FrameReader(f, 10);
      return [for (final s in r.rest().split(',')) if (s.trim().isNotEmpty) s.trim()];
    } on TimeoutException catch (_) {
      return null;
    } finally {
      unawaited(sub.cancel());
    }
  }

  /// Background noise in dBm, and the signal of the last packet. Nothing is sent.
  Future<int> noise() async => FrameReader(await _radio.ask([56, 1], {24}), 2).i16();
}

class Ping {
  final Duration took;
  final int there, back; // hops
  final double? snr; // how well the last step before it was heard
  Ping(this.took, this.there, this.back, this.snr);
  String get words => there == 0 && back == 0 ? 'It is in direct range.' : 'There: $there ${there == 1 ? 'hop' : 'hops'}. Back: $back ${back == 1 ? 'hop' : 'hops'}.';
}

class NoRoute extends RadioRefused {
  NoRoute() : super(0);
  @override
  String toString() => 'The way to it is not known yet. Write to it or sign in once first.';
}

class TooSoon extends RadioRefused {
  final int seconds;
  TooSoon(this.seconds) : super(0);
  @override
  String toString() => 'Wait $seconds more ${seconds == 1 ? 'second' : 'seconds'}. Everyone shares this channel.';
}

/// Repeaters whose IDs start the same, so a route can't tell them apart. [bytes]: how long an ID is.
List<(String id, List<Contact> who)> sameIds(Iterable<Contact> all, int bytes) {
  final by = <String, List<Contact>>{};
  for (final c in all) {
    if (c.repeats || c.kind == Kind.room) (by[c.id.substring(0, bytes * 2)] ??= []).add(c);
  }
  return [for (final e in by.entries) if (e.value.length > 1) (e.key, e.value)]..sort((a, b) => a.$1.compareTo(b.$1));
}

/// Every repeater this ID can stand for.
List<Contact> withId(String id) => MeshRadio.instance.contacts.where((c) => c.kind != Kind.person && c.id.startsWith(id.toLowerCase())).toList();
String nameOf(String id) {
  final all = withId(id);
  return all.isEmpty ? 'Repeater ${id.toUpperCase()}' : all.length == 1 ? all.first.name : '${all.first.name}, or ${all.length - 1} more';
}
