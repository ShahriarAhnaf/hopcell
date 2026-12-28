// Where the phone is: for an SOS, and for a radio without its own GPS if its owner turned that on.
import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:latlong2/latlong.dart' as map;

import 'link.dart';
import 'radio/frames.dart';
import 'radio/radio.dart';

final _link = HopCellLink.instance;
final _radio = _link.radio;
const _phone = MethodChannel('hopcell/place');

/// The phone's newest place, at once, however old. Never asks for anything.
Future<Place?> knownPlace() => _read('known', const Duration(seconds: 1), PhoneGps.sosMetres);

/// The phone's place, measured now. Asks for permission the first time. Null: it could not.
Future<Place?> findPlace() => _read('find', const Duration(seconds: 75), PhoneGps.sosMetres);

/// Where the phone was, and how many minutes ago.
class Place {
  final double lat, lon, metres, minutes;
  const Place(this.lat, this.lon, this.metres, this.minutes);

  /// An SOS only says a place from the last 15 minutes.
  bool get fresh => minutes < 15;
  String get _ago => minutes < 1 ? 'under 1 min' : minutes < 120 ? '${minutes.floor()} min' : minutes < 48 * 60 ? '${minutes ~/ 60} h' : '${minutes ~/ 1440} days';
  String get lock => 'Last GPS lock: $_ago ago';
  String get words => '${lat.toStringAsFixed(5)}, ${lon.toStringAsFixed(5)}, within ${metres.ceil()} m. $lock';
}

/// The part of an SOS that says where.
String inSos(Place? p) => p == null ? 'No location available. No GPS lock.' : p.fresh ? 'I am at ${p.words}.' : 'No location available. ${p.lock}.';

Place _place(Map<String, double> m) => Place(m['lat']!, m['lon']!, m['metres']!, m['minutes']!);

Future<Place?> _read(String what, Duration wait, int metres) async {
  try {
    final m = await _phone.invokeMapMethod<String, double>(what, metres).timeout(wait);
    return m == null ? null : _place(m);
  } catch (_) {
    return null;
  }
}

/// The phone's GPS, for a connected radio that has none.
class PhoneGps extends ChangeNotifier {
  static final PhoneGps instance = PhoneGps._();
  PhoneGps._();

  /// What the sliders can be set to, in metres.
  static const steps = [5, 10, 20, 50, 100, 200, 500, 1000];
  static int get metres => _radio.saved.app['placeMetres'] as int? ?? 50;
  static int get sosMetres => _radio.saved.app['sosMetres'] as int? ?? 50;
  static bool get isOn => _radio.choice('phoneGps', usually: false);

  /// Firmware 4 and older put every place in their adverts, and don't know the phone's.
  static bool get tooOld => _link.isHopCell && (_link.status?.version ?? 5) < 5;

  bool? own; // whether the radio has its own GPS. Null: not known yet
  bool _asking = false, _going = false;
  Place? _last, _given;
  DateTime _at = DateTime.now(), _givenAt = DateTime.now();

  /// The newest place that came in, with its age now.
  Place? get last => _older(_last, _at);

  /// Every place, as it comes in.
  Stream<Place> get places => _places.stream;
  final _places = StreamController<Place>.broadcast(sync: true);

  /// What else follows the phone, and how many seconds between places: a trail, a shared location, an area.
  final Map<String, int> _others = {};
  int _every = 0; // what the phone was asked for

  /// Asks Android the first time. False: the phone's owner didn't allow it. Without [ask], no question pops up, and
  /// if it isn't allowed, no places come.
  Future<bool> follow(String who, int seconds, {bool ask = true}) async {
    if (ask && await _call<bool>('allow') != true) return false;
    _others[who] = seconds;
    look();
    return true;
  }

  void leave(String who) {
    if (_others.remove(who) != null) look(changed: true);
  }

  /// A radio without its own GPS wants the phone's.
  bool get _forRadio => _radio.isOn && isOn && own == false && !tooOld && _link.status?.isTower != true;
  static Place? _older(Place? p, DateTime at) => p == null ? null : Place(p.lat, p.lon, p.metres, p.minutes + DateTime.now().difference(at).inSeconds / 60);

  void start() {
    _phone.setMethodCallHandler((c) async {
      if (c.method == 'here') await _take(_place((c.arguments as Map).cast<String, double>()));
    });
    _radio.addListener(look);
    _link.addListener(look);
    look();
  }

  @visibleForTesting
  void end() {
    _radio.removeListener(look);
    _link.removeListener(look);
    own = _last = _given = null;
    _asking = _going = false;
    _others.clear();
  }

  /// Starts or stops it, as things are now.
  void look({bool changed = false}) {
    if (!_radio.isOn) own = _given = null;
    if (_radio.isOn && !(_radio.self == null || _radio.loading || (_link.isHopCell && _link.status == null))) _lookAtRadio();
    final want = _forRadio || _others.isNotEmpty;
    if (want && (!_going || _every != _wanted)) unawaited(_watch());
    if (!want && _going) unawaited(_stop(off: !isOn || changed));
  }

  int get _wanted => [if (_forRadio) 300, ..._others.values].fold(300, min);

  void _lookAtRadio() {
    if (_link.isHopCell) {
      final gps = _link.devices.where((d) => d.name == 'gps').firstOrNull;
      if (gps != null) _know(gps.current.isNotEmpty);
    } else if (own == null) {
      unawaited(_askRadio());
    }
  }

  void _know(bool v) {
    if (own == v) return;
    own = v;
    notifyListeners();
  }

  /// A MeshCore radio lists its GPS with its sensors.
  Future<void> _askRadio() async {
    if (_asking) return;
    _asking = true;
    try {
      _know(FrameReader(await _radio.ask([40], {21})).rest().split(',').contains('gps:1'));
    } on RadioRefused catch (_) {
      if (_radio.isOn) _know(false); // it doesn't know the question
    } catch (_) {
      // No answer: asked again the next time something changes.
    } finally {
      _asking = false;
    }
    if (own != null) look();
  }

  Future<T?> _call<T>(String what, [Object? about]) async {
    try {
      return await _phone.invokeMethod<T>(what, about);
    } catch (e) {
      _link.event('Phone GPS: ${e.runtimeType}');
      return null;
    }
  }

  Future<void> _watch() async {
    _going = true;
    _every = _wanted;
    if (await _call<bool>('watch', [min(metres, sosMetres), _every]) != true) {
      _going = false;
      if (isOn) _radio.choose('phoneGps', false); // Android's permission was taken away
    }
  }

  Future<void> _stop({required bool off}) async {
    _going = false;
    await _call<void>('stop', off);
  }

  /// False: the phone's owner didn't allow it.
  Future<bool> turn({required bool on}) async {
    if (on && await _call<bool>('allow') != true) return false;
    _radio.choose('phoneGps', on);
    if (!on) {
      _last = _given = null;
      if (_link.isHopCell && !tooOld) await _radio.send([0xCF]).catchError((Object _) {});
      await _stop(off: true);
    }
    look();
    notifyListeners();
    return true;
  }

  void setMetres(int v, {required bool sos}) {
    _radio.saved.app[sos ? 'sosMetres' : 'placeMetres'] = v;
    _radio.saved.changed('app');
    notifyListeners();
    if (!_going) return;
    unawaited(_watch());
    if (last != null) unawaited(_use(last!));
  }

  /// Back on screen: Android may have refused it in the background.
  void again() {
    if (_going) unawaited(_watch());
  }

  Future<void> _take(Place p) async {
    _last = p;
    _at = DateTime.now();
    notifyListeners();
    _places.add(p);
    await _use(p);
  }

  Future<void> _use(Place p) async {
    if (!_going || !_forRadio || !p.fresh) return;
    try {
      // The radio's own SOS button. A rough place never replaces a good one that still counts.
      final had = _older(_given, _givenAt);
      if (_link.isHopCell && (p.metres <= sosMetres || had == null || !had.fresh || p.metres <= had.metres)) {
        _given = p;
        _givenAt = DateTime.now();
        final m = p.metres.ceil().clamp(1, 9999), s = (p.minutes * 60).round().clamp(0, 65535);
        await _radio.send([0xCF, ...le32((p.lat * 1e6).round()), ...le32((p.lon * 1e6).round()), m & 255, m >> 8, s & 255, s >> 8]);
      }
      // The regular location. Radios write it to their memory, so only when it really moved.
      final me = _radio.self;
      if (me == null || p.metres > metres) return;
      double moved() => const map.Distance().as(map.LengthUnit.Meter, map.LatLng(me.lat, me.lon), map.LatLng(p.lat, p.lon));
      if (!_radio.hasPlace || moved() > max(10, metres)) await _radio.movePlace(p.lat, p.lon);
    } catch (e) {
      _link.event('Phone GPS not given to the radio: ${e.runtimeType}');
    }
  }
}
