// Places in messages: a pin, a line drawn on the map, and where someone is right now.
// They are plain text, so other MeshCore apps can show them too.
import 'dart:convert';
import 'dart:math';

import 'package:latlong2/latlong.dart';

const _number = r'-?\d{1,3}\.\d{3,7}';
final _pair = RegExp('(?<![\\d.])($_number), ?($_number)(?![\\d.]*\\d)');

LatLng? _read(String lat, String lon) {
  final a = double.parse(lat), b = double.parse(lon);
  return a.abs() > 90 || b.abs() > 180 || (a == 0 && b == 0) ? null : LatLng(a, b);
}

String inNumbers(LatLng p) => '${p.latitude.toStringAsFixed(5)}, ${p.longitude.toStringAsFixed(5)}';

/// The first place a message says, in any words. An SOS has one too.
LatLng? placeIn(String text) {
  final m = _pair.firstMatch(text);
  return m == null ? null : _read(m[1]!, m[2]!);
}

// --- A pin ---

const pinName = 40; // the most letters in a name

String pinText(String name, LatLng p) => 'Pin: $name. ${inNumbers(p)}';

(String, LatLng)? readPin(String text) {
  final m = RegExp('^Pin: (.{1,60})\\. ($_number), ($_number)\$').firstMatch(text);
  final p = m == null ? null : _read(m[2]!, m[3]!);
  return p == null ? null : (m![1]!, p);
}

// --- Where someone is, for a while ---

String liveText(LatLng p, double metres, Duration left) => 'Live: ${inNumbers(p)}, within ${metres.ceil()} m. For ${max(1, (left.inSeconds / 60).ceil())} more min.';
const liveEnd = 'Live: ended.';
bool isLive(String text) => text == liveEnd || readLive(text) != null;

(LatLng, int metres, Duration left)? readLive(String text) {
  final m = RegExp('^Live: ($_number), ($_number), within (\\d{1,5}) m\\. For (\\d{1,4}) more min\\.\$').firstMatch(text);
  final p = m == null ? null : _read(m[1]!, m[2]!);
  return p == null ? null : (p, int.parse(m![3]!), Duration(minutes: int.parse(m[4]!)));
}

// --- After an SOS ---

const sosUpdate = 'SOS update.', sosOver = 'SOS cancelled. I am safe.';

// --- A line ---

/// Google's published way to write a line in few letters, at 5 decimals.
String _short(List<LatLng> line) {
  final out = StringBuffer();
  var lat = 0, lon = 0;
  void put(int v) {
    var n = v < 0 ? ~(v << 1) : v << 1;
    while (n >= 32) {
      out.writeCharCode((32 | n & 31) + 63);
      n >>= 5;
    }
    out.writeCharCode(n + 63);
  }

  for (final p in line) {
    final a = (p.latitude * 1e5).round(), b = (p.longitude * 1e5).round();
    put(a - lat);
    put(b - lon);
    lat = a;
    lon = b;
  }
  return out.toString();
}

/// The line with only the points that matter: none of the others is further than [metres] from it.
List<LatLng> simpler(List<LatLng> line, double metres) {
  if (line.length < 3) return line;
  final keep = List.filled(line.length, false)..first = true..last = true;
  final east = cos(line.first.latitude * pi / 180) * 111320;
  final at = [for (final p in line) Point(p.longitude * east, p.latitude * 111320)];
  final todo = [(0, line.length - 1)];
  while (todo.isNotEmpty) {
    final (a, b) = todo.removeLast();
    var worst = 0.0, where = -1;
    final d = at[b] - at[a], long = d.x * d.x + d.y * d.y;
    for (var i = a + 1; i < b; i++) {
      final e = at[i] - at[a], t = long == 0 ? 0.0 : ((e.x * d.x + e.y * d.y) / long).clamp(0.0, 1.0);
      final off = at[i].distanceTo(Point(at[a].x + d.x * t, at[a].y + d.y * t));
      if (off > worst) (worst, where) = (off, i);
    }
    if (worst > metres) {
      keep[where] = true;
      todo.addAll([(a, where), (where, b)]);
    }
  }
  return [for (var i = 0; i < line.length; i++) if (keep[i]) line[i]];
}

/// A line as one message: as exact as fits.
String lineText(List<LatLng> line, [int most = 133]) {
  for (var metres = 2.0;; metres *= 1.4) {
    final s = _short(simpler(line, metres));
    if (utf8.encode(s).length <= most - 6) return 'Line: $s';
  }
}

List<LatLng>? readLine(String text) {
  if (!text.startsWith('Line: ') || text.length < 14 || text.length > 150) return null;
  final s = text.substring(6), out = <LatLng>[];
  var i = 0, lat = 0, lon = 0;
  int? take() {
    var v = 0, shift = 0;
    while (i < s.length && shift < 30) {
      final c = s.codeUnitAt(i++) - 63;
      if (c < 0 || c > 63) return null;
      v |= (c & 31) << shift;
      shift += 5;
      if (c < 32) return v & 1 != 0 ? ~(v >> 1) : v >> 1;
    }
    return null;
  }

  while (i < s.length) {
    final a = take(), b = take();
    if (a == null || b == null) return null;
    lat += a;
    lon += b;
    if (lat.abs() > 9000000 || lon.abs() > 18000000) return null;
    out.add(LatLng(lat / 1e5, lon / 1e5));
  }
  return out.length < 2 ? null : out;
}
