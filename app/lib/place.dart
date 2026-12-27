// Where the phone is, for an SOS. It is read only when the emergency button is used.
import 'package:flutter/services.dart';

const _phone = MethodChannel('hopcell/place');

/// The phone's newest place, at once, however old. Never asks for anything.
Future<Place?> knownPlace() => _read('known', const Duration(seconds: 1));

/// The phone's place, measured now. Asks for permission the first time. Null: it could not.
Future<Place?> findPlace() => _read('find', const Duration(seconds: 75));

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

Future<Place?> _read(String what, Duration wait) async {
  try {
    final m = await _phone.invokeMapMethod<String, double>(what).timeout(wait);
    return m == null ? null : Place(m['lat']!, m['lon']!, m['metres']!, m['minutes']!);
  } catch (_) {
    return null;
  }
}
