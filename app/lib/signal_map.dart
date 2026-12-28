// The signal map: how well LoRa and HaLow work in each square of about 100 metres.
//
// The phone records it while you move. Your radio brings it to a HopCell tower over HaLow, and the towers copy
// it from each other, so everyone on the network sees one map. It works the way MeshMapper does: the same
// squares, kinds of result, colours, and ways of asking (docs: wiki.meshmapper.net). It is written from those
// public pages, without their code, so that the two can be connected later. Nothing goes to MeshMapper now.
//
// For whoever changes this:
// - The squares, the 16 parts and their check are the same as in core/include/hopcell/signal_map.h. If one of
//   them changes, change both. A test on each side holds the same numbers.
// - A place has one square for LoRa and one for HaLow. Both travel and are kept together, but are never merged or
//   shown as one: 200 metres from a tower HaLow can be perfect where LoRa from far away is weak. MeshMapper
//   knows LoRa only, so leave the HaLow squares out of whatever goes there.
// - HaLow needs no tests that send something. The radio is connected to a tower or it isn't, and it tells the
//   phone every 5 seconds, with the strength.
// - Recording is one switch, in the Settings tab (`wanted`). On means always on: it starts by itself when the app
//   and the radio are there, and nobody has to press anything before a drive. `isOn` says if it runs right now.
// - It needs no tower. With LoRa only, or with a MeshCore radio, everything stays on the phone. Whenever the radio is
//   connected to a tower, the phone takes what the towers have, also if it records nothing itself (`_look`).
// - A square never says who was there or at what time, only the day. Keep it so: towers show it to everyone.
import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';

import 'air.dart';
import 'contacts.dart' show kindIcon;
import 'link.dart';
import 'look.dart';
import 'networks.dart';
import 'place.dart';
import 'radio/frames.dart';
import 'radio/radio.dart';
import 'settings.dart';

final _radio = MeshRadio.instance;
final _link = HopCellLink.instance;
final _air = Air.instance;

// --- One square ---

/// What happened in a square. The numbers, colours and order are MeshMapper's: the first one that is there
/// gives the square its colour.
enum Found {
  twoWay(1, Color(0xFF1E7E34), 'Two ways', 'A message was sent, and a repeater was heard passing it on'),
  answered(8, Color(0xFF17A2B8), 'Answered', 'A repeater answered a question'),
  sent(2, Color(0xFFFD7E14), 'Sent only', 'A message arrived, but was not heard back'),
  heard(4, Color(0xFF6F42C1), 'Heard', 'A repeater was heard, nothing was sent'),
  dead(16, Color(0xFF6C757D), 'No route', 'A repeater was heard, but it had no route'),
  dropped(32, Color(0xFFBD2130), 'Nothing', 'A message was sent, and no repeater was heard passing it on');

  final int bit;
  final Color color;
  final String words, about;
  const Found(this.bit, this.color, this.words, this.about);

  /// HaLow has only two of them, and they mean something a little different there.
  (String, String) wordsOf({required bool halow}) => !halow
      ? (words, about)
      : this == dropped
      ? ('No tower', 'Your radio looked for a tower and found none')
      : ('Connected', 'Your radio was connected to a tower');
}

int dayOf(DateTime t) => t.millisecondsSinceEpoch ~/ 86400000;

class Square {
  static const high = .0009, wide = .00128; // degrees. 3 by 3 of them make one of MeshMapper's 300 m squares
  static const size = 14, noSignal = -128, season = 90, overHalow = 64; // overHalow: added to the kinds
  final int y, x, kinds, snr, day; // snr: quarters of a dB for LoRa, dBm for HaLow
  final List<int> who; // the start of the key of the repeater with the best signal, at most 3 bytes
  const Square(this.y, this.x, this.kinds, this.snr, this.who, this.day);

  /// [signal]: dB above the noise for LoRa, dBm for HaLow.
  factory Square.at(double lat, double lon, Found what, double? signal, List<int> who, DateTime when, {bool halow = false}) =>
      Square((lat / high).floor(), (lon / wide).floor(), what.bit | (halow ? overHalow : 0), signal == null ? noSignal : (halow ? signal : signal * 4).round().clamp(-127, 127), signal == null ? const [] : who.take(3).toList(), dayOf(when));

  bool get halow => kinds & overHalow != 0;
  (int, int, bool) get key => (y, x, halow);
  int get part => (y * 7 + x) & 15;
  Found get main => Found.values.firstWhere((k) => kinds & k.bit != 0, orElse: () => Found.dropped);
  double? get signal => snr == noSignal ? null : halow ? snr.toDouble() : snr / 4;
  bool get good => y >= -100000 && y < 100000 && x >= -140625 && x < 140625 && kinds & 63 != 0 && kinds < 128 && who.length <= 3;

  /// The same rule as Square::merge in the core. In any order, the result must be the same.
  Square merge(Square o) {
    if (o.day ~/ season != day ~/ season) return o.day > day ? o : this;
    final better = o.snr != snr ? o.snr > snr : o.who.length != who.length ? o.who.length > who.length : hex(o.who).compareTo(hex(who)) > 0;
    return Square(y, x, kinds | o.kinds, better ? o.snr : snr, better ? o.who : who, max(day, o.day));
  }

  bool same(Square o) => kinds == o.kinds && snr == o.snr && day == o.day && hex(who) == hex(o.who);

  List<int> get bytes => [
    for (final v in [y, x]) ...[v >> 16 & 255, v >> 8 & 255, v & 255],
    ...who, for (var i = who.length; i < 3; i++) 0,
    who.length, kinds, snr & 255, day >> 8 & 255, day & 255,
  ];

  static List<Square> readAll(List<int> b) => [
    for (var i = 0; i + size <= b.length; i += size)
      if (_read(b.sublist(i, i + size)) case final s when s.good) s,
  ];
  static Square _read(List<int> b) {
    int number(int at) => (b[at] << 16 | b[at + 1] << 8 | b[at + 2]).toSigned(24);
    return Square(number(0), number(3), b[10], b[11].toSigned(8), b.sublist(6, 6 + min(b[9], 3)), b[12] << 8 | b[13]);
  }

  /// Whether two maps have the same squares in one part. Sorted, as the towers do it.
  static int check(Iterable<Square> part) {
    var h = 0x811C9DC5;
    for (final s in part.toList()..sort((a, b) => a.y != b.y ? a.y - b.y : a.x != b.x ? a.x - b.x : (a.halow ? 1 : 0) - (b.halow ? 1 : 0))) {
      for (final b in s.bytes) {
        h = (h ^ b) * 0x01000193 & 0xFFFFFFFF;
      }
    }
    return h;
  }
}

// --- The map ---

typedef _Squares = Map<(int, int, bool), Square>;

/// How to find out about a place. The names are what the person reads.
enum MapWay {
  listen('Only listen', 'Writes down which repeaters it hears. Sends nothing'),
  hybrid('Messages and questions', 'In turn. The fullest map'),
  questions('Questions', 'Asks which repeaters are near. Nobody passes it on'),
  messages('Messages', 'Sends a short one and hears who passes it on. Uses the most air time'),
  trace('One repeater', 'Asks one repeater, there and back');

  final String words, about;
  const MapWay(this.words, this.about);
}

class SignalMap extends ChangeNotifier {
  SignalMap._();
  static final SignalMap instance = SignalMap._();

  static const most = 4000; // squares of your own
  static const firmware = 8; // the first one with a map on the towers
  static const every = Duration(seconds: 30), metres = 25.0; // between two tests
  static const covered = 14; // days a two-way square needs no new message
  static const channel = '#hopcell-map'; // its own, so nobody's conversation gets these messages

  // Three collections, each kept on the phone as one text: what you recorded, what of that the towers don't have
  // yet, and what the towers have.
  static const _own = 'map', _new = 'mapNew', _towers = 'mapTowers';
  final Map<String, (Object?, _Squares)> _read = {}; // so that drawing the map doesn't decode them each time
  int _version = 0;

  _Squares _all(String name) {
    if (name == _own) _takeOld();
    final text = _radio.saved.app[name], had = _read[name];
    if (had != null && identical(had.$1, text)) return had.$2;
    final all = <(int, int, bool), Square>{};
    if (text is String) {
      for (final s in Square.readAll(base64Decode(text))) {
        all[s.key] = s;
      }
    }
    _read[name] = (text, all);
    _version++;
    return all;
  }

  void _keep(String name, _Squares all) {
    final text = all.isEmpty ? null : base64Encode([for (final s in all.values) ...s.bytes]);
    text == null ? _radio.saved.app.remove(name) : _radio.saved.app[name] = text;
    _read[name] = (text, all);
    _version++;
    _radio.saved.changed('app');
  }

  /// The record of 1.0.8 and older. It was made with the promise that it stays on the phone, so it isn't sent.
  void _takeOld() {
    if (_radio.saved.app.remove('coverage') case final Map<dynamic, dynamic> old) {
      final all = <(int, int, bool), Square>{};
      for (final e in old.entries) {
        if (((e.key as String).split(' ').map(int.tryParse).toList(), e.value) case ([final int a, final int b], [final num snr, final int t])) {
          final s = Square.at((a + .5) / 1000, (b + .5) / 700, Found.heard, snr.toDouble(), const [], DateTime.fromMillisecondsSinceEpoch(t * 1000));
          all[s.key] = all[s.key]?.merge(s) ?? s;
        }
      }
      _keep(_own, all);
    }
  }

  Iterable<Square> get mine => _all(_own).values;
  Iterable<Square> get towers => _all(_towers).values;
  int get waiting => _all(_new).length; // squares the towers don't have yet

  /// What the towers have and what you recorded, together.
  Square? at(LatLng p, {bool halow = false, bool onlyMine = false}) {
    final key = ((p.latitude / Square.high).floor(), (p.longitude / Square.wide).floor(), halow);
    final a = _all(_own)[key], b = onlyMine ? null : _all(_towers)[key];
    return a == null ? b : b == null ? a : a.merge(b);
  }

  bool get share => _radio.choice('mapShare');
  set share(bool yes) {
    // What was recorded while it was off stays yours, also when it is switched on again.
    if (!yes) _keep(_new, {});
    _radio.choose('mapShare', yes);
    notifyListeners();
  }

  void add(Place? p, Found what, double? signal, List<int> who, DateTime now, {bool halow = false}) {
    if (p == null || p.metres > 50 || p.minutes > 1) return;
    final s = Square.at(p.lat, p.lon, what, signal, who, now, halow: halow), all = _all(_own), had = all[s.key], next = had?.merge(s) ?? s;
    if (had != null && next.same(had)) return;
    all[s.key] = next;
    if (all.length > most) all.remove(all.values.reduce((a, b) => a.day <= b.day ? a : b).key);
    _keep(_own, all);
    if (share) {
      final fresh = _all(_new);
      fresh[s.key] = fresh[s.key]?.merge(s) ?? s;
      _keep(_new, fresh);
    }
    notifyListeners();
  }

  void clear() {
    _keep(_own, {});
    _keep(_new, {});
    notifyListeners();
  }

  // --- For the map ---

  final Map<(int, bool, bool, bool), (int, List<Polygon>)> _drawn = {};

  /// Squares of [by] by [by], so that they can still be seen from far away, and there are not too many.
  /// [half]: LoRa and HaLow are both shown. On top of each other their colours would mix, so each gets half a square.
  List<Polygon> shapes(int by, {required bool halow, required bool onlyMine, bool half = false}) {
    final own = _all(_own), others = onlyMine ? const <(int, int, bool), Square>{} : _all(_towers), which = (by, halow, onlyMine, half);
    if (_drawn[which] case (final v, final list) when v == _version) return list;
    final kinds = <(int, int), int>{};
    for (final s in own.values.followedBy(others.values)) {
      if (s.halow != halow) continue;
      kinds.update(((s.y / by).floor(), (s.x / by).floor()), (k) => k | s.kinds, ifAbsent: () => s.kinds);
    }
    final list = <Polygon>[
      for (final e in kinds.entries)
        () {
          final (y, x) = e.key;
          final s = y * by * Square.high, n = (y + 1) * by * Square.high, w = (x + (half && halow ? .5 : 0)) * by * Square.wide, o = (x + (half && !halow ? .5 : 1)) * by * Square.wide;
          return Polygon(points: [LatLng(s, w), LatLng(n, w), LatLng(n, o), LatLng(s, o)], color: Found.values.firstWhere((k) => e.value & k.bit != 0, orElse: () => Found.dropped).color.withValues(alpha: .4));
        }(),
    ];
    _drawn[which] = (_version, list);
    return list;
  }

  // --- Recording ---

  StreamSubscription<dynamic>? _sub;
  Timer? _clock;
  bool _busy = false, _messageNext = true;
  DateTime _last = DateTime(1970), _synced = DateTime(1970);
  LatLng? _lastAt;
  String said = ''; // about the last test
  bool get isOn => _sub != null;

  MapWay get way => MapWay.values.asNameMap()[_radio.saved.app['mapWay']] ?? MapWay.hybrid;
  set way(MapWay w) {
    _radio.saved.app['mapWay'] = w.name;
    _radio.saved.changed('app');
    notifyListeners();
  }

  /// For [MapWay.trace].
  Contact? get target => _radio.contact(_radio.saved.app['mapTarget'] as String? ?? '');
  set target(Contact? c) {
    _radio.saved.app['mapTarget'] = c?.id;
    _radio.saved.changed('app');
    notifyListeners();
  }

  /// What the switch says. It stays that way until somebody changes it, also after a restart.
  bool get wanted => _radio.choice('mapOn', usually: false);

  /// The switch. False: Android doesn't allow the app to use the location.
  Future<bool> turn({required bool on}) async {
    if (on && !await start()) return false;
    _radio.choose('mapOn', on);
    if (!on) stop();
    notifyListeners();
    return true;
  }

  /// When the app starts: from now on it follows the switch, the radio and the tower.
  void begin() {
    _radio.addListener(_look);
    _link.addListener(_look);
    _look();
  }

  @visibleForTesting
  void end() {
    _radio.removeListener(_look);
    _link.removeListener(_look);
    _asked = DateTime(1970);
    stop();
  }

  static const _refresh = Duration(minutes: 10); // between two looks at what the towers have
  DateTime _asked = DateTime(1970);

  /// Called whenever something changes, and every 5 seconds with a HopCell radio.
  void _look() {
    if (!_radio.isOn) return;
    _noRadioSince = null;
    // Not asking Android's permission here: a question may not pop up by itself.
    if (wanted && !isOn) unawaited(start(ask: false));
    final now = DateTime.now();
    if (_syncing == null && whyNot == null && now.difference(_asked) >= _refresh) {
      _asked = now;
      unawaited(sync().catchError((Object _) {}));
    }
  }

  // Always on must not empty the phone. Without a radio there is nothing to record, so the GPS rests after a while.
  // Not at once: with the app closed, Android may refuse to start it again. And it looks less often while you stay
  // in one place.
  static const _patience = Duration(minutes: 10), _still = Duration(minutes: 5);
  static const _often = 5, _seldom = 30; // seconds
  DateTime? _noRadioSince;
  DateTime _movedAt = DateTime(1970);
  LatLng? _movedTo;
  int _pace = _often;
  @visibleForTesting
  int get pace => _pace;

  @visibleForTesting
  void rest(DateTime now) {
    if (!_radio.isOn && now.difference(_noRadioSince ??= now) >= _patience) return stop();
    final p = PhoneGps.instance.last;
    if (p == null) return;
    final here = LatLng(p.lat, p.lon), from = _movedTo;
    if (from == null || const Distance(roundResult: false).as(LengthUnit.Meter, from, here) > max(50, p.metres)) {
      _movedTo = here;
      _movedAt = now;
    }
    final pace = now.difference(_movedAt) >= _still ? _seldom : _often;
    if (pace == _pace) return;
    _pace = pace;
    unawaited(PhoneGps.instance.follow('coverage', pace, ask: false));
  }

  Future<bool> start({bool ask = true}) async {
    if (isOn) return true;
    if (!await PhoneGps.instance.follow('coverage', _often, ask: ask)) return false;
    _pace = _often;
    _movedTo = null;
    _last = DateTime(1970);
    _lastAt = null;
    _messageNext = true;
    said = '';
    _noTowerSince = null;
    _sub ??= _radio.frames.listen(_hear);
    _clock?.cancel();
    _clock = Timer.periodic(const Duration(seconds: 5), (_) {
      rest(DateTime.now());
      if (isOn) unawaited(look(DateTime.now()));
    });
    notifyListeners();
    return true;
  }

  void stop() {
    if (!isOn) return;
    unawaited(_sub?.cancel());
    _sub = null;
    _clock?.cancel();
    PhoneGps.instance.leave('coverage');
    if (_channel case final c? when _radio.isOn) unawaited(_radio.leaveChannel(c).catchError((Object _) {}));
    notifyListeners();
    unawaited(sync().catchError((Object _) {}));
  }

  /// A repeater it hears by itself. Only adverts and channel messages count, as damaged packets often look like
  /// another type. A very strong one is a repeater in the same car, which says nothing about the place.
  void _hear(Uint8List f) {
    if (f.length > 5 && f[0] == 0xDB) return _halow(f, DateTime.now());
    if (f.length < 4 || f[0] != 0x88) return;
    final p = AirPacket.read(f, DateTime.now());
    if (p == null || (p.type != 4 && p.type != 5) || p.rssi >= tooStrong) return;
    final direct = towerHeard(f.sublist(3));
    final who = p.flood && p.way.isNotEmpty ? unhex(p.way.last) : direct == null ? null : [direct];
    if (who != null) add(PhoneGps.instance.last, Found.heard, p.snr, who, p.at);
  }

  static const tooStrong = -30; // dBm

  // --- HaLow ---

  DateTime? _noTowerSince;
  static const givesUp = Duration(seconds: 30);
  @visibleForTesting
  void noTowerFor(Duration d) => _noTowerSince = DateTime.now().subtract(d);

  /// What a HopCell radio says every 5 seconds: registration, key, method, bars, dBm, and the start of the
  /// tower's key (core/src/handset.cpp, Handset::status).
  void _halow(Uint8List f, DateTime now) {
    final place = PhoneGps.instance.last, dBm = f[5].toSigned(8);
    if (_link.status?.isTower ?? true) return;
    if (f[1] == 0) {
      _noTowerSince = null;
      // 0: it is connected, but doesn't know the strength yet. A very strong one is in the same car or room.
      if (f[3] == 1 && dBm < tooStrong) add(place, Found.twoWay, dBm.toDouble(), f.length > 8 ? f.sublist(6, 9) : const [], now, halow: true);
      if (f[3] == 1 && dBm == 0) add(place, Found.twoWay, null, const [], now, halow: true);
      return;
    }
    // Only a radio that has a key and may send can say that there is no tower. A banned one, one without a
    // network, or one whose HaLow is locked would paint everything red. 5: it looks, and nothing answers.
    if (f[1] != 5 || f[2] == 0 || !_link.status!.transmits) {
      _noTowerSince = null;
      return;
    }
    // After losing one, or just started, it needs time to find the next.
    if (now.difference(_noTowerSince ??= now) >= givesUp) add(place, Found.dropped, null, const [], now, halow: true);
  }

  /// What it is doing, in words.
  String get state => !wanted
      ? 'Off'
      : !_radio.isOn
      ? 'On. It waits for your radio'
      : PhoneGps.instance.last == null
      ? 'On. It waits for your location'
      : said.isNotEmpty
      ? 'On. $said'
      : _link.isHopCell && _link.status?.lora == false
      ? 'On. It records HaLow'
      : _link.isHopCell
      ? 'On. It records LoRa and HaLow'
      : 'On. It records LoRa';

  Channel? get _channel => _radio.channels.where((c) => c.name == channel).firstOrNull;

  /// Called every 5 seconds. Tests when it is time and you have moved.
  Future<void> look(DateTime now) async {
    if (!isOn || _busy || !_radio.isOn) return;
    _busy = true;
    try {
      if (now.difference(_synced) >= const Duration(minutes: 1)) {
        _synced = now;
        await sync();
      }
      final p = PhoneGps.instance.last;
      // A radio with HaLow only has nothing to test with LoRa.
      if (way == MapWay.listen || (_link.isHopCell && _link.status?.lora == false) || p == null || p.metres > 50 || p.minutes > 1 || now.difference(_last) < every || _air.left > Duration.zero) return;
      final here = LatLng(p.lat, p.lon);
      if (_lastAt != null && const Distance(roundResult: false).as(LengthUnit.Meter, _lastAt!, here) < metres) return;
      final known = at(here), done = known != null && known.kinds & Found.twoWay.bit != 0 && dayOf(now) - known.day < covered;
      // A message goes through the whole network, so not where the map is green already.
      final message = !done && (way == MapWay.messages || (way == MapWay.hybrid && _messageNext));
      if (way == MapWay.messages && done) {
        if (said != _covered) { said = _covered; notifyListeners(); }
        return;
      }
      _last = now;
      _lastAt = here;
      if (message) {
        _messageNext = false;
        await _message(p, now);
      } else if (way == MapWay.trace) {
        await _trace(p, now);
      } else {
        // In a green square the message stays next in turn, for the first square that needs it.
        _messageNext = !done || _messageNext;
        await _question(p, now);
      }
    } on RadioRefused catch (e) {
      said = e.code == 3 ? 'Your radio has no room for one more channel. Leave one, or use Questions.' : e is TooSoon ? said : 'Your radio can\'t do this. Try another way.';
    } catch (_) {
      // The connection to the radio, or no tower. Tried again the next time.
    } finally {
      _busy = false;
      if (hasListeners) notifyListeners();
    }
  }

  static const _covered = 'This square is known already. It waits for the next one.';
  static String _repeaters(int n) => n == 1 ? '1 repeater' : '$n repeaters';

  Future<void> _message(Place p, DateTime now) async {
    var c = _channel;
    if (c == null) {
      c = await _radio.addChannel(channel, Channel.secretOf(channel));
      _radio.setAlerts(c.id, Alerts.muted);
    }
    final all = await _air.echoes(c, now);
    final heard = all.where((e) => e.rssi < tooStrong).toList();
    for (final e in heard) {
      add(p, Found.twoWay, e.snr, unhex(e.id), now);
    }
    // Only a repeater in the same car passed it on: that says nothing either way.
    if (all.isEmpty) add(p, Found.dropped, null, const [], now);
    said = heard.isEmpty ? 'No repeater passed the message on.' : '${_repeaters({for (final e in heard) e.id}.length)} passed the message on.';
  }

  Future<void> _question(Place p, DateTime now) async {
    final all = [for (final n in await _air.whoIsNear(wait: const Duration(seconds: 7))) if ((n.kind == Kind.repeater || n.kind == Kind.room) && n.rssi < tooStrong) n];
    for (final n in all) {
      add(p, Found.answered, n.heard, n.key, now);
    }
    // No answer proves nothing: older repeaters don't know this question.
    said = all.isEmpty ? 'No repeater answered.' : '${_repeaters(all.length)} answered.';
  }

  Future<void> _trace(Place p, DateTime now) async {
    final c = target;
    if (c == null) return;
    final steps = await _air.trace([c.id.substring(0, 2)]);
    if (steps != null) add(p, Found.answered, steps.last.snr, c.key, now);
    said = steps == null ? '${c.name} didn\'t answer.' : '${c.name} answered.';
  }

  // --- The towers ---

  /// Null: it can be done now.
  String? get whyNot => !_radio.isOn || !_link.isHopCell || _link.status?.isTower != false
      ? 'No tower is needed: your map stays on this phone. With a HopCell radio, you also get and share the towers\' map.'
      : (_link.status?.version ?? 0) < firmware
      ? 'Update your radio\'s firmware to share the map.'
      : _link.status?.connected != true
      ? 'No tower in range over HaLow. No tower is needed to record: your map stays on this phone until there is one.'
      : null;

  Future<void>? _syncing;
  String problem = '';

  /// Brings what is new to the tower, then takes what the tower has and the phone doesn't.
  Future<void> sync() => _syncing ??= _sync().whenComplete(() {
    _syncing = null;
    if (hasListeners) notifyListeners();
  });

  Future<void> _sync() async {
    problem = whyNot ?? '';
    if (problem.isNotEmpty) return;
    try {
      while (share && _all(_new).isNotEmpty) {
        final some = _all(_new).values.take(12).toList(), number = Random().nextInt(255) + 1; // 12 fit in one Bluetooth frame
        final f = await _ask([1, number, for (final s in some) ...s.bytes], (f) => f[1] == 5 && f[2] == number);
        _mind(f[3]);
        // Unless it got better while it was on its way. Read again: the person can have switched sharing off.
        final fresh = _all(_new);
        for (final s in some) {
          if (fresh[s.key]?.same(s) ?? false) fresh.remove(s.key);
        }
        _keep(_new, fresh);
      }
      final had = _all(_towers);
      for (var part = 0; part < 16; part++) {
        for (var times = 0; ; times++) {
          final check = Square.check(had.values.where((s) => s.part == part)), got = <Square>[];
          final sub = _radio.frames.listen((f) {
            if (f.length > 3 && f[0] == 0xE7 && f[1] == 3 && f[2] == part) got.addAll(Square.readAll(f.sublist(3)));
          });
          final List<int> end;
          try {
            end = await _ask([2, part, check >> 24, check >> 16 & 255, check >> 8 & 255, check & 255], (f) => f[1] == 4 && f[2] == part && f.length > 5);
          } finally {
            unawaited(sub.cancel());
          }
          _mind(end[5]);
          final count = end[3] << 8 | end[4];
          if (count == 0xFFFF) break; // the phone has it all
          if (count != got.length) {
            // Some were lost over the air.
            if (times < 2) continue;
            throw const _Problem('The connection to the tower is weak. It is tried again later.');
          }
          had.removeWhere((_, s) => s.part == part);
          for (final s in got) {
            had[s.key] = s;
          }
          _keep(_towers, had);
          break;
        }
      }
      _radio.saved.app['mapAt'] = DateTime.now().millisecondsSinceEpoch;
      _radio.saved.changed('app');
    } on _Problem catch (e) {
      problem = e.words;
    } on TimeoutException catch (_) {
      problem = 'The tower didn\'t answer. It may need newer firmware.';
    }
  }

  static void _mind(int answer) {
    if (answer != 0) throw _Problem(const {1: 'The owner of this tower doesn\'t keep the map on it.', 2: 'The tower is busy, or its battery is low. It is tried again later.'}[answer] ?? 'The tower refused it.');
  }

  Future<List<int>> _ask(List<int> f, bool Function(List<int>) mine) async {
    final answer = _radio.frames.where((x) => x.length > 3 && x[0] == 0xE7 && mine(x)).first.timeout(const Duration(seconds: 10));
    unawaited(answer.then((_) {}, onError: (Object _) {})); // sending may fail first
    await _radio.send([0xE7, ...f]);
    return answer;
  }

  DateTime? get got => switch (_radio.saved.app['mapAt']) { final int t => DateTime.fromMillisecondsSinceEpoch(t), _ => null };
}

class _Problem implements Exception {
  final String words;
  const _Problem(this.words);
}

// --- On the map ---

class SignalLayer extends StatelessWidget {
  final bool halow, onlyMine, half;
  const SignalLayer({super.key, required this.halow, required this.onlyMine, this.half = false});
  @override
  Widget build(BuildContext context) {
    final z = MapCamera.of(context).zoom;
    return PolygonLayer(polygons: SignalMap.instance.shapes(z >= 13 ? 1 : z >= 11 ? 3 : z >= 9 ? 9 : 27, halow: halow, onlyMine: onlyMine, half: half));
  }
}

String _signal(Square s, double v) => '${v == v.roundToDouble() ? v.round() : v.toStringAsFixed(1)} ${s.halow ? 'dBm' : 'dB'}';

/// Which repeater or tower it was.
String _nameOf(Square s) {
  final id = hex(s.who);
  if (!s.halow) return nameOf(id);
  return Networks.instance.now?.spots.where((x) => x.key.startsWith(id)).firstOrNull?.name ?? 'Tower ${id.toUpperCase()}';
}

/// What is known about one place, over LoRa and over HaLow.
void squareSheet(BuildContext context, List<Square> all) => unawaited(showModalBottomSheet<void>(
  context: context,
  showDragHandle: true,
  isScrollControlled: true,
  builder: (c) => SafeArea(
    child: SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final s in all) ...[
            Text('${s.halow ? 'HaLow' : 'LoRa'} here', style: smallTitle(c)),
            for (final k in Found.values)
              if (s.kinds & k.bit != 0) ListTile(leading: _Dot(k), title: Text(k.wordsOf(halow: s.halow).$1), subtitle: Text(k.wordsOf(halow: s.halow).$2)),
            if (s.signal case final v?) ListTile(leading: const Icon(Icons.network_cell), title: Text('Best signal: ${_signal(s, v)}'), subtitle: s.who.isEmpty ? null : Text(_nameOf(s))),
            ListTile(leading: const Icon(Icons.event), title: Text('Last: ${MaterialLocalizations.of(c).formatMediumDate(DateTime.fromMillisecondsSinceEpoch(s.day * 86400000, isUtc: true))}')),
          ],
        ],
      ),
    ),
  ),
));

class _Dot extends StatelessWidget {
  final Found kind;
  const _Dot(this.kind);
  @override
  Widget build(BuildContext context) => Container(width: 24, height: 24, decoration: BoxDecoration(color: kind.color, borderRadius: BorderRadius.circular(5)));
}

// --- Its page in Tools ---

class SignalMapScreen extends StatefulWidget {
  const SignalMapScreen({super.key});
  @override
  State<SignalMapScreen> createState() => _SignalMapScreenState();
}

class _SignalMapScreenState extends State<SignalMapScreen> {
  final _map = SignalMap.instance;

  Future<void> _pickWay() async {
    final w = await showModalBottomSheet<MapWay>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (c) => SafeArea(child: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, children: [
        for (final w in MapWay.values) ListTile(title: Text(w.words), subtitle: Text(w.about), trailing: w == _map.way ? const Icon(Icons.check) : null, onTap: () => Navigator.pop(c, w)),
      ]))),
    );
    if (w == null || !mounted) return;
    if (w == MapWay.trace) {
      final all = _radio.contacts.where((c) => c.repeats).toList()..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
      if (all.isEmpty) return say(context, 'Your radio knows no repeaters yet.');
      final to = await showModalBottomSheet<Contact>(
        context: context,
        showDragHandle: true,
        builder: (c) => SafeArea(child: ListView(shrinkWrap: true, children: [
          for (final x in all) ListTile(leading: HexIcon(kindIcon(x.kind), size: 36), title: Text(x.name), onTap: () => Navigator.pop(c, x)),
        ])),
      );
      if (to == null) return;
      _map.target = to;
    }
    _map.way = w;
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([_map, _radio, _link]),
    builder: (context, _) {
      final mine = _map.mine.length, got = _map.got, why = _map.whyNot ?? _map.problem;
      String squares(int n) => n == 1 ? '1 square' : '$n squares';
      String both(Iterable<Square> all) {
        final h = all.where((s) => s.halow).length;
        return '${all.length - h} LoRa and ${squares(h).replaceFirst(' ', ' HaLow ')}';
      }

      return Scaffold(
        appBar: AppBar(title: const Text('Signal map')),
        body: SafeArea(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(0, 8, 0, 24),
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Text('It records how well LoRa and HaLow work in each square of 100 metres, wherever you go. LoRa works with any radio, HaLow needs a HopCell radio. Turn it on or off in Settings, and see it on the map with LoRa signal and HaLow signal in the map\'s Layers menu.', style: softText(context, 15.5)),
              ),
              const SizedBox(height: 16),
              Panel(children: [
                PanelRow(title: 'How it tests LoRa', about: _map.way == MapWay.trace ? 'One repeater: ${_map.target?.name ?? 'none chosen'}' : _map.way.words, trailing: const Icon(Icons.chevron_right), onTap: () => unawaited(_pickWay())),
                PanelRow(title: 'You recorded ${both(_map.mine)}', about: _map.state),
              ]),
              const SizedBox(height: 16),
              Panel(children: [
                SwitchListTile(
                  title: Text('Share mine with the towers', style: rowTitle(context)),
                  subtitle: Text('Everyone on your network, and on networks joined to it, sees these squares: the signal and the day, not your name. Leave it off if nobody should know where you drive', style: softText(context)),
                  value: _map.share,
                  onChanged: (v) => _map.share = v,
                ),
                PanelRow(
                  explains: true,
                  title: _map.towers.isEmpty ? 'From the towers: nothing yet' : 'From the towers: ${both(_map.towers)}',
                  about: [
                    if (why.isNotEmpty) why else if (got != null) 'Updated ${shortTime(context, got)}',
                    if (_map.waiting > 0) '${squares(_map.waiting)} of yours not sent yet',
                  ].join('. ').replaceAll('.. ', '. '), // some reasons are whole sentences
                  trailing: _map._syncing != null ? const SizedBox(width: 24, height: 24, child: CircularProgressIndicator(strokeWidth: 3)) : IconButton(tooltip: 'Update now', onPressed: _map.whyNot != null ? null : () { unawaited(_map.sync().catchError((Object _) {})); setState(() {}); }, icon: const Icon(Icons.refresh)),
                ),
              ]),
              Padding(padding: const EdgeInsets.fromLTRB(16, 22, 16, 8), child: Text('Colours for LoRa', style: smallTitle(context))),
              // Nothing records "sent only" or "no route" yet, so they would only raise questions here.
              Panel(children: [for (final k in Found.values) if (k != Found.sent && k != Found.dead) PanelRow(explains: true, leading: _Dot(k), title: k.words, about: k.about)]),
              Padding(padding: const EdgeInsets.fromLTRB(16, 22, 16, 8), child: Text('Colours for HaLow', style: smallTitle(context))),
              Panel(children: [for (final k in const [Found.twoWay, Found.dropped]) PanelRow(explains: true, leading: _Dot(k), title: k.wordsOf(halow: true).$1, about: k.wordsOf(halow: true).$2)]),
              if (mine > 0)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 20, 16, 0),
                  child: OutlinedButton(
                    onPressed: () async {
                      if (await sure(context, 'Delete your record?', 'It is removed from your phone. Squares that the towers have stay there.', 'Delete')) _map.clear();
                    },
                    child: const Text('Delete my record'),
                  ),
                ),
            ],
          ),
        ),
      );
    },
  );
}
