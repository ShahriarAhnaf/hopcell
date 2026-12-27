// One conversation: text, voice messages and ready-made messages in one place.
import 'dart:async';
import 'dart:convert';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import 'channels.dart';
import 'connect.dart';
import 'contacts.dart';
import 'files.dart';
import 'home.dart';
import 'link.dart';
import 'look.dart';
import 'map.dart';
import 'map_tools.dart';
import 'notices.dart';
import 'person_tools.dart' show isConfirmed;
import 'radio/frames.dart';
import 'radio/radio.dart';
import 'radio/reactions.dart';
import 'radio/saved.dart';
import 'safety.dart';
import 'screens.dart' show EmergencyButton;
import 'settings.dart' show attempt;
import 'voice.dart';

final _link = HopCellLink.instance;
final _radio = _link.radio;

// --- What the lists of contacts and channels show of a conversation ---

String _id(Contact? person, Channel? group) => person?.id ?? group!.id;
int _place(Contact? person, Channel? group) => person != null ? 255 : group!.number;

/// Voice and files go over HaLow: to people, and to HopCell's own channels.
bool _voiceHere(Contact? person, Channel? group) => person != null || ofHopCell(group!);

Iterable<Recording> _recordings(Contact? person, Channel? group) =>
    !_voiceHere(person, group) ? const [] : _link.recordings.where((r) => r.complete && r.place == _place(person, group) && (person == null || hex(r.from) == person.id));

Iterable<SmallFile> _files(Contact? person, Channel? group) => !_voiceHere(person, group) ? const [] : _link.filesIn(_place(person, group), person?.id);

int bytesOf(String s) => utf8.encode(s).length;

/// In a MeshCore channel, a text goes out with the name in front.
int get mostOverLora {
  final n = 160 - bytesOf(_radio.myName) - 2;
  return n < MeshRadio.maxText ? n : MeshRadio.maxText;
}

String inWords(String t) => shown(t).replaceAll('\n', ' ').replaceAllMapped(RegExp(r'@\[([^\]]+)\]'), (m) => '@${m[1]}');

/// The newest text, voice message or file, in words, and when it was.
(String, DateTime)? lastIn({Contact? person, Channel? group}) {
  (String, DateTime)? best;
  void take(String s, DateTime at) {
    if (best == null || at.isAfter(best!.$2)) best = (s, at);
  }

  String by(bool mine, String who, String what) => mine ? 'You: $what' : person?.kind == Kind.person ? what : who.isEmpty ? what : '$who: $what';
  final m = _radio.saved.conversations[_id(person, group)]?.last;
  if (m != null) take(m.state == Sent.failed ? 'Not sent: ${inWords(m.text)}' : by(m.mine, m.who, inWords(m.text)), m.at);
  for (final r in _recordings(person, group)) {
    take(by(r.mine, _link.nameOf(r.from), 'voice message, ${r.seconds} seconds'), r.sent);
  }
  for (final f in _files(person, group)) {
    take(by(f.mine, _link.nameOf(f.from), 'file, ${f.name}'), f.sent);
  }
  return best;
}

int unreadIn({Contact? person, Channel? group}) =>
    _radio.unread(_id(person, group)) + (_voiceHere(person, group) ? _link.unseen(_place(person, group), person?.id) : 0);

void readIn({Contact? person, Channel? group}) {
  _radio.read(_id(person, group));
  if (_voiceHere(person, group)) _link.see(_place(person, group), person?.id);
}

// --- One conversation ---

/// A text or a recording, from either kind of conversation.
class _Item {
  final DateTime at;
  final bool mine;
  final String who, text;
  final Message? message;
  final Recording? voice;
  final SmallFile? file;
  final bool away; // it is for someone who isn't on the network now
  _Item(this.at, this.mine, this.who, this.text, {this.message, this.voice, this.file, this.away = false});

  bool get isText => voice == null && file == null;

  /// Under every message that came in. Empty on those from before the app kept it.
  String get hops {
    if (mine) return '';
    if (message != null) return message!.hops;
    final n = voice?.hops ?? file?.hops;
    return n == null ? '' : hopsInWords(n);
  }

  bool get failed => message?.state == Sent.failed || (voice != null && voice!.mine && voice!.state == 4) || (file != null && file!.mine && file!.state == 4);

  String get state {
    if (voice != null) return const ['Sent', 'Waiting to be delivered', 'Delivered', 'Played', 'Not delivered'][voice!.state.clamp(0, 4)];
    if (file != null) return const ['Sent', 'Waiting to be delivered', 'Delivered', 'Delivered', 'Not delivered. Tap to send again', 'Sending'][file!.state.clamp(0, 5)];
    return switch (message!.state) {
      Sent.no => '',
      Sent.waiting => 'Sending',
      Sent.sent => message!.ack == 0 ? 'Sent' : away ? 'Kept at the tower until they are back' : 'Sent, not delivered yet',
      Sent.delivered => 'Delivered',
      Sent.failed => message!.ack == 0 ? 'Not sent. Tap to send again' : 'Not delivered. Tap to send again',
    };
  }
}

class ConversationScreen extends StatefulWidget {
  final Contact? person;
  final Channel? group;
  const ConversationScreen({super.key, this.person, this.group}) : assert(person != null || group != null);
  @override
  State<ConversationScreen> createState() => _ConversationScreenState();
}

class _ConversationScreenState extends State<ConversationScreen> with WidgetsBindingObserver, HoldToTalk {
  final _text = TextEditingController();
  final _scroll = ScrollController();
  String? _answering;
  bool _busy = false, _live = false;
  int _range = 0; // how far a voice message to Public goes

  Contact? get _person => widget.person == null ? null : _radio.contact(widget.person!.id) ?? widget.person;
  Channel? get _group {
    final g = widget.group;
    if (g == null) return null;
    return _radio.channels.where((c) => c.number == g.number && c.id == g.id).firstOrNull ?? g;
  }

  String get _name => _person?.name ?? channelName(_group!);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _text.addListener(() => setState(() {}));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _here(true);
    });
  }

  /// While this is on screen, its messages count as read and make no notification.
  void _here(bool yes) {
    final id = _id(widget.person, widget.group);
    if (yes || _radio.open == id) _radio.open = yes ? id : null;
  }

  /// Files and voice messages in an open conversation count as seen.
  void _see() {
    if (!_voiceHere(widget.person, widget.group)) return;
    final place = _place(widget.person, widget.group), who = widget.person?.id;
    if (_link.unseen(place, who) == 0 || WidgetsBinding.instance.lifecycleState == AppLifecycleState.paused) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _link.see(place, who);
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _here(true);
    if (state == AppLifecycleState.paused || state == AppLifecycleState.hidden) _here(false);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _here(false);
    _text.dispose();
    _scroll.dispose();
    super.dispose();
  }

  List<_Item> _items() {
    final p = _person, g = _group;
    final away = p != null && _link.isHopCell && _link.people[p.id]?.$1 == false;
    return [
      for (final m in _radio.saved.conversations[_id(p, g)]?.messages ?? const <Message>[])
        if (!m.command) _Item(m.at, m.mine, m.mine ? 'You' : m.who.isEmpty ? 'Someone' : m.who, shown(m.text), message: m, away: away),
      for (final r in _recordings(p, g)) _Item(r.sent, r.mine, r.mine ? 'You' : _link.nameOf(r.from), '', voice: r),
      for (final f in _files(p, g)) _Item(f.sent, f.mine, f.mine ? 'You' : _link.nameOf(f.from), '', file: f),
    ]..sort((a, b) => a.at.compareTo(b.at));
  }

  int get _most {
    if (_person != null || ofHopCell(_group!)) return MeshRadio.maxText;
    return mostOverLora;
  }

  int get _left => _most - utf8.encode(_text.text.trim()).length - (_answering == null ? 0 : utf8.encode('@[$_answering] ').length);

  Future<void> _send() async {
    final t = _text.text.trim();
    if (t.isEmpty || _left < 0 || _busy || !_radio.isOn) return;
    final to = _answering;
    setState(() {
      _busy = true;
      _answering = null;
    });
    _text.clear();
    try {
      if (_person != null) {
        await _radio.write(_person!, t);
      } else {
        await _radio.writeTo(_group!, to == null ? t : '@[$to] $t');
      }
    } catch (_) {
      say('That was not sent. Check the connection to your radio.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    if (_scroll.hasClients) unawaited(_scroll.animateTo(0, duration: const Duration(milliseconds: 200), curve: Curves.easeOut));
  }

  Future<void> _sendFile(String name, Uint8List content) async {
    final to = _voice;
    if (to == null) return say('Connect your HopCell radio first.');
    final wrong = await _link.sendFile(to.place, to.key, name, content);
    if (wrong != null) say(wrong);
  }

  void _attach() => unawaited(showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    builder: (sheet) {
      Widget item(IconData icon, String t, String about, bool photo) => ListTile(
        leading: Icon(icon),
        title: Text(t),
        subtitle: Text(about),
        onTap: () async {
          Navigator.pop(sheet);
          final (file, wrong) = await pickFile(photo: photo);
          if (wrong != null) say(wrong);
          if (file != null && mounted) await _sendFile(file.$1, file.$2);
        },
      );
      return SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            item(Icons.photo_outlined, 'Photo', 'Made smaller. Where it was taken is left out', true),
            item(Icons.insert_drive_file_outlined, 'File', HopCellLink.instance.fileMost == 0 ? 'The networks voted for no files' : 'Up to ${HopCellLink.instance.fileMost ~/ 1024} KB', false),
          ],
        ),
      );
    },
  ));

  Future<void> _again(_Item i) async {
    if (!_radio.isOn) return say('Connect your radio first.');
    if (i.file != null) {
      final f = i.file!;
      final wrong = await _link.sendFile(f.place, f.place == 255 ? f.from : null, f.name, f.content);
      if (wrong != null) return say(wrong);
      return _link.deleteFile(f);
    }
    if (i.message!.state == Sent.failed) _radio.delete(_id(_person, _group), i.message!);
    try {
      _person != null ? await _radio.write(_person!, i.message!.text) : await _radio.writeTo(_group!, i.message!.text);
    } catch (_) {
      say('That was not sent. Check the connection to your radio.');
    }
  }

  VoiceTo? get _voice {
    for (final v in voicePlaces()) {
      if (_person != null ? v.key != null && hex(v.key!) == _person!.id : v.key == null && ofHopCell(_group!) && v.place == _group!.number) return VoiceTo(v.place, v.key, _name);
    }
    return null;
  }

  /// Why the microphone is grey, or null if it works.
  String? get _noVoice {
    if (!_link.isHopCell) return 'Voice needs a HopCell radio. Text works with this one.';
    if (_link.status?.isTower != false) return 'This is a tower. Connect to your own radio to talk.';
    if (_voice == null) return _person != null ? '$_name has no HopCell radio on your network, so only text works.' : 'Voice works in HopCell channels. This one is MeshCore\'s, and only takes text.';
    if (_link.status?.connected != true) return 'No tower in range. Voice needs one. Text may still go over LoRa.';
    return null;
  }

  bool get _public => _group != null && ofHopCell(_group!) && _group!.number == winternetPublic;
  bool get _mayLive => _public && _link.status?.level == 5 && _link.emergencyOpen;

  /// Above the message box in Public: how far a voice message goes, and live voice for admins in an emergency.
  List<Widget> _publicVoice(Look l) {
    if (!_public || _noVoice != null) return const [];
    final level = _link.status?.level ?? 0, live = _mayLive && _live;
    return [
      if (_link.someoneSpeaking) Padding(padding: const EdgeInsets.fromLTRB(20, 4, 20, 4), child: Text('${_link.speaking} is speaking', style: smallTitle(context).copyWith(fontSize: 17, color: l.pine))),
      if (_mayLive)
        SwitchListTile(
          title: const Text('Live voice'),
          subtitle: const Text('Admins only, while an emergency is open. 60 seconds at a time.'),
          value: _live,
          onChanged: talking ? null : (v) => setState(() => _live = v),
        ),
      if (level >= 2 && !live)
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
          child: Row(children: [
            Text('Voice goes to  ', style: softText(context, 14)),
            Expanded(
              child: MediaQuery.withClampedTextScaling(maxScaleFactor: 1.1, child: SegmentedButton<int>(
                showSelectedIcon: false,
                style: const ButtonStyle(visualDensity: VisualDensity.compact, padding: WidgetStatePropertyAll(EdgeInsets.symmetric(horizontal: 6))),
                segments: [
                  const ButtonSegment(value: 0, label: Text('Nearby')),
                  const ButtonSegment(value: 1, label: Text('3 towers')),
                  if (level == 3 || level == 5) const ButtonSegment(value: 2, label: Text('All towers')),
                ],
                selected: {level == 2 || level == 4 ? _range.clamp(0, 1) : _range},
                onSelectionChanged: talking ? null : (v) => setState(() => _range = v.first),
              )),
            ),
          ]),
        ),
    ];
  }

  /// After recording: nothing goes out until the person presses Send.
  Widget _draft(Look l, VoiceDraft d) {
    Widget words(String s) => FittedBox(fit: BoxFit.scaleDown, child: Text(s));
    const size = Size(48, 54), pad = EdgeInsets.symmetric(horizontal: 8);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 12),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Semantics(liveRegion: true, child: Text('Recorded ${d.seconds == 1 ? '1 second' : '${d.seconds} seconds'} for ${d.to.name}. Not sent yet.', style: softText(context, 15.5))),
        if (d.wrong case final w?) Semantics(liveRegion: true, child: Text(w, style: softText(context, 15.5).copyWith(color: l.red, fontWeight: FontWeight.w600))),
        const SizedBox(height: 8),
        Row(children: [
          Expanded(child: OutlinedButton.icon(style: OutlinedButton.styleFrom(minimumSize: size, padding: pad), onPressed: () => unawaited(replayDraft()), icon: const Icon(Icons.play_arrow), label: words('Replay'))),
          const SizedBox(width: 8),
          Expanded(child: OutlinedButton.icon(style: OutlinedButton.styleFrom(minimumSize: size, padding: pad, foregroundColor: l.red), onPressed: eraseDraft, icon: const Icon(Icons.delete_outline), label: words('Erase'))),
          const SizedBox(width: 8),
          Expanded(child: FilledButton.icon(style: FilledButton.styleFrom(minimumSize: size, padding: pad), onPressed: () => unawaited(sendDraft(range: (_link.status?.level ?? 0) >= 2 ? _range : 0)), icon: const Icon(Icons.send), label: words('Send'))),
        ]),
      ]),
    );
  }

  Widget _mic(Look l) {
    final wrong = _noVoice, voice = _voice, live = _mayLive && _live;
    if (wrong != null && !talking && !sending) {
      return Semantics(
        button: true,
        label: 'Voice is off. $wrong',
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: () => say(wrong),
          child: Container(width: 54, height: 54, decoration: BoxDecoration(borderRadius: BorderRadius.circular(14), border: Border.all(color: l.line, width: 1.5)), child: Icon(Icons.mic_off_outlined, color: l.soft)),
        ),
      );
    }
    return Semantics(
      button: true,
      label: 'Hold to talk to $_name',
      child: Listener(
        onPointerDown: sending || voice == null ? null : (_) => unawaited(holdStart(voice, live: live)),
        onPointerUp: (_) => unawaited(holdEnd()),
        onPointerCancel: (_) => unawaited(holdEnd()),
        child: Container(width: 54, height: 54, decoration: BoxDecoration(color: talking ? l.red : l.pine, borderRadius: BorderRadius.circular(14)), child: Icon(Icons.mic, color: talking ? l.card : l.onPine)),
      ),
    );
  }

  Future<void> _react(_Item i, String emoji) async {
    try {
      await _radio.react(_id(_person, _group), i.message!, emoji);
    } catch (_) {
      say('That was not sent. Check the connection to your radio.');
    }
  }

  void _allEmoji(_Item i) => unawaited(showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (sheet) => SafeArea(
      child: SizedBox(
        height: MediaQuery.sizeOf(sheet).height * .55,
        child: GridView.extent(
          maxCrossAxisExtent: 56,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          children: [
            for (final e in reactionChoices)
              InkWell(
                borderRadius: BorderRadius.circular(28),
                onTap: () {
                  Navigator.pop(sheet);
                  unawaited(_react(i, e));
                },
                child: Center(child: Text(e, textScaler: TextScaler.noScaling, style: const TextStyle(fontSize: 28))),
              ),
          ],
        ),
      ),
    ),
  ));

  /// The people with this name. A name in a channel proves nothing, so more than one can fit.
  static List<Contact> _named(String name) => [..._radio.contacts, ..._radio.heard.values].where((c) => c.kind == Kind.person && c.name == name).toList();

  Future<void> _writeTo(String name) async {
    final all = _named(name);
    var c = all.firstOrNull;
    if (all.length > 1) {
      c = await showDialog<Contact>(
        context: context,
        builder: (d) => SimpleDialog(title: Text('Which $name?'), children: [
          for (final x in all) SimpleDialogOption(onPressed: () => Navigator.pop(d, x), child: Text('Key ${x.id.substring(0, 8)}${x.lastHeard == null ? '' : ', last heard ${shortTime(d, x.lastHeard!)}'}')),
        ]),
      );
    }
    if (c == null || !mounted) return;
    if (_radio.contact(c.id) == null && !await attempt(context, () => _radio.put(c!))) return;
    if (mounted) goTo(context, ConversationScreen(person: _radio.contact(c.id) ?? c));
  }

  void _menu(_Item i) => unawaited(showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (sheet) {
      final l = Look.of(sheet), theirs = _person?.kind != Kind.person && !i.mine && (i.message?.who.isNotEmpty ?? i.voice != null || i.file != null);
      final known = theirs ? _named(i.who) : const <Contact>[];
      Widget item(IconData icon, String t, VoidCallback f) => ListTile(
        leading: Icon(icon),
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
            if (theirs) Padding(padding: const EdgeInsets.symmetric(horizontal: 24), child: Text(i.who, maxLines: 1, overflow: TextOverflow.ellipsis, style: smallTitle(sheet))),
            if (i.message != null && !i.failed && _radio.isOn && !(_person?.kind == Kind.person && i.mine))
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                  children: [
                    for (final e in reactionChoices.take(6))
                      InkWell(
                        borderRadius: BorderRadius.circular(24),
                        onTap: () {
                          Navigator.pop(sheet);
                          unawaited(_react(i, e));
                        },
                        child: Padding(padding: const EdgeInsets.all(8), child: Text(e, textScaler: TextScaler.noScaling, style: const TextStyle(fontSize: 28))),
                      ),
                    IconButton(
                      tooltip: 'More emoji',
                      icon: Icon(Icons.add_reaction_outlined, color: l.ink),
                      onPressed: () {
                        Navigator.pop(sheet);
                        _allEmoji(i);
                      },
                    ),
                  ],
                ),
              ),
            if (_person == null && i.message != null && !i.mine && i.message!.who.isNotEmpty) item(Icons.reply, 'Reply to ${i.who}', () => setState(() => _answering = i.who)),
            if (theirs)
              ListTile(
                enabled: known.isNotEmpty,
                leading: const Icon(Icons.chat_bubble_outline),
                title: const Text('Private message'),
                subtitle: known.isEmpty ? const Text('Your radio needs their key first. It gets it when it hears them say they are here') : null,
                onTap: () {
                  Navigator.pop(sheet);
                  unawaited(_writeTo(i.who));
                },
              ),
            if (known.length == 1 && _radio.contact(known.first.id) != null) item(Icons.person_outline, 'Contact options', () => contactSheet(context, known.first)),
            if (known.length == 1 && known.first.hasPlace && _radio.contact(known.first.id) != null) item(Icons.map_outlined, 'Show on the map', () => showOnMap(known.first)),
            if (i.message != null) ...placeItems(context, sheet, i.message!.text),
            if (i.file != null) item(Icons.download_outlined, 'Save or share', () => fileSheet(context, i.file!, say)),
            if (i.isText) item(Icons.copy, 'Copy', () => unawaited(Clipboard.setData(ClipboardData(text: i.text)))),
            if (i.isText && i.mine) item(Icons.refresh, 'Send again', () => unawaited(_again(i))),
            item(Icons.delete_outline, 'Delete from this phone', () {
              if (i.voice != null) unawaited(_link.deleteRecording(i.voice!));
              if (i.file != null) unawaited(_link.deleteFile(i.file!));
              if (i.message != null) _radio.delete(_id(_person, _group), i.message!);
            }),
          ],
        )),
      );
    },
  ));

  String _about() {
    final p = _person, g = _group;
    if (p != null) {
      final here = _link.people[p.id], known = isConfirmed(p) ? 'Confirmed. ' : '';
      if (here != null) return here.$1 ? '${known}In range of your tower' : '${known}Not in range of your tower';
      return p.lastHeard == null ? '$known${p.kind.words}' : '${known}Last heard ${shortTime(context, p.lastHeard!)}';
    }
    return whoReads(g!);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: everything(),
    builder: (context, _) {
      final l = Look.of(context);
      _see();
      final items = _items().reversed.toList();
      return Scaffold(
        appBar: AppBar(
          titleSpacing: Navigator.of(context).canPop() ? 0 : 16,
          toolbarHeight: 64,
          title: Row(
            children: [
              _person != null ? contactIcon(_person!, size: 42) : HexIcon(channelIcon(_group!), size: 44),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(_name, maxLines: 1, overflow: TextOverflow.ellipsis, style: smallTitle(context)),
                    Text(_about(), maxLines: 1, overflow: TextOverflow.ellipsis, style: softText(context, 14)),
                  ],
                ),
              ),
            ],
          ),
          actions: [
            if (_group != null) IconButton(tooltip: 'Notifications: ${alertWords(_group!)}', icon: Icon(alertIcon(_group!)), onPressed: () => alertSheet(context, _group!)),
            IconButton(tooltip: 'More', icon: const Icon(Icons.more_vert), onPressed: () => _person != null ? contactSheet(context, _person!) : channelSheet(context, _group!)),
          ],
        ),
        body: SafeArea(
          top: false,
          child: Column(
            children: [
              if (_group != null)
                ConstrainedBox(
                  constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * .3),
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 6),
                    child: Column(children: [SosOverButton(_group!.id), EmergencyButton(_group!, key: ValueKey(_group!.id))]),
                  ),
                ),
              Expanded(
                child: items.isEmpty
                    ? Center(child: Padding(padding: const EdgeInsets.all(32), child: Text(_person != null ? 'Say hello to $_name.' : 'Nothing here yet.', textAlign: TextAlign.center, style: softText(context, 16))))
                    : ListView.builder(
                        controller: _scroll,
                        reverse: true,
                        padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                        itemCount: items.length,
                        itemBuilder: (context, i) => _bubble(l, items, i),
                      ),
              ),
              _composer(l),
            ],
          ),
        ),
      );
    },
  );

  Widget _bubble(Look l, List<_Item> items, int n) {
    final i = items[n];
    final after = n > 0 ? items[n - 1] : null, before = n + 1 < items.length ? items[n + 1] : null;
    final last = after == null || after.mine != i.mine || after.who != i.who || after.at.difference(i.at).inMinutes > 5 || i.failed;
    final first = before == null || before.mine || before.who != i.who;
    final day = before == null || !DateUtils.isSameDay(before.at, i.at);
    final ink = i.mine ? l.onPineBubble : l.ink;
    final back = i.mine ? l.pineBubble : l.theirBubble;

    Widget inside;
    if (i.voice != null) {
      inside = Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          IconButton.filled(
            style: IconButton.styleFrom(backgroundColor: i.mine ? l.onPineBubble : l.pine, foregroundColor: i.mine ? l.pineBubble : l.onPine),
            tooltip: 'Play',
            icon: const Icon(Icons.play_arrow),
            onPressed: () => unawaited(_link.playRecording(i.voice!)),
          ),
          const SizedBox(width: 10),
          Flexible(child: Text('${i.voice!.emergency ? 'Emergency, ' : ''}${i.voice!.seconds} seconds', style: TextStyle(fontSize: 16.5, color: ink, fontWeight: FontWeight.w600))),
          const SizedBox(width: 6),
        ],
      );
    } else if (i.file != null) {
      inside = Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.insert_drive_file_outlined, color: ink),
          const SizedBox(width: 10),
          Flexible(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(i.file!.name, maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 16.5, color: ink, fontWeight: FontWeight.w600)),
                Text(i.mine ? i.file!.size : '${i.file!.size}. Tap to save', style: TextStyle(fontSize: 14, color: ink.withValues(alpha: .85))),
              ],
            ),
          ),
        ],
      );
    } else {
      inside = LinkedText(i.text, TextStyle(fontSize: 16.5, height: 1.3, color: ink));
    }
    return Column(
      crossAxisAlignment: i.mine ? CrossAxisAlignment.end : CrossAxisAlignment.start,
      children: [
        if (day) Center(child: Padding(padding: const EdgeInsets.symmetric(vertical: 12), child: Text(MaterialLocalizations.of(context).formatMediumDate(i.at), style: softText(context, 13.5).copyWith(fontWeight: FontWeight.w600)))),
        if (!i.mine && _person?.kind != Kind.person && (first || day)) InkWell(borderRadius: BorderRadius.circular(8), onTap: () => _menu(i), child: Padding(padding: const EdgeInsets.fromLTRB(4, 8, 12, 5), child: Text(i.who, style: softText(context, 14).copyWith(fontWeight: FontWeight.w700)))),
        Padding(
          padding: const EdgeInsets.only(bottom: 4),
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width * .8),
            child: Material(
              color: i.voice?.emergency == true && !i.mine ? Theme.of(context).colorScheme.errorContainer : back,
              borderRadius: BorderRadius.only(topLeft: const Radius.circular(16), topRight: const Radius.circular(16), bottomLeft: Radius.circular(i.mine ? 16 : 4), bottomRight: Radius.circular(i.mine ? 4 : 16)),
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                onTap: i.failed && i.voice == null
                    ? () => unawaited(_again(i))
                    : i.file != null
                    ? () => fileSheet(context, i.file!, say)
                    : () => _menu(i),
                onLongPress: () => _menu(i),
                child: Padding(
                  padding: EdgeInsets.symmetric(horizontal: i.voice != null ? 8 : 14, vertical: i.voice != null ? 6 : 10),
                  child: inside,
                ),
              ),
            ),
          ),
        ),
        if (i.message?.reactions.isNotEmpty ?? false)
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 0, 4, 6),
            child: Wrap(spacing: 6, runSpacing: 6, children: [
              for (final e in i.message!.reactions.entries)
                Tooltip(
                  message: e.value.join(', '),
                  triggerMode: TooltipTriggerMode.tap,
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
                    decoration: BoxDecoration(color: l.card, borderRadius: BorderRadius.circular(14), border: Border.all(color: l.line)),
                    child: Text(e.value.length > 1 ? '${e.key} ${e.value.length}' : e.key, style: TextStyle(fontSize: 15, color: l.ink)),
                  ),
                ),
            ]),
          ),
        if (last || i.hops.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
            child: Text(
              [if (i.mine) i.state, if (i.hops.isNotEmpty) i.hops, if (last) MaterialLocalizations.of(context).formatTimeOfDay(TimeOfDay.fromDateTime(i.at), alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context))].join(', '),
              style: softText(context, 13.5).copyWith(color: i.failed ? l.red : null, fontWeight: i.failed ? FontWeight.w600 : null),
            ),
          ),
      ],
    );
  }

  Widget _composer(Look l) {
    if (!_radio.isOn) {
      return Padding(
        padding: const EdgeInsets.all(16),
        child: SizedBox(width: double.infinity, child: FilledButton(onPressed: () => findRadio(context), child: const Text('Connect a radio to send'))),
      );
    }
    final empty = _text.text.trim().isEmpty;
    final voice = _voice;
    final talk = empty || talking || sending;
    final file = _link.sendingFile;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (_answering != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 4, 8, 0),
            child: Row(children: [
              Expanded(child: Text('Replying to $_answering', maxLines: 1, overflow: TextOverflow.ellipsis, style: softText(context))),
              IconButton(tooltip: 'Cancel the reply', icon: const Icon(Icons.close), onPressed: () => setState(() => _answering = null)),
            ]),
          ),
        if (file != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 6),
            child: Row(children: [
              Text('Sending file, ${(file * 100).round()}%', style: softText(context)),
              const SizedBox(width: 12),
              Expanded(child: LinearProgressIndicator(value: file)),
            ]),
          ),
        CheckInBar(_id(_person, _group)),
        ..._publicVoice(l),
        if (empty && !talking && draft == null && _link.written.isNotEmpty && _link.isHopCell)
          SizedBox(
            height: 48,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 16),
              children: [
                for (final r in _link.written)
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: ActionChip(label: Text(r.text), onPressed: () => _text.value = TextEditingValue(text: r.text, selection: TextSelection.collapsed(offset: r.text.length))),
                  ),
              ],
            ),
          ),
        if (draft case final d? when !sending) _draft(l, d) else Padding(
          padding: const EdgeInsets.fromLTRB(16, 6, 16, 12),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              if (voice != null && voice.place != winternetPublic && !talking && !sending)
                SizedBox(width: 46, height: 54, child: IconButton(tooltip: 'Send a photo or file', icon: const Icon(Icons.attach_file), onPressed: file != null ? null : _attach)),
              Expanded(
                child: talking || sending
                    ? Container(
                        height: 54,
                        alignment: Alignment.centerLeft,
                        padding: const EdgeInsets.symmetric(horizontal: 16),
                        decoration: BoxDecoration(color: l.card, borderRadius: BorderRadius.circular(14), border: Border.all(color: l.red, width: 1.5)),
                        child: Text(sending ? 'Sending...' : _mayLive && _live ? 'Live, $seconds of 60 seconds' : 'Recording, $seconds of ${HopCellLink.instance.voiceMost} seconds', style: TextStyle(fontSize: 16.5, fontWeight: FontWeight.w600, color: l.red)),
                      )
                    : TextField(
                        controller: _text,
                        minLines: 1,
                        maxLines: 5,
                        textCapitalization: TextCapitalization.sentences,
                        style: const TextStyle(fontSize: 16.5),
                        decoration: InputDecoration(
                          hintText: 'Message $_name',
                          hintMaxLines: 1,
                          contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 15),
                          suffixIconConstraints: const BoxConstraints(minWidth: 48),
                          suffixIcon: Padding(padding: const EdgeInsets.only(right: 14), child: Text('$_left', textAlign: TextAlign.right, semanticsLabel: '$_left characters left', style: softText(context, 14).copyWith(color: _left < 0 ? l.red : null, fontWeight: FontWeight.w600))),
                        ),
                      ),
              ),
              const SizedBox(width: 10),
              if (talk)
                _mic(l)
              else
                SizedBox.square(
                  dimension: 54,
                  child: IconButton.filled(
                    style: IconButton.styleFrom(foregroundColor: l.onPine, shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14))),
                    tooltip: 'Send',
                    onPressed: _left < 0 || _busy ? null : () => unawaited(_send()),
                    icon: const Icon(Icons.send),
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

/// Text whose web addresses can be tapped. The browser opens them, never the app.
class LinkedText extends StatefulWidget {
  final String text;
  final TextStyle style;
  const LinkedText(this.text, this.style, {super.key});
  @override
  State<LinkedText> createState() => _LinkedTextState();
}

class _LinkedTextState extends State<LinkedText> {
  final _taps = <TapGestureRecognizer>[];

  void _clear() {
    for (final t in _taps) {
      t.dispose();
    }
    _taps.clear();
  }

  @override
  void dispose() {
    _clear();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    _clear();
    final text = widget.text.replaceAllMapped(RegExp(r'@\[([^\]]+)\]'), (m) => '@${m[1]}');
    final parts = <InlineSpan>[];
    var from = 0;
    for (final m in RegExp(r'https?://[^\s<>"]*[^\s<>".,;:!?)\]]').allMatches(text)) {
      final to = Uri.tryParse(m[0]!);
      if (to == null || to.host.isEmpty) continue;
      final tap = TapGestureRecognizer()..onTap = () => unawaited(launchUrl(to, mode: LaunchMode.externalApplication).catchError((Object _) => false));
      _taps.add(tap);
      parts
        ..add(TextSpan(text: text.substring(from, m.start)))
        ..add(TextSpan(text: m[0], recognizer: tap, style: TextStyle(decoration: TextDecoration.underline, decorationColor: widget.style.color)));
      from = m.end;
    }
    parts.add(TextSpan(text: text.substring(from)));
    return Text.rich(TextSpan(children: parts), style: widget.style);
  }
}

extension on Look {
  Color get pineBubble => this == Look.night ? const Color(0xFF1F4D44) : pine;
  Color get theirBubble => this == Look.night ? const Color(0xFF2A2D2C) : const Color(0xFFEEF0EF);
  Color get onPineBubble => this == Look.night ? ink : onPine;
}
