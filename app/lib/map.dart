// The map: towers and repeaters as hexagons, people as circles, you in orange.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';

import 'air.dart';
import 'cards.dart';
import 'contacts.dart';
import 'home.dart';
import 'link.dart';
import 'look.dart';
import 'map_things.dart';
import 'map_tools.dart';
import 'networks.dart';
import 'person_tools.dart' show howFar;
import 'places.dart';
import 'radio/frames.dart';
import 'radio/radio.dart';
import 'range.dart';
import 'screens.dart';
import 'settings.dart';
import 'signal_map.dart';
import 'terrain.dart';

final _wanted = ValueNotifier<String?>(null);
final _things = MapThings.instance;
final _trails = Trails.instance;

/// Goes to the map, with this contact picked.
void showOnMap(Contact c) {
  _wanted.value = c.id;
  showTab(2);
}

class MapTab extends StatefulWidget {
  /// The picture under the markers. Tests give an empty one.
  final Widget? ground;
  const MapTab({super.key, this.ground});
  @override
  State<MapTab> createState() => _MapTabState();
}

class _MapTabState extends State<MapTab> {
  final _map = MapController();
  final _find = TextEditingController();
  String? _picked;
  bool _placed = false;

  // Tracing a path: the repeaters picked so far, and how well each was heard.
  List<Contact>? _way;
  List<TraceStep>? _steps;
  bool _tracing = false;
  List<LatLng>? _drawing; // drawing a line
  Reach? _reach; // what an antenna could see
  String _reachWords = '';

  final MeshRadio _radio = HopCellLink.instance.radio;

  LatLng? get _me => _radio.hasPlace ? LatLng(_radio.self!.lat, _radio.self!.lon) : null;

  // Towers of other networks in HaLow reach. Nobody has to connect to them.
  List<NetSpot> get _spots => (Networks.instance.now?.spots ?? const []).where((s) => s.at != null).toList();
  List<Contact> get _known {
    final near = {for (final s in _spots) s.key};
    return _radio.contacts.where((c) => c.hasPlace && !near.contains(c.id)).toList();
  }
  LatLng _at(Contact c) => LatLng(c.lat!, c.lon!);

  LatLng? get _middle {
    final me = _me;
    if (me != null) return me;
    final k = _known;
    if (k.isEmpty) return _spots.firstOrNull?.at;
    final lats = k.map((c) => c.lat!).toList()..sort(), lons = k.map((c) => c.lon!).toList()..sort();
    return LatLng(lats[lats.length ~/ 2], lons[lons.length ~/ 2]);
  }

  @override
  void initState() {
    super.initState();
    _wanted.addListener(_go);
    wantedPlace.addListener(_goThere);
    _go();
    _goThere();
    unawaited(Networks.instance.read().then((_) {}, onError: (Object _) {})); // it may have disconnected
  }

  void _go() {
    if (_wanted.value == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final c = _wanted.value == null || !mounted ? null : _radio.contact(_wanted.value!) ?? _radio.heard[_wanted.value!];
      _wanted.value = null;
      if (c == null) return;
      _placed = true;
      _show(c);
    });
  }

  void _pick(List<Contact> way) => setState(() {
    _way = way;
    _steps = null;
  });

  void _begin({List<Contact>? way, List<LatLng>? drawing}) => setState(() {
    _way = way;
    _drawing = drawing;
    _steps = null;
    _picked = null;
  });

  void _goThere() {
    if (wantedPlace.value == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final p = wantedPlace.value;
      if (p == null || !mounted) return;
      wantedPlace.value = null;
      _placed = true;
      setState(() => _picked = null);
      _map.move(p, 14);
    });
  }

  @override
  void dispose() {
    _wanted.removeListener(_go);
    wantedPlace.removeListener(_goThere);
    _find.dispose();
    _map.dispose();
    super.dispose();
  }

  void _show(Contact c) {
    if (_way != null) {
      if (c.repeats && _way!.length < 20 && !_tracing) _pick([..._way!, c]);
      return;
    }
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      _picked = c.id;
      _find.clear();
    });
    if (c.hasPlace) _map.move(_at(c), 14);
  }

  void _showSpot(NetSpot s) {
    if (_way != null) return;
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      _picked = s.key;
      _find.clear();
    });
    _map.move(s.at!, 14);
  }

  bool get _squares => _things.shows('signal') || _things.shows('coverage');

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([everything(), Networks.instance, _things, _trails, CanadaMap.instance, LiveShare.instance, SignalMap.instance, Links.instance]),
    builder: (context, _) {
      final l = Look.of(context);
      final me = _me, middle = _middle, known = _known, spots = _spots;
      final want = _find.text.trim().toLowerCase();
      final matches = want.isEmpty ? <Contact>[] : _radio.contacts.where((c) => c.name.toLowerCase().contains(want)).take(6).toList();
      final towers = want.isEmpty ? <NetSpot>[] : spots.where((s) => s.name.toLowerCase().contains(want) && _radio.contact(s.key) == null).take(6).toList();
      final picked = _picked == null ? null : _radio.contact(_picked!);
      final spot = spots.where((s) => s.key == _picked).firstOrNull;
      final live = _things.live(), liveNames = {for (final p in live) p.name}; // looks through many messages: once is enough
      final trail = _trails.now ?? _trails.shown, way = _way;
      final start = middle ?? const LatLng(56, -96);
      if (middle != null && !_placed) {
        _placed = true;
        // The places can arrive after the map is drawn.
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _map.move(middle, 11);
        });
      }
      return Stack(
        children: [
          FlutterMap(
            mapController: _map,
            options: MapOptions(
              initialCenter: start,
              initialZoom: middle == null ? 3 : 11,
              minZoom: 2,
              maxZoom: 18,
              backgroundColor: l.bg,
              interactionOptions: const InteractionOptions(flags: InteractiveFlag.all & ~InteractiveFlag.rotate),
              onTap: (_, p) {
                FocusManager.instance.primaryFocus?.unfocus();
                final all = [if (_picked == null && _squares) for (final halow in [false, true]) ?SignalMap.instance.at(p, halow: halow, onlyMine: !_things.shows('signal'))];
                setState(() => _picked = null);
                // The other one is told as well, but only a square that can be seen is pressed.
                if (all.any((s) => s.halow == SignalMap.instance.showsHalow)) squareSheet(context, all);
              },
              onLongPress: (_, p) => holdSheet(context, p, onReach: () => unawaited(_look(p)), putRadio: _canPutMe ? () => unawaited(_putMe(p)) : null),
            ),
            children: [
              if (widget.ground != null)
                widget.ground!
              else if (_things.canada) ...[
                for (final words in [false, true]) TileLayer(key: ValueKey('canada $words'), tileProvider: CanadaTiles(words: words), maxNativeZoom: CanadaMap.closest, tileBuilder: l == Look.night ? darkModeTileBuilder : null),
              ] else
                TileLayer(key: const ValueKey('world'), urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png', userAgentPackageName: 'io.github.bclml.hopcell', maxNativeZoom: 19, tileBuilder: l == Look.night ? darkModeTileBuilder : null),
              if (_things.shows('areas'))
                CircleLayer(circles: [for (final a in _things.areas) CircleMarker(point: a.at, radius: a.metres.toDouble(), useRadiusInMeter: true, color: l.pine.withValues(alpha: .12), borderColor: l.pine, borderStrokeWidth: 1.5)]),
              if (_reach case final r?) OverlayImageLayer(overlayImages: [OverlayImage(bounds: r.bounds, imageProvider: MemoryImage(r.png))]),
              if (_squares) SignalLayer(halow: SignalMap.instance.showsHalow, onlyMine: !_things.shows('signal')),
              PolylineLayer(polylines: [
                if (_things.shows('links')) for (final (a, b) in Links.instance.known) if (a.hasPlace && b.hasPlace) Polyline(points: [_at(a), _at(b)], strokeWidth: 2, color: l.pine),
                if (_things.shows('lines')) for (final x in _things.lines) if (x.points.length > 1) Polyline(points: x.points, strokeWidth: 4, color: l.pine),
                if (trail != null && trail.points.length > 1) Polyline(points: [for (final p in trail.points) p.at], strokeWidth: 4, color: l.blaze),
                if (_drawing != null && _drawing!.length > 1) Polyline(points: [..._drawing!], strokeWidth: 4, color: l.blaze),
                if (way != null) if ([?me, for (final c in way) if (c.hasPlace) _at(c)] case final p when p.length > 1) Polyline(points: p, strokeWidth: 4, color: l.blaze),
              ]),
              MarkerLayer(
                markers: [
                  if (_things.shows('pins'))
                    for (final p in _things.pins)
                      Marker(point: p.at, width: 120, height: 74, child: GestureDetector(onTap: () => pinSheet(context, p), child: _named(l, Icon(Icons.push_pin, size: 36, color: l.blaze), p.name))),
                  for (final p in live)
                    Marker(point: p.at, width: 120, height: 74, child: GestureDetector(onTap: () => _live(p), child: _named(l, PersonIcon(p.name, size: 40, color: l.card, ring: l.blaze), '${p.name}, now'))),
                  for (final c in known.where((c) => !liveNames.contains(c.name)))
                    Marker(
                      point: _at(c),
                      width: 120,
                      height: 74,
                      alignment: Alignment.center,
                      child: GestureDetector(
                        onTap: () => _show(c),
                        child: _named(l, c.kind == Kind.person ? PersonIcon(c.name, size: 40, color: l.card, ring: l.pine) : HexIcon(kindIcon(c.kind), size: 44), c.name),
                      ),
                    ),
                  for (final s in spots)
                    Marker(
                      point: s.at!,
                      width: 120,
                      height: 74,
                      alignment: Alignment.center,
                      child: GestureDetector(onTap: () => _showSpot(s), child: _named(l, HexIcon(Icons.cell_tower, size: 44, color: Networks.instance.now!.joined.any((n) => n.$1 == s.network) ? null : l.soft), s.name)),
                    ),
                  if (me != null)
                    Marker(
                      point: me,
                      width: 26,
                      height: 26,
                      child: Semantics(label: 'You', child: DecoratedBox(decoration: BoxDecoration(shape: BoxShape.circle, color: l.blaze, border: Border.all(color: l.card, width: 4)))),
                    ),
                ],
              ),
              // The map's makers ask for this line.
              MediaQuery.withNoTextScaling(
                // ignore: deprecated_member_use
                child: SimpleAttributionWidget(source: Text(_things.canada ? CanadaMap.thanks : 'OpenStreetMap contributors', style: _things.canada ? const TextStyle(fontSize: 11) : null), backgroundColor: l.card.withValues(alpha: .8)),
              ),
            ],
          ),
          if (_drawing != null) Positioned.fill(child: DrawingPad(_map, _drawing!, () => setState(() {}))),
          SafeArea(
            bottom: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Row(
                    children: [
                      Expanded(child: TextField(controller: _find, onChanged: (_) => setState(() {}), decoration: const InputDecoration(hintText: 'Find a person or tower', prefixIcon: Icon(Icons.search)))),
                      const SizedBox(width: 10),
                      const SignalPill(),
                    ],
                  ),
                  if (want.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Panel(margin: EdgeInsets.zero, children: [
                        if (matches.isEmpty && towers.isEmpty) const PanelRow(title: 'Nobody with that name'),
                        for (final c in matches) PanelRow(leading: contactIcon(c, size: 40), title: c.name, about: c.hasPlace ? 'On the map' : 'Has not shared a place', onTap: () => _show(c)),
                        for (final s in towers) PanelRow(leading: HexIcon(Icons.cell_tower, size: 40, color: l.soft), title: s.name, about: 'Tower of another network', onTap: () => _showSpot(s)),
                      ]),
                    )
                  else ...[
                    const SizedBox(height: 10),
                    Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Expanded(child: _signalLayers(l)),
                      Column(children: [
                        if (middle != null) _tool(l, Icons.my_location, me != null ? 'Go to me' : 'Go to the middle', () => _map.move(middle, 13)),
                        _tool(l, Icons.layers_outlined, 'Layers', () => layersSheet(
                          context,
                          onTrace: () => _begin(way: []),
                          onDraw: () => _begin(drawing: []),
                          onSave: () => unawaited(saveArea(context, _map.camera.visibleBounds)),
                        )),
                        if (LiveShare.instance.isOn) _tool(l, Icons.location_off_outlined, 'Stop sharing where I am', () => unawaited(LiveShare.instance.stop())),
                      ]),
                    ]),
                  ],
                ],
              ),
            ),
          ),
          if (want.isEmpty)
            Positioned(
              left: 0,
              right: 0,
              bottom: 28,
              child: _doing(l) ?? (spot != null || picked?.tower == true
                  ? TowerPanel(_picked!, spot?.name ?? picked!.name, seen: picked?.lastHeard)
                  : picked != null
                  ? Panel(children: [
                      PanelRow(
                        leading: contactIcon(picked),
                        title: picked.name,
                        about: [if (!picked.hasPlace) 'No place shared', if (picked.lastHeard != null) 'Last heard ${shortTime(context, picked.lastHeard!)}'].join('. '),
                        trailing: FilledButton(
                          onPressed: () => openContact(context, picked),
                          child: Text(switch (picked.kind) { Kind.person => 'Chat', Kind.room => 'Open', _ => 'Settings' }),
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(8, 0, 8, 6),
                        child: Wrap(
                          alignment: WrapAlignment.spaceEvenly,
                          children: [
                            TextButton.icon(
                              onPressed: _radio.isOn ? () => unawaited(attempt(context, () => _radio.favourite(picked, !picked.favourite))) : null,
                              icon: Icon(picked.favourite ? Icons.star : Icons.star_outline),
                              label: const Text('Favourite'),
                            ),
                            TextButton.icon(
                              onPressed: () => goTo(context, CardScreen(title: picked.name, link: picked.link, about: 'Scan it with HopCell or another MeshCore app.')),
                              icon: const Icon(Icons.qr_code_2),
                              label: const Text('Share'),
                            ),
                            TextButton.icon(onPressed: () => contactSheet(context, picked), icon: const Icon(Icons.more_horiz), label: const Text('More')),
                          ],
                        ),
                      ),
                    ])
                  : known.isEmpty && spots.isEmpty
                  ? const Panel(children: [PanelRow(leading: Icon(Icons.place_outlined), title: 'No places yet', about: 'People and towers appear when they share where they are.')])
                  : const SizedBox.shrink()),
            ),
        ],
      );
    },
  );

  Widget _named(Look l, Widget icon, String name) => Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      icon,
      const SizedBox(height: 2),
      Container(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
        decoration: BoxDecoration(color: l.card, borderRadius: BorderRadius.circular(7)),
        child: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis, textScaler: TextScaler.noScaling, style: TextStyle(fontSize: 13, height: 1.2, fontWeight: FontWeight.w600, color: l.ink)),
      ),
    ],
  );

  void _live(LivePerson p) => say(context, '${p.name} shared this ${shortTime(context, p.seen)}, within ${p.metres} m.');

  /// What is going on: a path, a line, a trail, or a map being saved.
  Widget? _doing(Look l) {
    final way = _way, line = _drawing, map = CanadaMap.instance;
    Widget bar(String title, String about, List<Widget> buttons) => Panel(children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title, style: smallTitle(context)),
            if (about.isNotEmpty) Text(about, style: softText(context)),
            const SizedBox(height: 8),
            Wrap(spacing: 10, runSpacing: 8, children: buttons),
          ],
        ),
      ),
    ]);
    if (way != null) {
      final steps = _steps;
      return bar(
        'Trace a path',
        way.isEmpty
            ? 'Tap the repeaters in order, starting with the nearest.'
            : steps != null
            ? [for (var i = 0; i < way.length; i++) '${way[i].name} ${steps[i].snr} dB', 'back at you ${steps.last.snr} dB'].join(', ')
            : way.map((c) => c.name).join(', '),
        [
          FilledButton(onPressed: way.isEmpty || _tracing || !_radio.isOn ? null : () => unawaited(_trace()), child: Text(_tracing ? 'Waiting...' : 'Trace')),
          OutlinedButton(onPressed: way.isEmpty || _tracing ? null : () => _pick(way.sublist(0, way.length - 1)), child: const Text('Undo')),
          TextButton(onPressed: () => setState(() => _way = null), child: const Text('Done')),
        ],
      );
    }
    if (line != null) {
      final enough = line.length > 1;
      return bar('Draw a line', enough ? howFar(lengthOf(line)) : 'Move your finger over the map.', [
        FilledButton(onPressed: !enough ? null : () => unawaited(sendFromMap(context, (most) => lineText(line, most))), child: const Text('Send')),
        OutlinedButton(
          onPressed: !enough
              ? null
              : () {
                  _things
                    ..addLine(DrawnLine('Line', simpler(line, 2)))
                    ..show('lines', yes: true);
                  setState(() => _drawing = null);
                },
          child: const Text('Keep'),
        ),
        TextButton(onPressed: () => setState(() => _drawing = null), child: const Text('Done')),
      ]);
    }
    if (_reachWords.isNotEmpty) return bar('What an antenna could reach', _reachWords, [if (_reach != null) OutlinedButton(onPressed: () => setState(() {
      _reach = null;
      _reachWords = '';
    }), child: const Text('Hide'))]);
    if (_trails.now case final t?) return bar('Recording your trail', howFar(t.metres), [FilledButton(onPressed: _trails.stop, child: const Text('Stop'))]);
    if (map.busy) return bar('Saving the map', '${map.done} of ${map.wanted} squares', [OutlinedButton(onPressed: map.stop, child: const Text('Stop'))]);
    if (_trails.shown case final t?) return bar('Your trail', '${howFar(t.metres)}, ${t.took.inMinutes} min', [OutlinedButton(onPressed: () => _trails.show(null), child: const Text('Hide'))]);
    return null;
  }

  Future<void> _trace() async {
    final way = _way!;
    setState(() {
      _tracing = true;
      _steps = null;
    });
    List<TraceStep>? s;
    final ok = await attempt(context, () async => s = await Air.instance.trace([for (final c in way) c.id.substring(0, 2)]));
    if (!mounted) return;
    setState(() {
      _tracing = false;
      _steps = s;
    });
    if (ok && s == null) say(context, 'It did not come back. One of them may be out of range.');
  }

  Future<void> _look(LatLng p) async {
    final want = await askReach(context);
    if (want == null || !mounted) return;
    final (high, metres) = want;
    final colour = Look.of(context).ok;
    setState(() {
      _reach = null;
      _reachWords = 'Reading the land...';
    });
    final (r, wrong) = await workOutReach(p, high, metres, colour);
    if (!mounted) return;
    setState(() {
      _reach = r;
      _reachWords = r == null ? '' : 'Green is in sight of an antenna ${high.round()} m high, up to ${howFar(metres)} away. An estimate: trees and buildings are not in it. ${Terrain.thanks}';
    });
    if (r == null) return say(context, wrong!);
    _map.fitCamera(CameraFit.bounds(bounds: r.bounds, padding: const EdgeInsets.all(8)));
  }

  bool get _canPutMe => _radio.isOn && _radio.self != null && HopCellLink.instance.status?.isTower != true;

  Future<void> _putMe(LatLng p) async {
    final me = _radio.self;
    if (!_canPutMe || me == null) return;
    if (await sure(context, 'Put your radio here?', '${p.latitude.toStringAsFixed(5)}, ${p.longitude.toStringAsFixed(5)}', 'Put it here') && mounted) {
      await attempt(context, () => _radio.setPlace(p.latitude, p.longitude, share: me.sharePlace != 0), done: 'Saved in the radio.');
    }
  }

  /// The signal map's layers, right on the map. LoRa or HaLow, not both: on top of each other, nobody could tell the
  /// colours apart. Pressing the one that is on turns it off. 'signal' is everyone's squares, 'coverage' only yours.
  Widget _signalLayers(Look l) {
    final map = SignalMap.instance, mine = !_things.shows('signal');
    void show({required bool everyone, required bool own}) => _things
      ..show('signal', yes: everyone)
      ..show('coverage', yes: own);
    Widget chip(String words, bool on, VoidCallback f) => FilterChip(label: Text(words), selected: on, showCheckmark: false, backgroundColor: l.card, selectedColor: l.pine, labelStyle: TextStyle(color: on ? l.onPine : l.ink, fontWeight: FontWeight.w600), onSelected: (_) => f());
    return Wrap(spacing: 8, children: [
      for (final (words, halow) in const [('LoRa', false), ('HaLow', true)])
        chip(words, _squares && map.showsHalow == halow, () {
          if (_squares && map.showsHalow == halow) return show(everyone: false, own: false);
          if (!_squares) show(everyone: true, own: false);
          map.showsHalow = halow;
          unawaited(map.sync().catchError((Object _) {}));
        }),
      if (_squares) chip('Only mine', mine, () => show(everyone: mine, own: !mine)),
    ]);
  }

  Widget _tool(Look l, IconData i, String tip, VoidCallback f) => Padding(
    padding: const EdgeInsets.only(bottom: 8),
    child: Material(color: l.card, borderRadius: BorderRadius.circular(12), clipBehavior: Clip.antiAlias, child: IconButton(icon: Icon(i, color: l.ink), tooltip: tip, onPressed: f)),
  );
}
