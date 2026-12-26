// The map: towers and repeaters as hexagons, people as circles, you in orange.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import 'package:provider/provider.dart';

import '../connector/meshcore_connector.dart';
import '../connector/meshcore_protocol.dart';
import '../models/contact.dart';
import '../screens/map_screen.dart';
import '../services/map_tile_cache_service.dart';
import '../widgets/node_info_sheet.dart';
import 'chat.dart';
import 'link.dart';
import 'look.dart';
import 'screens.dart';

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

  MeshCoreConnector get _radio => HopCellLink.instance.connector;

  LatLng? get _me {
    final a = _radio.selfLatitude, b = _radio.selfLongitude;
    return a == null || b == null || (a == 0 && b == 0) ? null : LatLng(a, b);
  }

  List<Contact> get _known => _radio.contacts.where((c) => c.hasLocation).toList();
  LatLng _at(Contact c) => LatLng(c.latitude!, c.longitude!);

  LatLng? get _middle {
    final me = _me;
    if (me != null) return me;
    final k = _known;
    if (k.isEmpty) return null;
    final lats = k.map((c) => c.latitude!).toList()..sort(), lons = k.map((c) => c.longitude!).toList()..sort();
    return LatLng(lats[lats.length ~/ 2], lons[lons.length ~/ 2]);
  }

  @override
  void dispose() {
    _find.dispose();
    _map.dispose();
    super.dispose();
  }

  void _show(Contact c) {
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      _picked = c.publicKeyHex;
      _find.clear();
    });
    if (c.hasLocation) _map.move(_at(c), 14);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([HopCellLink.instance, _radio]),
    builder: (context, _) {
      final l = Look.of(context);
      final me = _me, middle = _middle, known = _known;
      final want = _find.text.trim().toLowerCase();
      final matches = want.isEmpty ? <Contact>[] : _radio.contacts.where((c) => c.name.toLowerCase().contains(want)).take(6).toList();
      final picked = _picked == null ? null : _radio.getContactByPubKeyHex(_picked!);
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
              backgroundColor: l.mist,
              interactionOptions: const InteractionOptions(flags: InteractiveFlag.all & ~InteractiveFlag.rotate),
              onTap: (_, _) {
                FocusManager.instance.primaryFocus?.unfocus();
                setState(() => _picked = null);
              },
            ),
            children: [
              widget.ground ?? context.read<MapTileCacheService>().buildTileLayer(context),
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
                            if (c.type == advTypeChat) PersonIcon(c.name, size: 40, color: l.card, ring: l.pine) else HexIcon(c.type == advTypeSensor ? Icons.sensors : c.type == advTypeRoom ? Icons.meeting_room_outlined : Icons.cell_tower, size: 44),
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
                        for (final c in matches) PanelRow(leading: c.type == advTypeChat ? PersonIcon(c.name, size: 38) : const HexIcon(Icons.cell_tower, size: 40), title: c.name, about: c.hasLocation ? 'On the map' : 'Has not shared a place', onTap: () => _show(c)),
                      ]),
                    )
                  else ...[
                    const SizedBox(height: 10),
                    if (middle != null) _tool(l, Icons.my_location, me != null ? 'Go to me' : 'Go to the middle', () => _map.move(middle, 13)),
                    _tool(l, Icons.layers_outlined, 'Filters, line of sight and more', () => unawaited(Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const MapScreen())))),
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
                        leading: picked.type == advTypeChat ? PersonIcon(picked.name) : const HexIcon(Icons.cell_tower),
                        title: picked.name,
                        about: '${picked.hasLocation ? 'Last heard' : 'No place shared. Last heard'} ${shortTime(context, picked.lastHeard)}',
                        trailing: FilledButton(
                          onPressed: () => picked.type == advTypeChat ? unawaited(Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => ConversationScreen(person: picked)))) : showNodeInfoSheet(context, picked),
                          child: Text(picked.type == advTypeChat ? 'Chat' : 'Details'),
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

  Widget _tool(Look l, IconData i, String tip, VoidCallback f) => Padding(
    padding: const EdgeInsets.only(bottom: 8),
    child: Material(color: l.card, borderRadius: BorderRadius.circular(12), clipBehavior: Clip.antiAlias, child: IconButton(icon: Icon(i, color: l.ink), tooltip: tip, onPressed: f)),
  );
}
