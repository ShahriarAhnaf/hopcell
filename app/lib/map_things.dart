// What the map keeps on the phone: pins, lines, areas to watch, trails and a saved map. And sharing where you are for a while.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:http/http.dart' as http;
import 'package:latlong2/latlong.dart';
import 'package:path_provider/path_provider.dart';

import 'channels.dart' show ofHopCell;
import 'place.dart';
import 'places.dart';
import 'radio/frames.dart';
import 'radio/radio.dart';

final _radio = MeshRadio.instance;
double _metres(LatLng a, LatLng b) => const Distance(roundResult: false).as(LengthUnit.Meter, a, b);

class Pin {
  final String name;
  final LatLng at;
  const Pin(this.name, this.at);
}

class DrawnLine {
  final String name;
  final List<LatLng> points;
  const DrawnLine(this.name, this.points);
}

class Area {
  final String name, who; // who: one contact, or empty for everyone
  final LatLng at;
  final int metres;
  final Set<String> inside, known; // who is in it now, and whose place was seen at all
  Area(this.name, this.at, this.metres, {this.who = '', Set<String>? inside, Set<String>? known}) : inside = inside ?? {}, known = known ?? {};
}

/// Someone who shares where they are at this moment.
class LivePerson {
  final String name;
  final LatLng at;
  final int metres;
  final DateTime seen, until;
  const LivePerson(this.name, this.at, this.metres, this.seen, this.until);
}

class MapThings extends ChangeNotifier {
  MapThings._();
  static final MapThings instance = MapThings._();

  /// Someone came into an area, or left it.
  void Function(String title, String text)? onArea;
  bool _started = false;

  void start() {
    if (_started) return;
    _started = true;
    _radio.addListener(lookAtAreas);
  }

  void _keep(String what, List<Object?> all) {
    _radio.saved.app[what] = all;
    _radio.saved.changed('app');
    notifyListeners();
  }

  List<Object?> _all(String what) => _radio.saved.app[what] as List? ?? const [];
  static LatLng? _at(Map<Object?, Object?> m) => switch ((m['lat'], m['lon'])) { (final num a, final num b) when a.abs() <= 90 && b.abs() <= 180 => LatLng(a.toDouble(), b.toDouble()), _ => null };

  // --- Pins ---

  List<Pin> get pins => [for (final p in _all('pins')) if (p is Map) if (_at(p) case final at?) Pin('${p['name']}', at)];
  void _keepPins(Iterable<Pin> all) => _keep('pins', [for (final p in all) {'name': p.name, 'lat': p.at.latitude, 'lon': p.at.longitude}]);
  void addPin(Pin p) => _keepPins([for (final x in pins) if (x.name != p.name || x.at != p.at) x, p]);
  void removePin(Pin p) => _keepPins([for (final x in pins) if (x.name != p.name || x.at != p.at) x]);

  // --- Lines ---

  List<DrawnLine> get lines => [
    for (final l in _all('lines'))
      if (l case {'name': final String name, 'points': final List<Object?> p}) DrawnLine(name, [for (final x in p) if (x case [final num a, final num b] when a.abs() <= 90 && b.abs() <= 180) LatLng(a.toDouble(), b.toDouble())]),
  ];
  void _keepLines(Iterable<DrawnLine> all) => _keep('lines', [for (final l in all) {'name': l.name, 'points': [for (final p in l.points) [p.latitude, p.longitude]]}]);
  void addLine(DrawnLine l) => _keepLines([...lines, l]);
  void removeLine(int n) => _keepLines([...lines]..removeAt(n));

  // --- Areas ---

  List<Area> get areas => [
    for (final a in _all('areas'))
      if (a is Map) if ((_at(a), a['metres']) case (final at?, final int metres)) Area('${a['name']}', at, metres, who: '${a['who'] ?? ''}', inside: _names(a['inside']), known: _names(a['known'])),
  ];
  // It can come from a backup file, so nothing in it is certain.
  static Set<String> _names(Object? v) => {if (v is List) ...v.whereType<String>()};
  void _keepAreas(Iterable<Area> all) => _keep('areas', [for (final a in all) {'name': a.name, 'lat': a.at.latitude, 'lon': a.at.longitude, 'metres': a.metres, 'who': a.who, 'inside': [...a.inside], 'known': [...a.known]}]);
  void addArea(Area a) {
    _keepAreas([...areas, a]);
    lookAtAreas();
  }

  void removeArea(int n) => _keepAreas([...areas]..removeAt(n));

  /// Tells when someone crosses the edge. Where they were first seen is only the start.
  void lookAtAreas() {
    if (_all('areas').isEmpty) return;
    final now = areas, near = live();
    var changed = false;
    for (final a in now) {
      for (final c in _radio.contacts) {
        if (c.kind != Kind.person || (a.who.isNotEmpty && a.who != c.id)) continue;
        final at = near.where((p) => p.name == c.name).firstOrNull?.at ?? (c.hasPlace ? LatLng(c.lat!, c.lon!) : null);
        if (at == null) continue;
        final was = a.inside.contains(c.id), d = _metres(a.at, at);
        // A little further to leave than to come in, so standing on the edge isn't ten alerts.
        final yes = was ? d <= a.metres * 1.1 + 30 : d <= a.metres;
        final first = a.known.add(c.id);
        if (first || yes != was) changed = true;
        yes ? a.inside.add(c.id) : a.inside.remove(c.id);
        if (!first && yes != was) onArea?.call(a.name, yes ? '${c.name} is here now' : '${c.name} left');
      }
    }
    if (changed) _keepAreas(now);
  }

  // --- Others who share where they are ---

  List<LivePerson> live([DateTime? at]) {
    final now = at ?? DateTime.now(), found = <String, LivePerson>{};
    for (final c in _radio.saved.conversations.values) {
      for (final m in c.messages.reversed.take(200)) {
        if (m.mine) continue;
        final l = readLive(m.text);
        if (l == null) continue;
        final until = m.at.add(l.$3);
        if (until.isBefore(now) || (found[m.who]?.seen.isAfter(m.at) ?? false)) continue;
        found[m.who] = LivePerson(m.who, l.$1, l.$2, m.at, until);
      }
    }
    return found.values.toList();
  }

  // --- What the map shows ---

  static const _offAtFirst = {'lora', 'halow', 'only mine', 'links'};
  bool shows(String layer) => _all('hidden').contains(layer) == _offAtFirst.contains(layer);
  void show(String layer, {required bool yes}) => _keep('hidden', [for (final x in _all('hidden')) if (x != layer) x, if (yes == _offAtFirst.contains(layer)) layer]);
  bool get canada => _radio.saved.app['canadaMap'] == true;
  set canada(bool yes) {
    _radio.saved.app['canadaMap'] = yes;
    _radio.saved.changed('app');
    notifyListeners();
  }
}

// --- Sharing where I am ---

class LiveShare extends ChangeNotifier {
  LiveShare._();
  static final LiveShare instance = LiveShare._();

  String? to; // the conversation
  DateTime until = DateTime(1970);
  Timer? _clock;
  DateTime _sent = DateTime(1970);
  LatLng? _said;
  bool _busy = false;

  bool get isOn => to != null;

  /// Null: started. Otherwise why not.
  Future<String?> start(String id, Duration time) async {
    if (_radio.contact(id) == null && !_radio.channels.any((c) => c.id == id)) return 'Connect the radio it belongs to first.';
    if (isOn) await stop();
    if (!await PhoneGps.instance.follow('live', 60)) return 'Android did not allow it to use your location.';
    to = id;
    until = DateTime.now().add(time);
    _sent = DateTime(1970);
    _said = null;
    _clock = Timer.periodic(const Duration(seconds: 20), (_) => unawaited(look(DateTime.now())));
    notifyListeners();
    unawaited(look(DateTime.now()));
    return null;
  }

  Future<void> stop() async {
    final id = to, said = _said != null;
    _clock?.cancel();
    to = null;
    PhoneGps.instance.leave('live');
    notifyListeners();
    if (id != null && said) await _send(id, liveEnd);
  }

  /// LoRa is shared by everyone, so there at most every 5 minutes. HaLow can take one a minute.
  Duration get _rest => _radio.channels.any((c) => c.id == to && ofHopCell(c)) ? const Duration(minutes: 1) : const Duration(minutes: 5);

  Future<void> look(DateTime now) async {
    final id = to;
    if (id == null || _busy) return;
    if (!now.isBefore(until)) return stop();
    final p = PhoneGps.instance.last, since = now.difference(_sent);
    if (p == null || !p.fresh || !_radio.isOn || since < _rest) return;
    final at = LatLng(p.lat, p.lon);
    // Standing still, it only says so every 15 minutes.
    if (_said != null && _metres(_said!, at) < max(30, p.metres) && since < const Duration(minutes: 15)) return;
    _busy = true;
    _sent = now;
    if (await _send(id, liveText(at, p.metres, until.difference(now)))) _said = at;
    _busy = false;
  }

  Future<bool> _send(String id, String text) async {
    final person = _radio.contact(id), group = _radio.channels.where((c) => c.id == id).firstOrNull;
    try {
      if (person != null) {
        await _radio.write(person, text);
      } else if (group != null) {
        await _radio.writeTo(group, text);
      } else {
        return false;
      }
      return true;
    } catch (_) {
      return false;
    }
  }
}

// --- Trails ---

class TrailPoint {
  final LatLng at;
  final DateTime time;
  const TrailPoint(this.at, this.time);
}

class Trail {
  final DateTime start;
  final List<TrailPoint> points;
  Trail(this.start, this.points);
  double get metres {
    var d = 0.0;
    for (var i = 1; i < points.length; i++) {
      d += _metres(points[i - 1].at, points[i].at);
    }
    return d;
  }

  Duration get took => points.isEmpty ? Duration.zero : points.last.time.difference(points.first.time);

  /// The file every map and sports app can open.
  String get gpx => [
    '<?xml version="1.0" encoding="UTF-8"?>',
    '<gpx version="1.1" creator="HopCell" xmlns="http://www.topografix.com/GPX/1/1">',
    '<trk><name>HopCell trail</name><trkseg>',
    for (final p in points) '<trkpt lat="${p.at.latitude}" lon="${p.at.longitude}"><time>${DateTime.fromMillisecondsSinceEpoch(p.time.millisecondsSinceEpoch, isUtc: true).toIso8601String()}</time></trkpt>',
    '</trkseg></trk>',
    '</gpx>',
    '',
  ].join('\n');

  String line(TrailPoint p) => '${p.at.latitude},${p.at.longitude},${p.time.millisecondsSinceEpoch}\n';
  static Trail read(DateTime start, String text) => Trail(start, [
    for (final l in text.split('\n'))
      if (l.split(',') case [final a, final b, final c])
        if ((double.tryParse(a), double.tryParse(b), int.tryParse(c)) case (final a?, final b?, final c?)) TrailPoint(LatLng(a, b), DateTime.fromMillisecondsSinceEpoch(c)),
  ]);
}

class Trails extends ChangeNotifier {
  Trails._();
  static final Trails instance = Trails._();

  static const _rough = 50, _step = 10.0; // metres
  Trail? now; // the one being recorded
  Trail? shown; // an old one, on the map
  StreamSubscription<Place>? _sub;
  Future<void> _writing = Future.value();

  Future<Directory> _folder() async => Directory('${(await getApplicationSupportDirectory()).path}/hopcell_trails').create(recursive: true);
  Future<File> _file(Trail t) async => File('${(await _folder()).path}/${t.start.millisecondsSinceEpoch}.csv');

  Future<bool> start() async {
    if (now != null) return true;
    if (!await PhoneGps.instance.follow('trail', 10)) return false;
    now = Trail(DateTime.now(), []);
    shown = null;
    _sub = PhoneGps.instance.places.listen((p) => add(p, DateTime.now()));
    notifyListeners();
    return true;
  }

  void add(Place p, DateTime at) {
    final t = now, here = LatLng(p.lat, p.lon);
    if (t == null || p.metres > _rough || p.minutes > 1) return;
    if (t.points.isNotEmpty && _metres(t.points.last.at, here) < max(_step, p.metres / 2)) return;
    final x = TrailPoint(here, at);
    t.points.add(x);
    // Each point at once, so a phone that dies still has the trail.
    _writing = _writing.then((_) async => (await _file(t)).writeAsString(t.line(x), mode: FileMode.append)).then((_) {}, onError: (Object _) {});
    notifyListeners();
  }

  void stop() {
    unawaited(_sub?.cancel());
    _sub = null;
    PhoneGps.instance.leave('trail');
    shown = now == null || now!.points.length < 2 ? null : now;
    now = null;
    notifyListeners();
  }

  void show(Trail? t) {
    shown = t;
    notifyListeners();
  }

  /// Newest first.
  Future<List<Trail>> all() async {
    await _writing;
    final out = <Trail>[];
    await for (final f in (await _folder()).list()) {
      final n = int.tryParse(f.uri.pathSegments.last.replaceFirst('.csv', ''));
      if (f is File && n != null) out.add(Trail.read(DateTime.fromMillisecondsSinceEpoch(n), await f.readAsString()));
    }
    return out..sort((a, b) => b.start.compareTo(a.start));
  }

  Future<void> remove(Trail t) async {
    if (shown?.start == t.start) shown = null;
    final f = await _file(t);
    if (await f.exists()) await f.delete();
    notifyListeners();
  }
}

// --- A map that works without internet ---

/// The government of Canada's own map. Its licence allows keeping it on a phone. OpenStreetMap's servers don't.
class CanadaMap extends ChangeNotifier {
  CanadaMap._();
  static final CanadaMap instance = CanadaMap._();

  static const closest = 15, farthest = 11, most = 4000; // the last zoom it has, the least detail worth saving, and squares in one download
  static const thanks = 'Contains information licensed under the Open Government Licence – Canada';
  static const _from = 'https://maps-cartes.services.geo.ca/server2_serveur2/rest/services/BaseMaps';
  http.Client client = http.Client();
  int done = 0, wanted = 0, failed = 0;
  bool _stop = false;
  bool get busy => wanted > 0;

  static Uri address(TileCoordinates c, {required bool words}) => Uri.parse('$_from/${words ? 'CBMT_TXT_3857' : 'CBMT_CBCT_GEOM_3857'}/MapServer/tile/${c.z}/${c.y}/${c.x}');
  static Future<Directory> folder() async => Directory('${(await getApplicationSupportDirectory()).path}/hopcell_map').create(recursive: true);
  static Future<File> file(TileCoordinates c, {required bool words}) async => File('${(await folder()).path}/${c.z}_${c.x}_${c.y}${words ? 'w' : ''}');

  /// Every square of an area, from far away to close by.
  static List<TileCoordinates> squares(LatLngBounds b, {int from = 5, int to = closest}) {
    int x(double lon, int z) => ((lon + 180) / 360 * (1 << z)).floor().clamp(0, (1 << z) - 1);
    int y(double lat, int z) {
      final r = lat.clamp(-85.0, 85.0) * pi / 180;
      return ((1 - log(tan(r) + 1 / cos(r)) / pi) / 2 * (1 << z)).floor().clamp(0, (1 << z) - 1);
    }

    return [
      for (var z = from; z <= to; z++)
        for (var i = x(b.west, z); i <= x(b.east, z); i++)
          for (var j = y(b.north, z); j <= y(b.south, z); j++) TileCoordinates(i, j, z),
    ];
  }

  /// How many squares, without making the list: a whole country would be millions.
  static double count(LatLngBounds b, {int to = closest}) {
    double y(double lat) {
      final r = lat.clamp(-85.0, 85.0) * pi / 180;
      return (1 - log(tan(r) + 1 / cos(r)) / pi) / 2;
    }

    return (b.east - b.west) / 360 * (1 << to) * (y(b.south) - y(b.north)) * (1 << to) * 4 / 3;
  }

  /// How close an area can be saved. One zoom closer is four times as many squares: a whole region in full detail
  /// would be a gigabyte, so a larger area gets less detail. Null: too big even for that.
  static int? detail(LatLngBounds b) => [for (var z = closest; z >= farthest; z--) z].where((z) => count(b, to: z) <= most).firstOrNull;

  /// A saved square from further away, cut out and made bigger, for a place that isn't saved as close as this.
  Future<Uint8List?> coarser(TileCoordinates c, {required bool words}) async {
    for (var up = 1; up <= closest - 5 && c.z - up >= 5; up++) {
      final n = 1 << up, f = await file(TileCoordinates(c.x ~/ n, c.y ~/ n, c.z - up), words: words);
      if (!await f.exists()) continue;
      final from = (await (await ui.instantiateImageCodec(await f.readAsBytes())).getNextFrame()).image;
      final wide = from.width / n, high = from.height / n, drawing = ui.PictureRecorder();
      ui.Canvas(drawing).drawImageRect(from, ui.Rect.fromLTWH(c.x % n * wide, c.y % n * high, wide, high), const ui.Rect.fromLTWH(0, 0, 256, 256), ui.Paint()..filterQuality = ui.FilterQuality.medium);
      final to = await drawing.endRecording().toImage(256, 256);
      final png = await to.toByteData(format: ui.ImageByteFormat.png);
      from.dispose();
      to.dispose();
      return png?.buffer.asUint8List();
    }
    return null;
  }

  Future<Uint8List> load(TileCoordinates c, {required bool words, bool keep = false}) async {
    final f = await file(c, words: words);
    if (await f.exists()) return f.readAsBytes();
    final a = await client.get(address(c, words: words), headers: const {'User-Agent': 'HopCell'}).timeout(const Duration(seconds: 20));
    if (a.statusCode != 200 || !(a.headers['content-type'] ?? '').startsWith('image/')) throw HttpException('${a.statusCode}');
    if (keep) {
      // A new file first, so half a square is never kept.
      final part = File('${f.path}.new');
      await part.writeAsBytes(a.bodyBytes);
      await part.rename(f.path);
    }
    return a.bodyBytes;
  }

  Future<void> save(LatLngBounds b) async {
    if (busy) return;
    final todo = squares(b, to: detail(b) ?? farthest);
    done = failed = 0;
    wanted = todo.length;
    _stop = false;
    notifyListeners();
    Future<void> work() async {
      while (todo.isNotEmpty && !_stop) {
        final c = todo.removeAt(0);
        try {
          await load(c, words: false, keep: true);
          await load(c, words: true, keep: true);
        } catch (_) {
          failed++;
          if (failed > 20 && failed > done ~/ 2) _stop = true; // no internet
        }
        done++;
        notifyListeners();
      }
    }

    await Future.wait([for (var i = 0; i < 4; i++) work()]);
    wanted = 0;
    notifyListeners();
  }

  void stop() => _stop = true;

  Future<int> size() async {
    var n = 0;
    await for (final f in (await folder()).list()) {
      if (f is File) n += await f.length();
    }
    return n;
  }

  Future<void> remove() async {
    await (await folder()).delete(recursive: true);
    notifyListeners();
  }
}

class CanadaTiles extends TileProvider {
  final bool words;
  CanadaTiles({required this.words});
  @override
  ImageProvider getImage(TileCoordinates coordinates, TileLayer options) => _Square(coordinates, words);
}

class _Square extends ImageProvider<_Square> {
  final TileCoordinates c;
  final bool words;
  const _Square(this.c, this.words);
  @override
  Future<_Square> obtainKey(ImageConfiguration configuration) => SynchronousFuture(this);
  @override
  ImageStreamCompleter loadImage(_Square key, ImageDecoderCallback decode) => MultiFrameImageStreamCompleter(codec: _load(decode), scale: 1);
  Future<ui.Codec> _load(ImageDecoderCallback decode) async {
    try {
      return await decode(await ui.ImmutableBuffer.fromUint8List(await CanadaMap.instance.load(c, words: words)));
    } catch (_) {
      scheduleMicrotask(() => PaintingBinding.instance.imageCache.evict(this)); // tried again later
      if (await CanadaMap.instance.coarser(c, words: words) case final png?) return decode(await ui.ImmutableBuffer.fromUint8List(png));
      rethrow;
    }
  }

  @override
  bool operator ==(Object other) => other is _Square && other.c == c && other.words == words;
  @override
  int get hashCode => Object.hash(c, words);
}

/// Bytes, in words.
String inMegabytes(int n) => n < 1000000 ? '${(n / 1000).ceil()} KB' : '${(n / 1000000).toStringAsFixed(n < 10000000 ? 1 : 0)} MB';

/// Kept here so the tests can read what a shared file holds.
Uint8List gpxFile(Trail t) => utf8.encode(t.gpx);
