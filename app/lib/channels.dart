// The Channels tab: Public, # channels, private channels and HopCell groups.
import 'dart:async';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import 'cards.dart';
import 'chat.dart';
import 'home.dart';
import 'link.dart';
import 'look.dart';
import 'map_tools.dart';
import 'message_tools.dart';
import 'notices.dart';
import 'radio/frames.dart';
import 'radio/radio.dart';
import 'safety.dart';
import 'screens.dart';
import 'settings.dart';
import 'signal_map.dart';

final _link = HopCellLink.instance;
final _radio = _link.radio;

/// On a HopCell radio, channels from 8 on belong to the HopCell network. The others are MeshCore's, over LoRa.
bool ofHopCell(Channel c) => _link.isHopCell && c.number >= winternetPublic;
bool openToAll(Channel c) => c.isPublic || (ofHopCell(c) && c.number == winternetPublic);

/// A HopCell radio has two Public channels: its own, and MeshCore's.
String channelName(Channel c) => _link.isHopCell && c.isPublic ? 'MeshCore Public' : c.name.isEmpty ? 'Channel ${c.number}' : c.name;
IconData channelIcon(Channel c) => openToAll(c) ? Icons.cell_tower : c.isHashtag ? Icons.tag : Icons.lock_outline;
String whoReads(Channel c) => openToAll(c) ? 'Everyone can read this' : c.isHashtag ? 'Anyone who knows the name can read this' : 'Only members can read this';

class ChannelsTab extends StatelessWidget {
  const ChannelsTab({super.key});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: everything(),
    builder: (context, _) {
      final l = Look.of(context);
      int place(Channel c) => ofHopCell(c) && openToAll(c) ? 0 : c.isPublic ? 1 : 2;
      // The signal map uses one of its own while it records. Nobody talks there.
      final all = [for (final c in _radio.channels) if (!SignalMap.instance.isOn || c.name != SignalMap.channel) c]
        ..sort((a, b) {
          if (place(a) != place(b)) return place(a) - place(b);
          return (lastIn(group: b)?.$2 ?? DateTime(1970)).compareTo(lastIn(group: a)?.$2 ?? DateTime(1970));
        });
      return Scaffold(
        body: SafeArea(
          bottom: false,
          child: ListView(
            padding: const EdgeInsets.only(bottom: 96),
            children: [
              const TabTop('Channels'),
              if (_link.isHopCell && _link.emergencyOpen && _link.emergencyFrom != null)
                Panel(
                  margin: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                  children: [PanelRow(leading: HexIcon(Icons.warning_amber, color: l.red), title: 'Emergency open', about: 'Opened by ${_link.emergencyFrom}. Keep Public clear.')],
                ),
              if (all.isEmpty)
                Padding(padding: const EdgeInsets.symmetric(horizontal: 20), child: Text(_radio.loading ? 'Reading your radio...' : _radio.isOn ? 'No channels yet. Press "Add channel".' : 'Connect a radio to see its channels.', style: softText(context, 16)))
              else
                Panel(children: [for (final c in all) _row(context, c)]),
            ],
          ),
        ),
        floatingActionButton: FloatingActionButton.extended(heroTag: 'add-channel', onPressed: () => _add(context), icon: const Icon(Icons.add), label: const Text('Add channel')),
      );
    },
  );

  Widget _row(BuildContext context, Channel c) {
    final last = lastIn(group: c), new_ = unreadIn(group: c);
    return PanelRow(
      leading: HexIcon(channelIcon(c)),
      title: channelName(c),
      about: last?.$1 ?? whoReads(c),
      strong: new_ > 0,
      trailing: Column(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Row(mainAxisSize: MainAxisSize.min, children: [
            if (_radio.alerts(c.id) != Alerts.all) Padding(padding: const EdgeInsets.only(right: 4), child: Icon(alertIcon(c), size: 16, color: Look.of(context).soft, semanticLabel: alertWords(c))),
            Text(last == null ? '' : shortTime(context, last.$2), style: softText(context, 13.5)),
          ]),
          const SizedBox(height: 3),
          new_ > 0 ? CountBadge(new_) : const SizedBox(height: 22),
        ],
      ),
      onTap: () => goTo(context, ConversationScreen(group: c)),
      onLongPress: () => channelSheet(context, c),
    );
  }

  void _add(BuildContext context) => unawaited(showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (sheet) {
      final on = _radio.isOn && _link.status?.isTower != true;
      Widget item(IconData i, String t, String s, void Function() f) => ListTile(
        enabled: on,
        leading: Icon(i),
        title: Text(t),
        subtitle: Text(s),
        onTap: () {
          Navigator.pop(sheet);
          f();
        },
      );
      return SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('Add a channel', style: smallTitle(sheet)),
            if (!on) Padding(padding: const EdgeInsets.all(8), child: Text('Connect your radio first.', style: softText(sheet))),
            if (_link.isHopCell && _link.hasKey) item(Icons.mic_none, 'Make a HopCell group', 'Private, with voice. You add the people', () => unawaited(_group(context))),
            item(Icons.lock_outline, 'Make a private channel', 'Only people you share it with can read it', () => unawaited(_private(context))),
            item(Icons.tag, 'Join a # channel', 'Anyone who knows the name can read it', () => unawaited(_hashtag(context))),
            if (!_radio.channels.any((c) => c.isPublic)) item(Icons.cell_tower, 'Join MeshCore\'s Public', 'Everyone can read it', () => unawaited(attempt(context, () => _radio.addChannel('Public', Channel.everyone)))),
            item(Icons.qr_code_scanner, 'Scan a QR code', 'From someone in the channel', () => unawaited(scanCard(context))),
            item(Icons.link, 'Paste a link', 'It starts with meshcore://channel', () => unawaited(pasteCard(context))),
          ],
        ),
      );
    },
  ));

  Future<void> _group(BuildContext context) async {
    final name = await askText(context, 'Group name', max: 24, button: 'Make it');
    if (name == null || name.isEmpty || !context.mounted) return;
    await runAndShow(context, 'group new $name');
    await _radio.readChannels();
  }

  Future<void> _private(BuildContext context) async {
    final name = await askText(context, 'Channel name', max: 31, button: 'Make it');
    if (name == null || name.isEmpty || !context.mounted) return;
    if (name.startsWith('#')) return say(context, 'Names with # are for channels anyone can join.');
    final r = Random.secure(), secret = Uint8List.fromList(List.generate(16, (_) => r.nextInt(256)));
    Channel? made;
    if (await attempt(context, () async => made = await _radio.addChannel(name, secret)) && context.mounted) _show(context, made!);
  }

  Future<void> _hashtag(BuildContext context) async {
    final v = await askText(context, 'Channel name', start: '#', max: 31, button: 'Join');
    if (v == null || !context.mounted) return;
    final name = '#${v.toLowerCase().replaceAll(RegExp(r'[^a-z0-9-]'), '')}';
    if (name.length < 2) return say(context, 'Use letters, numbers and dashes.');
    await attempt(context, () => _radio.addChannel(name, Channel.secretOf(name)), done: 'You joined $name.');
  }
}

void _show(BuildContext context, Channel c) =>
    goTo(context, CardScreen(title: channelName(c), link: c.link, about: openToAll(c) || c.isHashtag ? 'Scan it to join.' : 'Anyone who sees this code can read the channel. Show it only to people you trust.'));

/// Someone on the same network gets the group's key.
Future<void> _addTo(BuildContext context, Channel g) async {
  final people = _radio.contacts.where((c) => c.kind == Kind.person).toList()..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
  final c = await showModalBottomSheet<Contact>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (s) => SafeArea(child: SizedBox(height: MediaQuery.sizeOf(s).height * .6, child: ListView(children: [for (final p in people) ListTile(title: Text(p.name), onTap: () => Navigator.pop(s, p))]))),
  );
  if (c != null && context.mounted) await runAndShow(context, 'group add ${g.name}: ${c.name}');
}

void channelSheet(BuildContext context, Channel c) => unawaited(showModalBottomSheet<void>(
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
    return SafeArea(
      child: SingleChildScrollView(child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(channelName(c), style: smallTitle(sheet)),
          Padding(padding: const EdgeInsets.fromLTRB(24, 4, 24, 8), child: Text(whoReads(c), style: softText(sheet))),
          if (unreadIn(group: c) > 0) item(Icons.done_all, 'Mark as read', () => readIn(group: c)),
          ...safetyItems(context, sheet, group: c),
          liveItem(context, sheet, group: c),
          item(Icons.checklist, 'Shared lists', () => goTo(context, ListsScreen(group: c))),
          item(Icons.search, 'Search messages', () => goTo(context, SearchScreen(group: c))),
          item(Icons.schedule_send_outlined, 'Send a message later', () => goTo(context, LaterScreen(group: c))),
          item(Icons.save_alt, 'Save the messages as a file', () => unawaited(exportMessages(context, c.id, channelName(c)))),
          item(alertIcon(c), 'Notifications: ${alertWords(c)}', () => alertSheet(context, c)),
          // A HopCell group's key never leaves the radio, so it has no code to show.
          if (!ofHopCell(c)) item(Icons.qr_code_2, 'Share', () => _show(context, c)),
          if (ofHopCell(c) && !openToAll(c)) item(Icons.person_add_alt, 'Add someone', () => unawaited(_addTo(context, c)), on: _radio.isOn),
          if (!(ofHopCell(c) && openToAll(c)))
            item(Icons.logout, 'Leave', () async {
              if (await sure(context, 'Leave ${channelName(c)}?', 'Its messages are removed from this phone.', 'Leave') && context.mounted) await attempt(context, () => _radio.leaveChannel(c));
            }, on: _radio.isOn),
        ],
      )),
    );
  },
));
