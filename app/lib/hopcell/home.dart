// The four tabs: Chats, Talk, Map and Radio.
import 'dart:async';

import 'package:flutter/material.dart';

import '../connector/meshcore_connector.dart';
import '../connector/meshcore_protocol.dart';
import '../helpers/contact_share_message.dart';
import '../helpers/gif_helper.dart';
import '../helpers/marker_message.dart';
import '../models/channel.dart';
import '../models/contact.dart';
import '../models/message.dart';
import '../screens/add_contact_screen.dart';
import '../screens/channels_screen.dart';
import '../screens/chat_screen.dart';
import '../screens/contacts_screen.dart';
import '../screens/discovery_screen.dart';
import '../screens/settings_screen.dart';
import '../widgets/connect_sheet.dart';
import '../widgets/node_info_sheet.dart';
import 'chat.dart';
import 'files.dart';
import 'link.dart';
import 'look.dart';
import 'map.dart';
import 'screens.dart';
import 'voice.dart';

final _link = HopCellLink.instance;
MeshCoreConnector get _radio => _link.connector;
Listenable _all() => Listenable.merge([_link, _radio]);

void _go(BuildContext c, Widget w) => unawaited(Navigator.of(c).push(MaterialPageRoute<void>(builder: (_) => w)));

class HopShell extends StatefulWidget {
  final int tab;
  const HopShell({super.key, this.tab = 0});

  static void open(BuildContext c, int tab) =>
      unawaited(Navigator.of(c).pushAndRemoveUntil(PageRouteBuilder<void>(pageBuilder: (_, _, _) => HopShell(tab: tab), transitionDuration: Duration.zero), (_) => false));

  @override
  State<HopShell> createState() => _HopShellState();
}

class _HopShellState extends State<HopShell> {
  late int _tab = widget.tab;
  late final Set<int> _made = {_tab};

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(tellAboutUpdate(context));
    });
  }

  void _pick(int i) {
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      _tab = i;
      _made.add(i);
    });
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: _tab == 0,
    onPopInvokedWithResult: (left, _) {
      if (!left) _pick(0);
    },
    child: Scaffold(
      body: IndexedStack(
        index: _tab,
        children: [
          for (var i = 0; i < 4; i++)
            !_made.contains(i) ? const SizedBox.shrink() : TickerMode(enabled: i == _tab, child: switch (i) { 0 => const ChatsTab(), 1 => const TalkTab(), 2 => const MapTab(), _ => const RadioTab() }),
        ],
      ),
      bottomNavigationBar: HopNav(tab: _tab, onPick: _pick),
    ),
  );
}

class HopNav extends StatelessWidget {
  final int tab;
  final ValueChanged<int> onPick;
  const HopNav({super.key, required this.tab, required this.onPick});
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _all(),
    builder: (context, _) {
      final l = Look.of(context);
      final heard = _link.recordings.where((r) => !r.mine && r.state != 3 && r.complete).length;
      Widget item(int i, IconData icon, IconData full, String label, int count) {
        final on = i == tab;
        return Expanded(
          child: Semantics(
            selected: on,
            button: true,
            child: InkResponse(
              onTap: () => onPick(i),
              radius: 44,
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 9),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Badge(isLabelVisible: count > 0, backgroundColor: l.blaze, textColor: l.onBlaze, label: Text(count > 99 ? '99+' : '$count'), child: Icon(on ? full : icon, size: 26, color: on ? l.pine : l.soft)),
                    const SizedBox(height: 3),
                    Text(label, style: TextStyle(fontSize: 13.5, fontWeight: on ? FontWeight.w700 : FontWeight.w500, color: on ? l.pine : l.soft)),
                  ],
                ),
              ),
            ),
          ),
        );
      }

      return Material(
        color: l.card,
        shape: Border(top: BorderSide(color: l.line)),
        child: SafeArea(
          top: false,
          child: Row(
            children: [
              item(0, Icons.chat_bubble_outline, Icons.chat_bubble, 'Chats', _radio.getTotalUnreadCount() + _link.files.where((f) => f.complete && !f.mine && !f.seen).length),
              item(1, Icons.mic_none, Icons.mic, 'Talk', heard),
              item(2, Icons.map_outlined, Icons.map, 'Map', 0),
              item(3, Icons.settings_input_antenna, Icons.settings_input_antenna, 'Radio', 0),
            ],
          ),
        ),
      );
    },
  );
}

/// The title of a tab, with the signal on the right.
class TabTop extends StatelessWidget {
  final String title;
  const TabTop(this.title, {super.key});
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(20, 10, 16, 14),
    child: Row(children: [Expanded(child: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: bigTitle(context))), const SignalPill()]),
  );
}

// --- Chats ---

class _Row {
  final String name, about;
  final DateTime? at;
  final int unread;
  final Contact? person;
  final Channel? group;
  _Row(this.name, this.about, this.at, this.unread, {this.person, this.group});
}

/// A HopCell radio has two Public groups: its own, and MeshCore's over LoRa.
String groupName(Channel c) => _link.isHopCell && c.index < winternetPublic && c.isPublicChannel
    ? 'MeshCore Public'
    : c.name.isEmpty
    ? 'Group ${c.index}'
    : c.name;

/// What a message says, for a list. Places, pictures and cards are sent as codes.
String inWords(String t) {
  if (GifHelper.parseGif(t) != null) return 'GIF';
  final m = parseMarkerText(t);
  if (m != null) return m.label.isEmpty ? 'Shared a place' : 'Shared a place: ${m.label}';
  if (parseContactShare(t) != null) return 'Shared a contact';
  return t.replaceAll('\n', ' ');
}

SmallFile? _newestFile(int place, String? person) => _link.filesIn(place, person).fold(null, (a, f) => a == null || f.sent.isAfter(a.sent) ? f : a);
bool _after(DateTime a, DateTime? b) => b == null || a.isAfter(b);

DateTime? _later(DateTime? a, DateTime? b) => a == null ? b : b == null || a.isAfter(b) ? a : b;

class ChatsTab extends StatefulWidget {
  const ChatsTab({super.key});
  @override
  State<ChatsTab> createState() => _ChatsTabState();
}

class _ChatsTabState extends State<ChatsTab> {
  final _find = TextEditingController();

  @override
  void dispose() {
    _find.dispose();
    super.dispose();
  }

  _Row _group(Channel c) {
    final m = _radio.latestVisibleChannelMessage(c);
    final v = _link.recordings.where((r) => r.place == c.index && c.index >= winternetPublic && r.complete).fold<Recording?>(null, (a, r) => a == null || r.sent.isAfter(a.sent) ? r : a);
    final voice = v != null && (m == null || v.sent.isAfter(m.receivedAt));
    final about = voice
        ? '${v.mine ? 'You' : _link.nameOf(v.from)}: voice message, ${v.seconds} seconds'
        : m == null
        ? (c.isPublicChannel || c.index == winternetPublic ? 'Everyone can read this' : 'Nothing yet')
        : '${m.isOutgoing ? 'You' : m.senderName}: ${inWords(m.text)}';
    final last = _later(m?.receivedAt, v?.sent), f = c.index >= winternetPublic ? _newestFile(c.index, null) : null;
    final file = f != null && _after(f.sent, last);
    return _Row(groupName(c), file ? '${f.mine ? 'You' : _link.nameOf(f.from)}: file, ${f.name}' : about, _later(last, f?.sent), _radio.getUnreadCountForChannel(c) + (f == null ? 0 : _link.unseenFiles(c.index, null)), group: c);
  }

  _Row _person(Contact c) {
    Message? m;
    for (final x in _radio.getMessages(c).reversed) {
      if (!x.isCli) {
        m = x;
        break;
      }
    }
    final v = _link.recordings.where((r) => r.place == 255 && r.complete && keyHex(r.from) == c.publicKeyHex.toLowerCase()).fold<Recording?>(null, (a, r) => a == null || r.sent.isAfter(a.sent) ? r : a);
    final voice = v != null && (m == null || v.sent.isAfter(m.receivedAt));
    final about = voice
        ? '${v.mine ? 'You: voice' : 'Voice'} message, ${v.seconds} seconds'
        : m == null
        ? (c.type == advTypeRoom ? 'Room' : 'No messages yet')
        : !m.isOutgoing
        ? inWords(m.text)
        : m.status == MessageStatus.failed
        ? 'Not delivered: ${inWords(m.text)}'
        : 'You: ${inWords(m.text)}';
    final last = _later(m?.receivedAt, v?.sent), f = _newestFile(255, c.publicKeyHex);
    final file = f != null && _after(f.sent, last);
    return _Row(c.name, file ? '${f.mine ? 'You: file' : 'File'}, ${f.name}' : about, _later(last, f?.sent), _radio.getUnreadCountForContact(c) + _link.unseenFiles(255, c.publicKeyHex), person: c);
  }

  void _open(_Row r) {
    final p = r.person;
    if (p != null && p.type == advTypeRoom) {
      // Signing in to a room needs the radio. Without one, its saved messages still open.
      _radio.isConnected ? showRoomLoginDialog(context, p) : _go(context, ChatScreen(contact: p));
    } else {
      _go(context, ConversationScreen(person: p, group: r.group));
    }
  }

  Widget _row(_Row r) => PanelRow(
    leading: r.person != null && r.person!.type != advTypeRoom ? PersonIcon(r.name) : HexIcon(r.group == null ? Icons.meeting_room_outlined : r.group!.isPublicChannel || r.group!.index == winternetPublic ? Icons.cell_tower : r.group!.isHashtagChannel ? Icons.tag : Icons.lock_outline),
    title: r.name,
    about: r.about,
    strong: r.unread > 0,
    trailing: Column(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [Text(r.at == null ? '' : shortTime(context, r.at!), style: softText(context, 13.5)), const SizedBox(height: 3), r.unread > 0 ? CountBadge(r.unread) : const SizedBox(height: 22)],
    ),
    onTap: () => _open(r),
    onLongPress: () => _more(r),
  );

  void _more(_Row r) => unawaited(showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    builder: (sheet) => SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(r.name, style: smallTitle(sheet)),
          const SizedBox(height: 8),
          if (r.unread > 0)
            ListTile(
              leading: const Icon(Icons.done_all),
              title: const Text('Mark as read'),
              onTap: () {
                Navigator.pop(sheet);
                r.person != null ? _radio.markContactRead(r.person!.publicKeyHex) : _radio.markChannelRead(r.group!.index);
              },
            ),
          ListTile(
            leading: const Icon(Icons.tune),
            title: Text(r.person != null ? 'Edit, share or delete people' : 'Edit, share or leave groups'),
            onTap: () {
              Navigator.pop(sheet);
              _go(context, r.person != null ? const ContactsScreen() : const ChannelsScreen());
            },
          ),
        ],
      ),
    ),
  ));

  void _new() => unawaited(showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (sheet) {
      Widget item(IconData i, String t, String s, Widget to) => ListTile(
        leading: Icon(i),
        title: Text(t),
        subtitle: Text(s),
        onTap: () {
          Navigator.pop(sheet);
          _go(context, to);
        },
      );
      return SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('New chat', style: smallTitle(sheet)),
            const SizedBox(height: 8),
            item(Icons.person_search_outlined, 'People your radio has heard', 'Pick someone and start talking', const DiscoveryScreen()),
            item(Icons.person_add_alt, 'Add a person', 'With their key, link or QR code', const AddContactScreen()),
            item(Icons.group_add_outlined, 'Join or make a group', 'Use the + button there', const ChannelsScreen()),
          ],
        ),
      );
    },
  ));

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _all(),
    builder: (context, _) {
      final l = Look.of(context);
      final want = _find.text.trim().toLowerCase();
      bool fits(_Row r) => want.isEmpty || r.name.toLowerCase().contains(want);
      int newest(_Row a, _Row b) => (b.at ?? DateTime(1970)).compareTo(a.at ?? DateTime(1970));
      final groups = [for (final c in _radio.channels) if (!c.isEmpty) _group(c)].where(fits).toList()
        ..sort((a, b) {
          int first(_Row r) => r.group!.index == winternetPublic ? 0 : r.group!.isPublicChannel ? 1 : 2;
          return first(a) != first(b) ? first(a) - first(b) : newest(a, b);
        });
      final everyone = _radio.contacts.where((c) => c.type == advTypeChat || c.type == advTypeRoom).toList();
      final people = everyone.map(_person).where(fits).toList()
        ..sort((a, b) {
          final t = newest(a, b);
          return t != 0 ? t : b.person!.lastSeen.compareTo(a.person!.lastSeen);
        });
      final many = everyone.length + _radio.channels.length > 8;
      return Scaffold(
        body: SafeArea(
          bottom: false,
          child: CustomScrollView(
            slivers: [
              const SliverToBoxAdapter(child: TabTop('Chats')),
              if (many)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                    child: TextField(controller: _find, onChanged: (_) => setState(() {}), decoration: const InputDecoration(prefixIcon: Icon(Icons.search), hintText: 'Find a person or group')),
                  ),
                ),
              if (_link.isHopCell && want.isEmpty && _link.emergencyOpen && _link.emergencyFrom != null)
                SliverToBoxAdapter(
                  child: Panel(
                    margin: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                    children: [PanelRow(leading: HexIcon(Icons.warning_amber, color: l.red), title: 'Emergency open', about: 'Opened by ${_link.emergencyFrom}. Keep Public clear.')],
                  ),
                ),
              if (groups.isNotEmpty) SliverToBoxAdapter(child: Panel(children: [for (final g in groups) _row(g)])),
              SliverToBoxAdapter(child: Padding(padding: const EdgeInsets.fromLTRB(20, 20, 20, 10), child: Semantics(header: true, child: Text('People', style: smallTitle(context))))),
              if (people.isEmpty)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 20),
                    child: Text(want.isEmpty ? 'People appear here when your radio hears them. You can also add someone with "New chat".' : 'Nobody with that name.', style: softText(context, 16)),
                  ),
                )
              else
                SliverPadding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  sliver: SliverList.builder(
                    itemCount: people.length,
                    itemBuilder: (context, i) => Material(
                      color: l.card,
                      clipBehavior: Clip.antiAlias,
                      borderRadius: BorderRadius.vertical(top: Radius.circular(i == 0 ? 16 : 0), bottom: Radius.circular(i == people.length - 1 ? 16 : 0)),
                      child: Column(children: [if (i > 0) Divider(height: 1, thickness: 1, color: l.line), _row(people[i])]),
                    ),
                  ),
                ),
              const SliverToBoxAdapter(child: SizedBox(height: 96)),
            ],
          ),
        ),
        floatingActionButton: FloatingActionButton.extended(heroTag: 'new-chat', onPressed: _new, icon: const Icon(Icons.add), label: const Text('New chat')),
      );
    },
  );
}

// --- Talk ---

class TalkTab extends StatefulWidget {
  const TalkTab({super.key});
  @override
  State<TalkTab> createState() => _TalkTabState();
}

class _TalkTabState extends State<TalkTab> with HoldToTalk {
  String _to = 'Public';
  int _range = 0;
  bool _live = false;

  @override
  void initState() {
    super.initState();
    if (_link.isHopCell) unawaited(_link.refresh());
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _all(),
    builder: (context, _) {
      final l = Look.of(context);
      final places = voicePlaces();
      final to = places.where((p) => p.name == _to).firstOrNull ?? places.firstOrNull;
      final level = _link.status?.level ?? 0;
      final mayLive = level == 5 && _link.emergencyOpen;
      final live = mayLive && _live;
      final target = live ? places.firstOrNull : to;
      final newest = _link.recordings.where((r) => r.complete && !r.mine).fold<Recording?>(null, (a, r) => a == null || r.sent.isAfter(a.sent) ? r : a);
      final range = target?.place == winternetPublic && level >= 2 ? _range : 0;
      return SafeArea(
        bottom: false,
        child: LayoutBuilder(
          builder: (context, box) => SingleChildScrollView(
            physics: talking ? const NeverScrollableScrollPhysics() : null,
            child: ConstrainedBox(
              constraints: BoxConstraints(minHeight: box.maxHeight),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Column(children: [
                    const TabTop('Talk'),
                    if (places.isNotEmpty)
                      SizedBox(
                        height: 48,
                        child: SingleChildScrollView(
                          scrollDirection: Axis.horizontal,
                          padding: const EdgeInsets.symmetric(horizontal: 16),
                          child: Row(
                            children: [
                              for (final p in places)
                                Padding(
                                  padding: const EdgeInsets.only(right: 8),
                                  child: ChoiceChip(label: Text(p.name), selected: p == target, showCheckmark: false, selectedColor: l.pine, labelStyle: TextStyle(fontFamily: 'Barlow', fontSize: 16, fontWeight: FontWeight.w600, color: p == target ? l.onPine : l.ink), onSelected: talking || live ? null : (_) => setState(() => _to = p.name)),
                                ),
                            ],
                          ),
                        ),
                      ),
                    if (target?.place == winternetPublic && level >= 2 && !live)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
                        child: MediaQuery.withClampedTextScaling(maxScaleFactor: 1.25, child: SegmentedButton<int>(
                          showSelectedIcon: false,
                          segments: [
                            const ButtonSegment(value: 0, label: Text('Nearby')),
                            const ButtonSegment(value: 1, label: Text('3 towers')),
                            if (level == 3 || level == 5) const ButtonSegment(value: 2, label: Text('All towers')),
                          ],
                          selected: {_range},
                          onSelectionChanged: (v) => setState(() => _range = v.first),
                        )),
                      ),
                    if (mayLive)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
                        child: Panel(margin: EdgeInsets.zero, children: [
                          SwitchListTile(
                            title: const Text('Live voice'),
                            subtitle: const Text('Admins only, while an emergency is open. 60 seconds at a time.'),
                            value: _live,
                            onChanged: talking ? null : (v) => setState(() => _live = v),
                          ),
                        ]),
                      ),
                  ]),
                  Column(children: [
                    const SizedBox(height: 16),
                    _button(l, target, live, range),
                    const SizedBox(height: 12),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 24),
                      child: Text(
                        _link.someoneSpeaking
                            ? '${_link.speaking} is speaking'
                            : target == null
                            ? !_radio.isConnected
                                  ? 'Connect a HopCell radio to talk.'
                                  : _link.isHopCell
                                  ? 'This is a tower. Connect to your own radio to talk.'
                                  : 'Voice needs a HopCell radio. Text works with this one, in Chats.'
                            : _link.status?.connected != true
                            ? 'No tower in range. Voice needs one. Text may still go over LoRa.'
                            : target.place == winternetPublic
                            ? 'Everyone can hear this. Public is not private.'
                            : 'Only ${target.name} can hear this',
                        textAlign: TextAlign.center,
                        style: softText(context, 16),
                      ),
                    ),
                    const SizedBox(height: 16),
                  ]),
                  Column(children: [
                    if (newest != null)
                      Panel(children: [
                        PanelRow(
                          leading: IconButton.filled(style: IconButton.styleFrom(foregroundColor: l.onPine), icon: const Icon(Icons.play_arrow), tooltip: 'Play', onPressed: () => unawaited(_link.playRecording(newest))),
                          title: newest.place == 255 ? _link.nameOf(newest.from) : '${_link.nameOf(newest.from)}, ${_link.placeName(newest.place)}',
                          about: '${newest.seconds} seconds, ${shortTime(context, newest.sent)}${newest.state == 3 ? '' : ', new'}',
                          strong: newest.state != 3,
                          trailing: TextButton(onPressed: () => _go(context, const RecordingsScreen()), child: const Text('All')),
                        ),
                      ]),
                    const SizedBox(height: 12),
                    const Padding(padding: EdgeInsets.symmetric(horizontal: 16), child: EmergencyButton()),
                    const SizedBox(height: 14),
                  ]),
                ],
              ),
            ),
          ),
        ),
      );
    },
  );

  Widget _button(Look l, VoiceTo? to, bool live, int range) {
    final on = to != null && !sending;
    final color = talking ? l.red : l.pine;
    final ink = talking ? l.card : l.onPine;
    return Semantics(
      button: true,
      enabled: on,
      label: 'Hold to talk',
      child: Listener(
        onPointerDown: on ? (_) => unawaited(holdStart(to, live: live, range: range)) : null,
        onPointerUp: to == null ? null : (_) => unawaited(holdEnd(to, range: range)),
        onPointerCancel: to == null ? null : (_) => unawaited(holdEnd(to, range: range)),
        child: Opacity(
          opacity: to == null ? .35 : 1,
          child: AnimatedScale(
            scale: talking ? 1.05 : 1,
            duration: const Duration(milliseconds: 120),
            child: SizedBox.square(
              dimension: 270,
              child: CustomPaint(
                painter: HexPainter(color, ring: l.bg),
                child: ExcludeSemantics(
                  child: MediaQuery.withClampedTextScaling(maxScaleFactor: 1.15, child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(Icons.mic, size: 72, color: ink),
                      const SizedBox(height: 4),
                      Text(sending ? 'Sending...' : talking ? (live ? 'Live' : 'Recording') : 'Hold to talk', style: TextStyle(fontSize: 26, fontWeight: FontWeight.w700, color: ink)),
                      Text(talking ? '$seconds of ${live ? 60 : 30} seconds' : live ? 'Live, up to 60 seconds' : 'Up to 30 seconds', style: TextStyle(fontSize: 16, color: ink)),
                    ],
                  )),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// --- Radio ---

class RadioTab extends StatelessWidget {
  const RadioTab({super.key});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _all(),
    builder: (context, _) {
      final l = Look.of(context);
      final s = _link.status;
      final on = _radio.isConnected, hop = on && _link.isHopCell && s != null;
      final tower = hop && s.isTower;
      final name = tower ? s.tower : (_radio.selfName ?? _radio.lastRadioName ?? '');
      final battery = hop && s.millivolts > 0 ? 'Battery ${(s.millivolts / 1000).toStringAsFixed(2)} V' : _radio.batteryPercent == null ? '' : 'Battery ${_radio.batteryPercent}%';
      Widget row(IconData i, String t, String about, Widget to) => PanelRow(leading: Icon(i, color: l.ink), title: t, about: about, trailing: Icon(Icons.chevron_right, color: l.soft), onTap: () => _go(context, to));
      final set = _link.devices.where((d) => d.current.isNotEmpty).map((d) => d.title.replaceAll(RegExp(r' \(.*'), '')).toList();
      return SafeArea(
        bottom: false,
        child: ListView(
          padding: const EdgeInsets.only(bottom: 24),
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 10, 20, 20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(name.isEmpty ? 'Radio' : name, maxLines: 2, overflow: TextOverflow.ellipsis, style: bigTitle(context)),
                  const SizedBox(height: 18),
                  if (!on) ...[
                    Text('No radio connected', style: smallTitle(context)),
                    Text('Your saved chats are still here.', style: softText(context, 16)),
                    const SizedBox(height: 14),
                    FilledButton.icon(onPressed: () => unawaited(showConnectSheet(context)), icon: const Icon(Icons.bluetooth_searching), label: const Text('Connect a radio')),
                  ] else
                    Flex(
                      direction: bigLetters(context) ? Axis.vertical : Axis.horizontal,
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: bigLetters(context) ? CrossAxisAlignment.start : CrossAxisAlignment.end,
                      children: [
                        if (hop && !tower) ...[Semantics(label: '${_link.bars} of 5 bars', child: Bars(_link.bars, height: 92, color: _link.hasKey ? l.ok : l.red)), const SizedBox.square(dimension: 20)],
                        Flexible(
                          fit: bigLetters(context) ? FlexFit.loose : FlexFit.tight,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              if (hop && !tower) ...[
                                Row(children: [
                                  Icon(_link.hasKey ? Icons.check_circle : Icons.cancel, size: 22, color: _link.hasKey ? l.ok : l.red),
                                  const SizedBox(width: 6),
                                  Flexible(child: Text(_link.hasKey ? 'Registered' : 'Not registered', style: smallTitle(context).copyWith(fontSize: 22, color: _link.hasKey ? l.ok : l.red))),
                                ]),
                                Text(s.connected ? 'Connected to ${s.tower}' : 'No tower in range', style: TextStyle(fontSize: 16, color: l.ink)),
                              ] else
                                Text(tower ? 'HopCell tower' : 'MeshCore radio', style: smallTitle(context)),
                              if (battery.isNotEmpty) Text(battery, style: softText(context, 15)),
                              if (hop && s.readings.isNotEmpty) Text(s.readings, style: softText(context, 15)),
                            ],
                          ),
                        ),
                      ],
                    ),
                  if (on) ...[const SizedBox(height: 16), const RadioLinks()],
                  if (hop && !tower && !_link.hasKey) ...[
                    const SizedBox(height: 16),
                    FilledButton(onPressed: () => showSignal(context), child: const Text('See why, or ask for a key')),
                  ],
                ],
              ),
            ),
            if (hop)
              Panel(children: [
                row(Icons.cell_tower, 'Test a tower spot', 'HaLow, LoRa and Bluetooth strength', const PlacementScreen()),
                if (!tower) row(Icons.format_list_numbered, 'Ready-made messages', _link.ready.isEmpty ? 'For the rotary switch and send button' : '${_link.ready.length} on the rotary switch', const ReadyScreen()),
                row(Icons.cable, 'Pins and sensors', set.isEmpty ? 'Lights, beeper, buttons, sensors' : set.join(', '), const DevicesScreen()),
                row(Icons.vpn_key_outlined, 'Network access', tower ? 'Owner, requests and bans' : 'Your key, name and level', const AccessScreen()),
              ]),
            if (hop) const SizedBox(height: 14),
            Panel(children: [
              row(Icons.system_update_alt, 'Updates', hop && (s.updateWaiting || s.updateReady) ? 'A newer version is waiting' : 'App and firmware', const UpdatesScreen()),
              row(Icons.router_outlined, 'Repeaters, rooms and sensors', 'Everything MeshCore your radio knows', const ContactsScreen()),
              row(Icons.tune, 'All settings', 'Name, LoRa, privacy, notifications, backup', const SettingsScreen()),
              if (hop) row(Icons.terminal, 'Command line', 'Everything the radio can do', const CommandScreen()),
              row(Icons.bug_report_outlined, 'Report a problem', 'Sends a log to GitHub', const ReportScreen()),
            ]),
            if (on)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
                child: OutlinedButton.icon(onPressed: () => unawaited(_radio.disconnect(manual: true)), icon: const Icon(Icons.bluetooth_disabled), label: const Text('Disconnect')),
              ),
            Padding(padding: const EdgeInsets.fromLTRB(20, 16, 20, 0), child: Text('Radio code from MeshCore Open (MIT).', style: softText(context, 13.5))),
          ],
        ),
      );
    },
  );
}
