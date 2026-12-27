// The Contacts tab: people, and the repeaters, rooms and sensors your radio knows.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:latlong2/latlong.dart';

import 'cards.dart';
import 'chat.dart';
import 'home.dart';
import 'link.dart';
import 'look.dart';
import 'map_tools.dart';
import 'message_tools.dart';
import 'networks.dart';
import 'person_tools.dart';
import 'radio/frames.dart';
import 'remote.dart';
import 'safety.dart';
import 'settings.dart';

final _link = HopCellLink.instance;
final _radio = _link.radio;

IconData kindIcon(Kind k) => switch (k) { Kind.person => Icons.person_outline, Kind.repeater => Icons.cell_tower, Kind.room => Icons.meeting_room_outlined, Kind.sensor => Icons.sensors };
Widget contactIcon(Contact c, {double size = 48}) => c.kind == Kind.person ? PersonIcon(c.name, size: size) : HexIcon(kindIcon(c.kind), size: size);

/// People and rooms open as a conversation. Repeaters and sensors have a page of their own.
void openContact(BuildContext context, Contact c) => c.tower ? towerSheet(context, c.id, c.name) : goTo(context, c.kind == Kind.person || c.kind == Kind.room ? ConversationScreen(person: c) : RemoteScreen(c));

class ContactsTab extends StatefulWidget {
  const ContactsTab({super.key});
  @override
  State<ContactsTab> createState() => _ContactsTabState();
}

class _ContactsTabState extends State<ContactsTab> {
  final _find = TextEditingController();
  Kind? _only;

  @override
  void dispose() {
    _find.dispose();
    super.dispose();
  }

  Widget _row(Contact c) {
    final last = lastIn(person: c), new_ = unreadIn(person: c), at = last?.$2 ?? c.lastHeard;
    return PanelRow(
      leading: contactIcon(c),
      title: c.name.isEmpty ? 'No name' : c.name,
      about: last?.$1 ?? (c.kind != Kind.person ? c.kind.words : 'No messages yet'),
      strong: new_ > 0,
      trailing: Column(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Row(mainAxisSize: MainAxisSize.min, children: [if (c.favourite) Icon(Icons.star, size: 16, color: Look.of(context).blaze, semanticLabel: 'Favourite'), if (at != null) Text(' ${shortTime(context, at)}', style: softText(context, 13.5))]),
          const SizedBox(height: 3),
          new_ > 0 ? CountBadge(new_) : const SizedBox(height: 22),
        ],
      ),
      onTap: () => openContact(context, c),
      onLongPress: () => contactSheet(context, c),
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: everything(),
    builder: (context, _) {
      final l = Look.of(context);
      final want = _find.text.trim().toLowerCase();
      final all = _radio.contacts;
      DateTime when(Contact c) => lastIn(person: c)?.$2 ?? DateTime(1970);
      final shown = all.where((c) => (_only == null || c.kind == _only) && c.name.toLowerCase().contains(want)).toList()
        ..sort((a, b) {
          if (a.favourite != b.favourite) return a.favourite ? -1 : 1;
          final t = when(b).compareTo(when(a));
          return t != 0 ? t : b.heard - a.heard;
        });
      return Scaffold(
        body: SafeArea(
          bottom: false,
          child: CustomScrollView(
            slivers: [
              const SliverToBoxAdapter(child: TabTop('Contacts')),
              if (all.length > 6)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
                    child: TextField(controller: _find, onChanged: (_) => setState(() {}), decoration: const InputDecoration(prefixIcon: Icon(Icons.search), hintText: 'Find a contact')),
                  ),
                ),
              if (all.any((c) => c.kind != Kind.person))
                SliverToBoxAdapter(
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
                    child: Row(
                      children: [
                        for (final k in [null, ...Kind.values])
                          if (k == null || all.any((c) => c.kind == k))
                            Padding(
                              padding: const EdgeInsets.only(right: 8),
                              child: ChoiceChip(
                                label: Text(switch (k) { null => 'All', Kind.person => 'People', Kind.repeater => 'Repeaters', Kind.room => 'Rooms', Kind.sensor => 'Sensors' }),
                                selected: _only == k,
                                showCheckmark: false,
                                selectedColor: l.pine,
                                labelStyle: TextStyle(fontFamily: 'Barlow', fontSize: 15.5, fontWeight: FontWeight.w600, color: _only == k ? l.onPine : l.ink),
                                onSelected: (_) => setState(() => _only = k),
                              ),
                            ),
                      ],
                    ),
                  ),
                ),
              if (shown.isEmpty)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 20),
                    child: Text(
                      all.isNotEmpty
                          ? 'Nobody with that name.'
                          : _radio.loading
                          ? 'Reading your radio...'
                          : 'People appear here when your radio hears them. You can also press "Add".',
                      style: softText(context, 16),
                    ),
                  ),
                )
              else
                SliverList.builder(
                  itemCount: shown.length,
                  itemBuilder: (context, i) => Column(children: [if (i > 0) Divider(height: 1, thickness: 1, color: l.line), _row(shown[i])]),
                ),
              const SliverToBoxAdapter(child: SizedBox(height: 96)),
            ],
          ),
        ),
        floatingActionButton: FloatingActionButton.extended(heroTag: 'add-contact', onPressed: () => _add(context), icon: const Icon(Icons.person_add_alt), label: const Text('Add')),
      );
    },
  );

  void _add(BuildContext context) => unawaited(showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (sheet) {
      Widget item(IconData i, String t, String s, void Function() f, {bool on = true}) => ListTile(
        enabled: on,
        leading: Icon(i),
        title: Text(t),
        subtitle: Text(s),
        onTap: () {
          Navigator.pop(sheet);
          f();
        },
      );
      final on = _radio.isOn && _link.status?.isTower != true;
      return SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('Add a contact', style: smallTitle(sheet)),
            if (!on) Padding(padding: const EdgeInsets.all(8), child: Text('Connect your radio first.', style: softText(sheet))),
            if (_radio.heard.isNotEmpty) item(Icons.person_search_outlined, 'Heard nearby', '${_radio.heard.length} your radio heard but didn\'t keep', () => goTo(context, const HeardScreen()), on: on),
            item(Icons.qr_code_scanner, 'Scan a QR code', 'From the other person\'s app', () => unawaited(scanCard(context)), on: on),
            item(Icons.link, 'Paste a link or key', 'A meshcore:// link, or 64 letters and numbers', () => unawaited(pasteCard(context)), on: on),
            item(Icons.qr_code_2, 'Show my QR code', 'So others can add you', () => unawaited(showMyCard(context)), on: on),
          ],
        ),
      );
    },
  ));
}

/// What can be done with a contact.
void contactSheet(BuildContext context, Contact c) => unawaited(showModalBottomSheet<void>(
  context: context,
  showDragHandle: true,
  isScrollControlled: true,
  builder: (sheet) {
    Widget item(IconData i, String t, void Function() f, {bool on = true}) => ListTile(
      enabled: on,
      leading: Icon(i),
      title: Text(t),
      onTap: () {
        Navigator.pop(sheet);
        f();
      },
    );
    final on = _radio.isOn, hops = c.hops, heard = c.lastHeard;
    return SafeArea(
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(c.name, style: smallTitle(sheet)),
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 4, 24, 8),
              child: Text(
                [c.kind.words, if (heard != null) 'last heard ${shortTime(sheet, heard)}', hops == null ? 'route not known' : hops == 0 ? 'heard directly' : 'through $hops ${hops == 1 ? 'repeater' : 'repeaters'}'].join(', '),
                textAlign: TextAlign.center,
                style: softText(sheet),
              ),
            ),
            if (unreadIn(person: c) > 0) item(Icons.done_all, 'Mark as read', () => readIn(person: c)),
            if (c.kind == Kind.room) item(Icons.login, 'Sign in', () => unawaited(signIn(context, c)), on: on),
            if (c.kind == Kind.room) item(Icons.tune, 'Settings and commands', () => goTo(context, RemoteScreen(c))),
            item(c.favourite ? Icons.star : Icons.star_outline, c.favourite ? 'Not a favourite any more' : 'Make a favourite', () => unawaited(attempt(context, () => _radio.favourite(c, !c.favourite))), on: on),
            if (c.kind != Kind.repeater) item(Icons.search, 'Search messages', () => goTo(context, SearchScreen(person: c))),
            if (c.kind != Kind.repeater) item(Icons.schedule_send_outlined, 'Send a message later', () => goTo(context, LaterScreen(person: c))),
            if (c.kind != Kind.repeater) item(Icons.save_alt, 'Save the messages as a file', () => unawaited(exportMessages(context, c.id, c.name))),
            if (c.repeats) item(Icons.show_chart, 'Signal history', () => goTo(context, SignalScreen(c))),
            if (c.repeats) item(Icons.public, 'Its regions', () => unawaited(askRegions(context, c)), on: on),
            if (!c.tower) item(Icons.network_ping, 'Ping', () => unawaited(ping(context, c)), on: on),
            if (c.hasPlace) item(Icons.explore_outlined, 'Compass', () => goTo(context, CompassScreen(c.name, c.lat!, c.lon!, seen: c.lastHeard))),
            if (c.hasPlace) item(Icons.landscape_outlined, 'Line of sight', () => sightFrom(context, c.name, LatLng(c.lat!, c.lon!))),
            if (c.kind == Kind.person) ...safetyItems(context, sheet, person: c),
            if (c.kind == Kind.person) liveItem(context, sheet, person: c),
            if (c.kind == Kind.person) item(Icons.checklist, 'Shared lists', () => goTo(context, ListsScreen(person: c))),
            if (c.kind == Kind.person) item(isConfirmed(c) ? Icons.verified_user : Icons.verified_user_outlined, isConfirmed(c) ? 'Confirmed: it is really them' : 'Check it is really them', () => goTo(context, ConfirmScreen(c))),
            item(Icons.qr_code_2, 'Share', () => goTo(context, CardScreen(title: c.name, link: c.link, about: 'Scan it with HopCell or another MeshCore app.'))),
            if (hops != null) item(Icons.alt_route, 'Find a new route', () => unawaited(attempt(context, () => _radio.forgetRoute(c), done: 'The next message looks for a new route.')), on: on),
            item(Icons.delete_outline, 'Delete', () async {
              if (await sure(context, 'Delete ${c.name}?', 'It is removed from your radio, and your messages with it from this phone.', 'Delete') && context.mounted) await attempt(context, () => _radio.remove(c));
            }, on: on),
          ],
        ),
      ),
    );
  },
));

/// Heard by the radio, but not kept there.
class HeardScreen extends StatelessWidget {
  const HeardScreen({super.key});
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _radio,
    builder: (context, _) {
      final all = _radio.heard.values.toList()..sort((a, b) => b.heard - a.heard);
      return Scaffold(
        appBar: AppBar(title: const Text('Heard nearby')),
        body: SafeArea(
          child: ListView(
            padding: const EdgeInsets.symmetric(vertical: 12),
            children: [
              if (all.isEmpty) Padding(padding: const EdgeInsets.all(20), child: Text('Nobody new.', style: softText(context, 16))),
              if (all.isNotEmpty)
                Panel(children: [
                  for (final c in all) PanelRow(leading: contactIcon(c), title: c.name, about: c.kind.words, trailing: FilledButton(onPressed: () => unawaited(attempt(context, () => _radio.put(c), done: '${c.name} added.')), child: const Text('Add'))),
                ]),
            ],
          ),
        ),
      );
    },
  );
}
