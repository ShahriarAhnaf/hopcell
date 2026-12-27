// The shape of the land: whether a hill stands between two antennas, and what one antenna could reach.
// These are estimates. Trees, buildings and small bumps are not in the data.
import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart' show LatLngBounds;
import 'package:http/http.dart' as http;
import 'package:image/image.dart' as img;
import 'package:latlong2/latlong.dart';
import 'package:path_provider/path_provider.dart';

import 'look.dart';
import 'person_tools.dart' show howFar;

/// One square of heights, 256 by 256.
class Heights {
  static const zoom = 11, side = 256; // about 50 metres between points in Canada
  final int x, y;
  final Float32List metres;
  const Heights(this.x, this.y, this.metres);

  /// The height is written in the colours: red * 256 + green + blue / 256 - 32768.
  static Heights? read(int x, int y, Uint8List png) {
    final p = img.decodePng(png);
    if (p == null || p.width != side || p.height != side) return null;
    final out = Float32List(side * side);
    for (final c in p) {
      out[c.y * side + c.x] = c.r * 256 + c.g + c.b / 256 - 32768;
    }
    return Heights(x, y, out);
  }
}

/// Several squares as one piece of land.
class Land {
  final Map<int, Heights> _all;
  Land(Iterable<Heights> all) : _all = {for (final h in all) _key(h.x, h.y): h};
  static int _key(int x, int y) => x * 4096 + y;

  static (double, double) place(LatLng p) {
    final r = p.latitude.clamp(-85.0, 85.0) * pi / 180, n = 1 << Heights.zoom;
    return ((p.longitude + 180) / 360 * n, (1 - log(tan(r) + 1 / cos(r)) / pi) / 2 * n);
  }

  /// Between the four nearest points. NaN: that square is missing.
  double at(LatLng p) {
    final (x, y) = place(p);
    final px = x * Heights.side - .5, py = y * Heights.side - .5, ix = px.floor(), iy = py.floor(), fx = px - ix, fy = py - iy;
    double one(int a, int b) => _all[_key(a >> 8, b >> 8)]?.metres[(b & 255) * Heights.side + (a & 255)] ?? double.nan;
    return (one(ix, iy) * (1 - fx) + one(ix + 1, iy) * fx) * (1 - fy) + (one(ix, iy + 1) * (1 - fx) + one(ix + 1, iy + 1) * fx) * fy;
  }

  /// The squares needed to see from corner to corner.
  static Set<(int, int)> squares(LatLngBounds b) {
    final (x1, y1) = place(b.northWest);
    final (x2, y2) = place(b.southEast);
    const n = 1 / Heights.side;
    return {for (var x = (x1 - n).floor(); x <= (x2 + n).floor(); x++) for (var y = (y1 - n).floor(); y <= (y2 + n).floor(); y++) (x, y)};
  }
}

const _earth = 6371000.0 * 4 / 3; // radio bends a little with the earth
const _d = Distance(roundResult: false);

/// How far the ground rises above the straight line between two places, by the curve of the earth.
double _bulge(double from, double to) => from * to / (2 * _earth);

class Sight {
  final double metres; // how far
  final List<double> ground, line; // at equal steps: the land with the earth's curve, and the straight line above it
  final double room; // the least free height above the ground, in metres. Below zero: blocked
  final double wanted; // what a good signal needs there
  final double where; // how far along that is
  const Sight(this.metres, this.ground, this.line, this.room, this.wanted, this.where);

  bool get blocked => room < 0;
  bool get clear => room >= wanted;
  String get words => blocked
      ? 'Blocked by the land'
      : clear
      ? 'Clear'
      : 'Just clear';
  String get about => blocked
      ? 'The ground is ${(-room).ceil()} m too high, ${howFar(where)} from the first place. A signal may still bend over it if that is only a little.'
      : clear
      ? 'Nothing in the land is in the way.'
      : 'The ground comes close to the line ${howFar(where)} from the first place. The signal will be weaker. About ${(wanted - room).ceil()} m higher would be better.';
}

/// Whether two antennas see each other. The heights are above the ground.
Sight? sightBetween(Land land, LatLng a, double highA, LatLng b, double highB, {double megahertz = 910}) {
  final metres = _d.as(LengthUnit.Meter, a, b), n = (metres / 40).round().clamp(2, 1500), ground = <double>[], line = <double>[];
  for (var i = 0; i <= n; i++) {
    final t = i / n, h = land.at(LatLng(a.latitude + (b.latitude - a.latitude) * t, a.longitude + (b.longitude - a.longitude) * t));
    if (h.isNaN) return null;
    ground.add(h + _bulge(metres * t, metres * (1 - t)));
  }
  final from = ground.first + highA, to = ground.last + highB;
  var room = double.infinity, wanted = 0.0, where = 0.0, worst = double.infinity;
  for (var i = 0; i <= n; i++) {
    final t = i / n;
    line.add(from + (to - from) * t);
    if (i == 0 || i == n) continue;
    // 60% of the first Fresnel zone is what a radio wants to have free.
    final need = .6 * sqrt(299.792458 / megahertz * metres * t * (1 - t)), free = line[i] - ground[i];
    if (free - need < worst) (worst, room, wanted, where) = (free - need, free, need, metres * t);
  }
  return Sight(metres, ground, line, room, wanted, where);
}

/// A picture of the places an antenna sees, to lay over the map.
class Reach {
  final LatLngBounds bounds;
  final Uint8List png;
  final double share; // of the circle
  const Reach(this.bounds, this.png, this.share);
}

LatLngBounds _square(LatLng p, double metres) {
  final north = metres / 111320, east = metres / (111320 * cos(p.latitude * pi / 180));
  return LatLngBounds(LatLng(p.latitude - north, p.longitude - east), LatLng(p.latitude + north, p.longitude + east));
}

/// Walks outwards in every direction. A place is seen if nothing before it stands higher against the sky.
Reach? reachFrom((Land, LatLng, double high, double metres, int colour) q) {
  final (land, p, high, metres, colour) = q;
  const size = 320, person = 1.5;
  final b = _square(p, metres), base = land.at(p), seen = Uint8List(size * size), step = metres / (size / 2);
  if (base.isNaN) return null;
  final eye = base + high, perNorth = 1 / 111320, perEast = 1 / (111320 * cos(p.latitude * pi / 180));
  var all = 0, good = 0;
  for (var ray = 0; ray < size * 4; ray++) {
    final angle = ray / (size * 4) * 2 * pi, north = cos(angle), east = sin(angle);
    var highest = double.negativeInfinity;
    for (var d = step; d <= metres; d += step) {
      final h = land.at(LatLng(p.latitude + north * d * perNorth, p.longitude + east * d * perEast));
      if (h.isNaN) break;
      final drop = d * d / (2 * _earth), slope = (h - drop - eye) / d;
      final yes = (h + person - drop - eye) / d >= highest;
      if (slope > highest) highest = slope;
      all++;
      if (!yes) continue;
      good++;
      final x = ((east * d / metres + 1) / 2 * size).floor().clamp(0, size - 1), y = ((1 - north * d / metres) / 2 * size).floor().clamp(0, size - 1);
      seen[y * size + x] = 1;
    }
  }
  final out = img.Image(width: size, height: size, numChannels: 4);
  for (var y = 0; y < size; y++) {
    for (var x = 0; x < size; x++) {
      if (seen[y * size + x] == 1) out.setPixelRgba(x, y, colour >> 16 & 255, colour >> 8 & 255, colour & 255, 95);
    }
  }
  return Reach(b, img.encodePng(out), all == 0 ? 0 : good / all);
}

/// The heights, from the phone, or from the internet the first time.
class Terrain {
  static http.Client client = http.Client();
  static const thanks = 'Heights: Terrain Tiles from Mapzen. Contains information licensed under the Open Government Licence – Canada, and data from the U.S. Geological Survey and NASA.';
  static const most = 120; // squares at once
  static final Map<(int, int), Heights> _near = {};

  static Future<Directory> folder() async => Directory('${(await getApplicationSupportDirectory()).path}/hopcell_heights').create(recursive: true);

  static Future<Heights> _one(int x, int y) async {
    final had = _near[(x, y)];
    if (had != null) return had;
    final f = File('${(await folder()).path}/${Heights.zoom}_${x}_$y.png');
    Uint8List png;
    if (await f.exists()) {
      png = await f.readAsBytes();
    } else {
      final a = await client.get(Uri.parse('https://s3.amazonaws.com/elevation-tiles-prod/terrarium/${Heights.zoom}/$x/$y.png'), headers: const {'User-Agent': 'HopCell'}).timeout(const Duration(seconds: 20));
      if (a.statusCode != 200) throw HttpException('${a.statusCode}');
      png = a.bodyBytes;
    }
    final h = Heights.read(x, y, png);
    if (h == null) throw const FormatException('heights');
    if (!await f.exists()) {
      final part = File('${f.path}.new');
      await part.writeAsBytes(png);
      await part.rename(f.path);
    }
    if (_near.length > 60) _near.clear();
    return _near[(x, y)] = h;
  }

  /// Null: it is not on the phone, and there is no internet.
  static Future<Land?> land(LatLngBounds b) async {
    final want = Land.squares(b);
    if (want.length > most) return null;
    try {
      return Land(await Future.wait([for (final (x, y) in want) _one(x, y)]));
    } catch (_) {
      return null;
    }
  }

  static Future<Land?> around(LatLng p, double metres) => land(_square(p, metres * 1.02));
  static Future<Land?> between(LatLng a, LatLng b) => land(LatLngBounds.fromPoints([a, b]));

  @visibleForTesting
  static void forget() => _near.clear();
}

const _noLand = 'The heights of this area are not on your phone yet. It needs internet once to get them.';

// --- Line of sight ---

class SightScreen extends StatefulWidget {
  final String from, to;
  final LatLng a, b;
  const SightScreen(this.from, this.a, this.to, this.b, {super.key});
  @override
  State<SightScreen> createState() => _SightScreenState();
}

class _SightScreenState extends State<SightScreen> {
  static const _longest = 150000.0;
  Land? _land;
  bool _busy = true;
  double _highA = 2, _highB = 6;

  double get _far => _d.as(LengthUnit.Meter, widget.a, widget.b);

  @override
  void initState() {
    super.initState();
    unawaited(_read());
  }

  Future<void> _read() async {
    if (!_busy) setState(() => _busy = true);
    final land = _far > _longest || _far < 10 ? null : await Terrain.between(widget.a, widget.b);
    if (!mounted) return;
    setState(() {
      _busy = false;
      _land = land;
    });
  }

  Widget _height(String who, double v, void Function(double) f) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text('$who: antenna ${v.round()} m above the ground', style: softText(context, 15.5)),
      Slider(value: v, min: 1, max: 60, divisions: 59, label: '${v.round()} m', onChanged: f),
    ],
  );

  @override
  Widget build(BuildContext context) {
    final l = Look.of(context), land = _land, s = land == null ? null : sightBetween(land, widget.a, _highA, widget.b, _highB);
    return Scaffold(
      appBar: AppBar(title: const Text('Line of sight')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Text('${widget.from} to ${widget.to}, ${howFar(_far)}', style: softText(context, 16)),
            const SizedBox(height: 12),
            if (_busy)
              Text('Reading the land...', style: smallTitle(context))
            else if (s == null) ...[
              Text(_far > _longest ? 'That is too far for this.' : _far < 10 ? 'Those are the same place.' : _noLand, style: smallTitle(context)),
              const SizedBox(height: 12),
              if (_far <= _longest && _far >= 10) FilledButton(onPressed: () => unawaited(_read()), child: const Text('Try again')),
            ] else ...[
              Text(s.words, style: bigTitle(context).copyWith(color: s.blocked ? l.red : null)),
              const SizedBox(height: 4),
              Text(s.about, style: softText(context, 15.5)),
              const SizedBox(height: 16),
              SizedBox(height: 200, child: CustomPaint(painter: _Side(s, l.ink, s.blocked ? l.red : l.pine, l.line))),
              const SizedBox(height: 16),
              _height(widget.from, _highA, (v) => setState(() => _highA = v)),
              _height(widget.to, _highB, (v) => setState(() => _highB = v)),
              const SizedBox(height: 8),
              Text('This is an estimate. Trees and buildings are not in it.\n\n${Terrain.thanks}', style: softText(context, 13.5)),
            ],
          ],
        ),
      ),
    );
  }
}

/// The land from the side, and the line between the antennas.
class _Side extends CustomPainter {
  final Sight s;
  final Color ink, sight, land;
  const _Side(this.s, this.ink, this.sight, this.land);
  @override
  void paint(Canvas canvas, Size size) {
    final low = s.ground.reduce(min), high = max(s.ground.reduce(max), s.line.reduce(max)), tall = max(high - low, 30) * 1.1;
    Offset at(int i, double h) => Offset(size.width * i / (s.ground.length - 1), size.height - 6 - (h - low) / tall * (size.height - 12));
    final edge = Path()..moveTo(0, size.height);
    for (var i = 0; i < s.ground.length; i++) {
      final p = at(i, s.ground[i]);
      edge.lineTo(p.dx, p.dy);
    }
    edge
      ..lineTo(size.width, size.height)
      ..close();
    canvas
      ..drawPath(edge, Paint()..color = land)
      ..drawPath(edge, Paint()..color = ink..style = PaintingStyle.stroke..strokeWidth = 1.5)
      ..drawLine(at(0, s.line.first), at(s.line.length - 1, s.line.last), Paint()..color = sight..strokeWidth = 3);
  }

  @override
  bool shouldRepaint(_Side old) => old.s != s;
}

/// Works it out away from the screen, so the app doesn't stand still.
Future<(Reach?, String?)> workOutReach(LatLng p, double high, double metres, Color c) async {
  final land = await Terrain.around(p, metres);
  if (land == null) return (null, _noLand);
  final r = await compute(reachFrom, (land, p, high, metres, c.toARGB32()));
  return r == null ? (null, _noLand) : (r, null);
}
