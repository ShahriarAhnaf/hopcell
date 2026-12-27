// The map: towers and repeaters as hexagons, people as circles, you in orange.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';

import 'cards.dart';
import 'contacts.dart';
import 'home.dart';
import 'link.dart';
import 'look.dart';
import 'radio/frames.dart';
import 'radio/radio.dart';
import 'screens.dart';
import 'settings.dart';

final _wanted = ValueNotifier<String?>(null);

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

  final MeshRadio _radio = HopCellLink.instance.radio;

  LatLng? get _me => _radio.hasPlace ? LatLng(_radio.self!.lat, _radio.self!.lon) : null;

  List<Contact> get _known => _radio.contacts.where((c) => c.hasPlace).toList();
  LatLng _at(Contact c) => LatLng(c.lat!, c.lon!);

  LatLng? get _middle {
    final me = _me;
    if (me != null) return me;
    final k = _known;
    if (k.isEmpty) return null;
    final lats = k.map((c) => c.lat!).toList()..sort(), lons = k.map((c) => c.lon!).toList()..sort();
    return LatLng(lats[lats.length ~/ 2], lons[lons.length ~/ 2]);
  }

  @override
  void initState() {
    super.initState();
    _wanted.addListener(_go);
    _go();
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

  @override
  void dispose() {
    _wanted.removeListener(_go);
    _find.dispose();
    _map.dispose();
    super.dispose();
  }

  void _show(Contact c) {
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      _picked = c.id;
      _find.clear();
    });
    if (c.hasPlace) _map.move(_at(c), 14);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: everything(),
    builder: (context, _) {
      final l = Look.of(context);
      final me = _me, middle = _middle, known = _known;
      final want = _find.text.trim().toLowerCase();
      final matches = want.isEmpty ? <Contact>[] : _radio.contacts.where((c) => c.name.toLowerCase().contains(want)).take(6).toList();
      final picked = _picked == null ? null : _radio.contact(_picked!);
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
              onTap: (_, _) {
                FocusManager.instance.primaryFocus?.unfocus();
                setState(() => _picked = null);
              },
              onLongPress: (_, p) => unawaited(_putMe(p)),
            ),
            children: [
              widget.ground ?? TileLayer(urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png', userAgentPackageName: 'io.github.bclml.hopcell', maxNativeZoom: 19, tileBuilder: l == Look.night ? darkModeTileBuilder : null),
              MarkerLayer(
                markers: [
                  for (final c in known)
                    Marker(
                      point: _at(c),
                      width: 120,
                      height: 74,
                      alignment: Alignment.center,
                      child: GestureDetector(
                        onTap: () => _show(c),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (c.kind == Kind.person) PersonIcon(c.name, size: 40, color: l.card, ring: l.pine) else HexIcon(kindIcon(c.kind), size: 44),
                            const SizedBox(height: 2),
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                              decoration: BoxDecoration(color: l.card, borderRadius: BorderRadius.circular(7)),
                              child: Text(c.name, maxLines: 1, overflow: TextOverflow.ellipsis, textScaler: TextScaler.noScaling, style: TextStyle(fontSize: 13, height: 1.2, fontWeight: FontWeight.w600, color: l.ink)),
                            ),
                          ],
                        ),
                      ),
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
                child: SimpleAttributionWidget(source: const Text('OpenStreetMap contributors'), backgroundColor: l.card.withValues(alpha: .8)),
              ),
            ],
          ),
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
                        if (matches.isEmpty) const PanelRow(title: 'Nobody with that name'),
                        for (final c in matches) PanelRow(leading: contactIcon(c, size: 40), title: c.name, about: c.hasPlace ? 'On the map' : 'Has not shared a place', onTap: () => _show(c)),
                      ]),
                    )
                  else ...[
                    const SizedBox(height: 10),
                    if (middle != null) _tool(l, Icons.my_location, me != null ? 'Go to me' : 'Go to the middle', () => _map.move(middle, 13)),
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
              child: picked != null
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
                            if (picked.kind == Kind.person) TextButton.icon(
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
                  : known.isEmpty
                  ? const Panel(children: [PanelRow(leading: Icon(Icons.place_outlined), title: 'No places yet', about: 'People and towers appear when they share where they are.')])
                  : const SizedBox.shrink(),
            ),
        ],
      );
    },
  );

  Future<void> _putMe(LatLng p) async {
    final me = _radio.self;
    if (!_radio.isOn || me == null || HopCellLink.instance.status?.isTower == true) return;
    if (await sure(context, 'Put your radio here?', '${p.latitude.toStringAsFixed(5)}, ${p.longitude.toStringAsFixed(5)}', 'Put it here') && mounted) {
      await attempt(context, () => _radio.setPlace(p.latitude, p.longitude, share: me.sharePlace != 0), done: 'Saved in the radio.');
    }
  }

  Widget _tool(Look l, IconData i, String tip, VoidCallback f) => Padding(
    padding: const EdgeInsets.only(bottom: 8),
    child: Material(color: l.card, borderRadius: BorderRadius.circular(12), clipBehavior: Clip.antiAlias, child: IconButton(icon: Icon(i, color: l.ink), tooltip: tip, onPressed: f)),
  );
}
