// Where the phone is, for an SOS. It is read only when the emergency button is used.
import 'package:flutter/services.dart';

const _phone = MethodChannel('hopcell/place');

/// A place the phone measured in the last two minutes, at once, or null. Never asks for anything.
Future<String?> knownPlace() => _read('known', const Duration(seconds: 1));

/// The phone's place, measured now. Asks for permission the first time. Null: it could not.
Future<String?> findPlace() => _read('find', const Duration(seconds: 75));

Future<String?> _read(String what, Duration wait) async {
  try {
    final m = await _phone.invokeMapMethod<String, double>(what).timeout(wait);
    if (m == null) return null;
    return '${m['lat']!.toStringAsFixed(5)}, ${m['lon']!.toStringAsFixed(5)}, within ${m['metres']!.ceil()} m';
  } catch (_) {
    return null;
  }
}
