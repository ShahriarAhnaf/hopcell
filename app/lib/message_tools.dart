// Tools for messages: send one later, find one, and save a conversation as a file.
import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:share_plus/share_plus.dart';

import 'channels.dart';
import 'chat.dart';
import 'home.dart';
import 'look.dart';
import 'radio/frames.dart';
import 'radio/radio.dart';
import 'radio/saved.dart';
import 'settings.dart';

final _radio = MeshRadio.instance;

// --- Later ---

class LaterMessage {
  final String to, text; // to: the conversation
  final DateTime at;
  const LaterMessage(this.to, this.text, this.at);
}

/// Messages that go out by themselves at a time. The phone sends them, so it must be on and connected.
class Later extends ChangeNotifier {
  Later._();
  static final Later instance = Later._();

  /// One that couldn't go out for this long is kept, but not sent any more: it may not be true now.
  static const tooLate = Duration(hours: 1);
  Timer? _clock;
  bool _busy = false;

  List<LaterMessage> get all => [
    for (final m in _radio.saved.app['later'] as List? ?? const [])
      if (m case {'to': final String to, 'text': final String text, 'at': final int at}) LaterMessage(to, text, DateTime.fromMillisecondsSinceEpoch(at)),
  ]..sort((a, b) => a.at.compareTo(b.at));

  void _keep(List<LaterMessage> all) {
    _radio.saved.app['later'] = [for (final m in all) {'to': m.to, 'text': m.text, 'at': m.at.millisecondsSinceEpoch}];
    _radio.saved.changed('app');
    notifyListeners();
  }

  void add(LaterMessage m) => _keep([...all, m]);
  void remove(LaterMessage m) => _keep([for (final x in all) if (x.to != m.to || x.text != m.text || x.at != m.at) x]);

  void start() => _clock ??= Timer.periodic(const Duration(seconds: 15), (_) => unawaited(look(DateTime.now())));

  Future<void> look(DateTime now) async {
    if (_busy || !_radio.isOn || _radio.loading) return;
    _busy = true;
    try {
      for (final m in all) {
        if (m.at.isAfter(now) || now.difference(m.at) > tooLate) continue;
        final person = _radio.contact(m.to), group = _radio.channels.where((c) => c.id == m.to).firstOrNull;
        if (person == null && group == null) continue; // another radio is connected, or it was deleted
        remove(m); // first, so it never goes out twice
        try {
          person != null ? await _radio.write(person, m.text) : await _radio.writeTo(group!, m.text);
        } catch (_) {} // the conversation shows it as not sent
      }
    } finally {
      _busy = false;
    }
  }
}

class LaterScreen extends StatefulWidget {
  final Contact? person;
  final Channel? group;
  const LaterScreen({super.key, this.person, this.group});
  @override
  State<LaterScreen> createState() => _LaterScreenState();
}

class _LaterScreenState extends State<LaterScreen> {
  final _text = TextEditingController();
  late DateTime _at = DateTime.now().add(const Duration(hours: 1));

  String get _id => widget.person?.id ?? widget.group!.id;
  int get _most => widget.group != null && !ofHopCell(widget.group!) ? mostOverLora : MeshRadio.maxText;

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  String _when(DateTime t) => '${MaterialLocalizations.of(context).formatMediumDate(t)}, ${MaterialLocalizations.of(context).formatTimeOfDay(TimeOfDay.fromDateTime(t), alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context))}';

  Future<void> _choose() async {
    final now = DateTime.now();
    final day = await showDatePicker(context: context, initialDate: _at, firstDate: DateTime(now.year, now.month, now.day), lastDate: now.add(const Duration(days: 365)));
    if (day == null || !mounted) return;
    final time = await showTimePicker(context: context, initialTime: TimeOfDay.fromDateTime(_at));
    if (time != null && mounted) setState(() => _at = DateTime(day.year, day.month, day.day, time.hour, time.minute));
  }

  void _add() {
    final t = _text.text.trim();
    if (t.isEmpty) return say(context, 'Write the message first.');
    if (bytesOf(t) > _most) return say(context, 'That is too long by ${bytesOf(t) - _most}.');
    if (!_at.isAfter(DateTime.now())) return say(context, 'That time has passed.');
    Later.instance.add(LaterMessage(_id, t, _at));
    _text.clear();
    FocusManager.instance.primaryFocus?.unfocus();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Send later')),
    body: SafeArea(
      child: ListenableBuilder(
        listenable: Later.instance,
        builder: (context, _) {
          final waiting = Later.instance.all.where((m) => m.to == _id).toList(), now = DateTime.now();
          return ListView(
            padding: const EdgeInsets.symmetric(vertical: 8),
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('To ${widget.person?.name ?? channelName(widget.group!)}. Your phone sends it, so it must be on and connected to your radio then.', style: softText(context, 15.5)),
                    const SizedBox(height: 14),
                    TextField(controller: _text, minLines: 1, maxLines: 4, textCapitalization: TextCapitalization.sentences, decoration: const InputDecoration(hintText: 'Message')),
                    const SizedBox(height: 12),
                    Wrap(spacing: 12, runSpacing: 8, children: [
                      OutlinedButton.icon(onPressed: () => unawaited(_choose()), icon: const Icon(Icons.schedule), label: Text(_when(_at))),
                      FilledButton(onPressed: _add, child: const Text('Send it then')),
                    ]),
                    const SizedBox(height: 20),
                  ],
                ),
              ),
              if (waiting.isNotEmpty)
                Panel(children: [
                  for (final m in waiting)
                    PanelRow(
                      title: m.text,
                      about: now.difference(m.at) > Later.tooLate ? 'Not sent: no radio at ${_when(m.at)}' : _when(m.at),
                      trailing: IconButton(tooltip: 'Remove', onPressed: () => Later.instance.remove(m), icon: const Icon(Icons.close)),
                    ),
                ]),
            ],
          );
        },
      ),
    ),
  );
}

// --- Find ---

class SearchScreen extends StatefulWidget {
  final Contact? person; // null for both: everywhere
  final Channel? group;
  const SearchScreen({super.key, this.person, this.group});
  @override
  State<SearchScreen> createState() => _SearchScreenState();
}

class _SearchScreenState extends State<SearchScreen> {
  static const _most = 200;
  final _find = TextEditingController();
  late bool _everywhere = widget.person == null && widget.group == null;

  @override
  void dispose() {
    _find.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final want = _find.text.trim().toLowerCase(), only = widget.person?.id ?? widget.group?.id;
    final found = <(String, Message)>[
      if (want.isNotEmpty)
        for (final e in _radio.saved.conversations.entries)
          if (_everywhere || e.key == only)
            for (final m in e.value.messages)
              if (!m.command && (m.text.toLowerCase().contains(want) || m.who.toLowerCase().contains(want))) (e.key, m),
    ]..sort((a, b) => b.$2.at.compareTo(a.$2.at));
    return Scaffold(
      appBar: AppBar(title: const Text('Search messages')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.symmetric(vertical: 8),
          children: [
            Padding(padding: const EdgeInsets.symmetric(horizontal: 16), child: TextField(controller: _find, autofocus: true, onChanged: (_) => setState(() {}), decoration: const InputDecoration(prefixIcon: Icon(Icons.search), hintText: 'A word or a name'))),
            if (only != null) SwitchListTile(title: const Text('All conversations'), value: _everywhere, onChanged: (v) => setState(() => _everywhere = v)),
            if (want.isNotEmpty) Padding(padding: const EdgeInsets.fromLTRB(16, 8, 16, 8), child: Text(found.isEmpty ? 'Nothing found.' : found.length > _most ? 'The newest $_most of ${found.length}' : '${found.length} found', style: softText(context))),
            for (final (id, m) in found.take(_most)) _result(context, id, m),
          ],
        ),
      ),
    );
  }

  Widget _result(BuildContext context, String id, Message m) {
    final person = _radio.contact(id), group = _radio.channels.where((c) => c.id == id).firstOrNull;
    final where = person?.name ?? (group != null ? channelName(group) : 'An old conversation');
    return PanelRow(
      title: inWords(m.text),
      about: [m.mine ? 'You' : m.who, if (_everywhere && where != m.who) where, shortTime(context, m.at)].where((s) => s.isNotEmpty).join(', '),
      onTap: person == null && group == null ? null : () => goTo(context, ConversationScreen(person: person, group: group)),
    );
  }
}

// --- Save as a file ---

/// One line for each message, oldest first.
String asText(String name, Iterable<Message> all) {
  String two(int n) => n.toString().padLeft(2, '0');
  return [
    name,
    '',
    for (final m in all)
      if (!m.command) '${m.at.year}-${two(m.at.month)}-${two(m.at.day)} ${two(m.at.hour)}:${two(m.at.minute)}  ${m.mine ? 'You' : m.who}: ${m.text.replaceAll('\n', '\n    ')}',
    '',
  ].join('\n');
}

Future<void> exportMessages(BuildContext context, String id, String name) async {
  final all = _radio.saved.conversations[id]?.messages.where((m) => !m.command) ?? const <Message>[];
  if (all.isEmpty) return say(context, 'There are no messages to save.');
  try {
    await SharePlus.instance.share(ShareParams(files: [XFile.fromData(utf8.encode(asText(name, all)), mimeType: 'text/plain')], fileNameOverrides: ['HopCell messages.txt']));
  } catch (_) {
    if (context.mounted) say(context, 'That didn\'t work.');
  }
}
