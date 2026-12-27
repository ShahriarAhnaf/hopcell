// One conversation: text, voice messages and ready-made messages in one place.
import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../connector/meshcore_connector.dart';
import '../connector/meshcore_protocol.dart';
import '../helpers/link_handler.dart';
import '../helpers/marker_message.dart';
import '../models/channel.dart';
import '../models/channel_message.dart';
import '../models/contact.dart';
import '../models/message.dart';
import '../screens/channel_chat_screen.dart';
import '../screens/chat_screen.dart';
import '../screens/map_screen.dart';
import '../widgets/connect_sheet.dart';
import 'files.dart';
import 'home.dart';
import 'link.dart';
import 'look.dart';
import 'voice.dart';

final _link = HopCellLink.instance;
MeshCoreConnector get _radio => _link.connector;

/// A text or a recording, from either kind of conversation.
class _Item {
  final DateTime at;
  final bool mine;
  final String who, text;
  final Message? direct;
  final ChannelMessage? group;
  final Recording? voice;
  final SmallFile? file;
  _Item(this.at, this.mine, this.who, this.text, {this.direct, this.group, this.voice, this.file});

  bool get isText => voice == null && file == null;

  bool get failed => direct?.status == MessageStatus.failed || group?.status == ChannelMessageStatus.failed || (voice != null && voice!.mine && voice!.state == 4) || (file != null && file!.mine && file!.state == 4);

  String get state {
    if (voice != null) return const ['Sent', 'Waiting to be delivered', 'Delivered', 'Played', 'Not delivered'][voice!.state.clamp(0, 4)];
    if (file != null) return const ['Sent', 'Waiting to be delivered', 'Delivered', 'Delivered', 'Not delivered. Tap to send again', 'Sending'][file!.state.clamp(0, 5)];
    if (direct != null) {
      return switch (direct!.status) {
        MessageStatus.pending => 'Sending',
        MessageStatus.sent => 'Sent, not delivered yet',
        MessageStatus.delivered => 'Delivered',
        MessageStatus.failed => 'Not delivered. Tap to send again',
      };
    }
    return switch (group!.status) {
      ChannelMessageStatus.pending => 'Sending',
      ChannelMessageStatus.sent => group!.repeatCount > 0 ? 'Sent, repeated ${group!.repeatCount} times' : 'Sent',
      ChannelMessageStatus.failed => 'Not sent. Tap to send again',
    };
  }

  Map<String, List<String?>> get reactions => direct?.reactions ?? group?.reactions ?? const {};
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
  ChannelMessage? _answering;
  bool _loading = false, _end = false, _busy = false;

  Contact? get _person => widget.person == null ? null : _radio.getContactByPubKeyHex(widget.person!.publicKeyHex) ?? widget.person;
  Channel? get _group {
    final g = widget.group;
    if (g == null) return null;
    return _radio.channels.where((c) => c.index == g.index && c.pskHex == g.pskHex).firstOrNull ?? g;
  }

  String get _name => _person?.name ?? groupName(_group!);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _text.addListener(() => setState(() {}));
    _scroll.addListener(() {
      if (_scroll.position.extentAfter < 300) unawaited(_older());
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _here(true);
    });
  }

  /// While this is on screen, its messages count as read and make no notification.
  void _here(bool yes) {
    if (widget.person != null) {
      if (yes || _radio.activeContactKey == widget.person!.publicKeyHex) _radio.setActiveContact(yes ? widget.person!.publicKeyHex : null);
    } else if (yes || _radio.activeChannelIndex == widget.group!.index) {
      _radio.setActiveChannel(yes ? widget.group!.index : null);
    }
  }

  /// Files in an open conversation count as seen.
  void _see() {
    final place = widget.person != null ? 255 : widget.group!.index, who = widget.person?.publicKeyHex;
    if (_link.unseenFiles(place, who) == 0 || WidgetsBinding.instance.lifecycleState == AppLifecycleState.paused) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _link.seeFiles(place, who);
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

  Future<void> _older() async {
    if (_loading || _end) return;
    _loading = true;
    try {
      final more = widget.person != null ? (await _radio.loadOlderMessages(widget.person!.publicKeyHex)).length : (await _radio.loadOlderChannelMessages(widget.group!.index)).length;
      _end = more == 0;
    } finally {
      _loading = false;
    }
  }

  List<_Item> _items() {
    final p = _person, g = _group;
    return [
      if (p != null)
        for (final m in _radio.getMessages(p))
          if (!m.isCli) _Item(m.receivedAt, m.isOutgoing, p.name, m.text, direct: m),
      if (g != null)
        for (final m in _radio.getChannelMessages(g))
          if (!m.isFiltered) _Item(m.receivedAt, m.isOutgoing, m.senderName, m.text, group: m),
      for (final r in _link.recordings)
        if (r.complete && (p != null ? r.place == 255 && keyHex(r.from) == p.publicKeyHex.toLowerCase() : r.place == g!.index && r.place >= winternetPublic))
          _Item(r.sent, r.mine, r.mine ? 'You' : _link.nameOf(r.from), '', voice: r),
      if (p != null || g!.index >= winternetPublic)
        for (final f in _link.filesIn(p != null ? 255 : g!.index, p?.publicKeyHex)) _Item(f.sent, f.mine, f.mine ? 'You' : _link.nameOf(f.from), '', file: f),
    ]..sort((a, b) => a.at.compareTo(b.at));
  }

  int get _most {
    final n = _person != null ? maxContactMessageBytes() : maxChannelMessageBytes(_radio.selfName);
    return _link.isHopCell && n > 133 ? 133 : n;
  }

  int get _left => _most - utf8.encode(_text.text.trim()).length - (_answering == null ? 0 : utf8.encode('@[${_answering!.senderName}] ').length);

  Future<void> _send() async {
    final t = _text.text.trim();
    if (t.isEmpty || _left < 0 || _busy || !_radio.isConnected) return;
    final to = _answering;
    setState(() {
      _busy = true;
      _answering = null;
    });
    _text.clear();
    try {
      if (_person != null) {
        await _radio.sendMessage(_person!, t);
      } else {
        await _radio.sendChannelMessage(_group!, to == null ? t : '@[${to.senderName}] $t', replyTo: to);
      }
    } catch (_) {
      if (mounted && _text.text.isEmpty) _text.text = t;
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
            item(Icons.insert_drive_file_outlined, 'File', 'Up to 100 KB', false),
          ],
        ),
      );
    },
  ));

  Future<void> _again(_Item i) async {
    if (!_radio.isConnected) return say('Connect your radio first.');
    if (i.file != null) {
      final f = i.file!;
      final wrong = await _link.sendFile(f.place, f.place == 255 ? f.from : null, f.name, f.content);
      if (wrong != null) return say(wrong);
      return _link.deleteFile(f);
    }
    if (i.direct != null) await _radio.resendMessage(_person!, i.direct!);
    if (i.group != null) await _radio.resendChannelMessage(_group!, i.group!);
  }

  VoiceTo? get _voice {
    for (final v in voicePlaces()) {
      if (_person != null ? v.key != null && keyHex(v.key!) == _person!.publicKeyHex.toLowerCase() : v.key == null && v.place == _group!.index) return VoiceTo(v.place, v.key, _name);
    }
    return null;
  }

  void _classic() {
    final Widget w = _person != null ? ChatScreen(contact: _person!) : ChannelChatScreen(channel: _group!);
    unawaited(Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => w)).then((_) {
      if (mounted) _here(true);
    }));
  }

  void _menu(_Item i) => unawaited(showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    builder: (sheet) {
      Widget item(IconData icon, String t, VoidCallback f) => ListTile(
        leading: Icon(icon),
        title: Text(t),
        onTap: () {
          Navigator.pop(sheet);
          f();
        },
      );
      return SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (i.group != null && !i.mine) item(Icons.reply, 'Reply to ${i.who}', () => setState(() => _answering = i.group)),
            if (i.file != null) item(Icons.download_outlined, 'Save or share', () => fileSheet(context, i.file!, say)),
            if (i.isText) item(Icons.copy, 'Copy', () => unawaited(Clipboard.setData(ClipboardData(text: i.text)))),
            if (i.isText && i.mine) item(Icons.refresh, 'Send again', () => unawaited(_again(i))),
            if (i.isText) item(Icons.add_reaction_outlined, 'React, or see its route', _classic),
            item(Icons.delete_outline, 'Delete from this phone', () {
              if (i.voice != null) unawaited(_link.deleteRecording(i.voice!));
              if (i.file != null) unawaited(_link.deleteFile(i.file!));
              if (i.direct != null) unawaited(_radio.deleteMessage(i.direct!));
              if (i.group != null) unawaited(_radio.deleteChannelMessage(i.group!));
            }),
          ],
        ),
      );
    },
  ));

  String _about() {
    final p = _person, g = _group;
    if (p != null) {
      final here = _link.people[p.publicKeyHex.toLowerCase()];
      if (here != null) return here.$1 ? 'In range of your tower' : 'Not in range of your tower';
      return 'Last heard ${shortTime(context, p.lastHeard)}';
    }
    if (g!.index == winternetPublic || g.isPublicChannel) return 'Everyone can read this';
    return g.isHashtagChannel ? 'Anyone who knows the name can read this' : 'Only members can read this';
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([_link, _radio]),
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
              _person != null ? PersonIcon(_name, size: 42) : HexIcon(_group!.isPublicChannel || _group!.index == winternetPublic ? Icons.cell_tower : _group!.isHashtagChannel ? Icons.tag : Icons.lock_outline, size: 44),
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
            PopupMenuButton<int>(
              tooltip: 'More',
              onSelected: (_) => _classic(),
              itemBuilder: (_) => const [PopupMenuItem(value: 0, child: Text('Pictures, search and more'))],
            ),
          ],
        ),
        body: SafeArea(
          top: false,
          child: Column(
            children: [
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
    final back = i.mine ? l.pineBubble : l.card;
    final place = i.isText ? parseMarkerText(i.text) : null;
    final words = inWords(i.text);
    final coded = i.isText && place == null && words != i.text.replaceAll('\n', ' ');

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
    } else if (place != null || coded) {
      inside = InkWell(
        onTap: coded ? _classic : () => unawaited(Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => MapScreen(highlightPosition: place!.position, highlightLabel: place.label)))),
        child: Row(mainAxisSize: MainAxisSize.min, children: [Icon(coded ? Icons.open_in_new : Icons.place_outlined, size: 20, color: ink), const SizedBox(width: 8), Flexible(child: Text(words, style: TextStyle(fontSize: 16.5, color: ink, decoration: TextDecoration.underline, decorationColor: ink)))]),
      );
    } else {
      inside = LinkHandler.buildLinkifyText(context: context, text: i.text, style: TextStyle(fontSize: 16.5, height: 1.3, color: ink), linkStyle: TextStyle(fontSize: 16.5, height: 1.3, color: ink, decoration: TextDecoration.underline, decorationColor: ink), backgroundColor: back, selectable: false);
    }
    final quote = i.group?.replyToText;
    return Column(
      crossAxisAlignment: i.mine ? CrossAxisAlignment.end : CrossAxisAlignment.start,
      children: [
        if (day) Center(child: Padding(padding: const EdgeInsets.symmetric(vertical: 12), child: Text(MaterialLocalizations.of(context).formatMediumDate(i.at), style: softText(context, 13.5).copyWith(fontWeight: FontWeight.w600)))),
        if (!i.mine && _group != null && (first || day)) Padding(padding: const EdgeInsets.fromLTRB(4, 8, 4, 3), child: Text(i.who, style: softText(context, 14).copyWith(fontWeight: FontWeight.w700))),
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
                    : null,
                onLongPress: () => _menu(i),
                child: Padding(
                  padding: EdgeInsets.symmetric(horizontal: i.voice != null ? 8 : 14, vertical: i.voice != null ? 6 : 10),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (quote != null && quote.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 6),
                          child: Text('${i.group!.replyToSenderName ?? ''}: ${inWords(quote)}', maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 14, fontStyle: FontStyle.italic, color: ink.withValues(alpha: .85))),
                        ),
                      inside,
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
        if (i.reactions.isNotEmpty) Padding(padding: const EdgeInsets.only(bottom: 4, left: 4, right: 4), child: Text(i.reactions.entries.map((e) => e.value.length > 1 ? '${e.key} ${e.value.length}' : e.key).join('  '), style: const TextStyle(fontSize: 15))),
        if (last)
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
            child: Text(
              '${i.mine ? '${i.state}, ' : ''}${MaterialLocalizations.of(context).formatTimeOfDay(TimeOfDay.fromDateTime(i.at), alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context))}',
              style: softText(context, 13.5).copyWith(color: i.failed ? l.red : null, fontWeight: i.failed ? FontWeight.w600 : null),
            ),
          ),
      ],
    );
  }

  Widget _composer(Look l) {
    if (!_radio.isConnected) {
      return Padding(
        padding: const EdgeInsets.all(16),
        child: SizedBox(width: double.infinity, child: FilledButton(onPressed: () => unawaited(showConnectSheet(context)), child: const Text('Connect a radio to send'))),
      );
    }
    final empty = _text.text.trim().isEmpty;
    final voice = _voice;
    final talk = empty && voice != null || talking || sending;
    final file = _link.sendingFile;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (_answering != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 4, 8, 0),
            child: Row(children: [
              Expanded(child: Text('Replying to ${_answering!.senderName}: ${inWords(_answering!.text)}', maxLines: 1, overflow: TextOverflow.ellipsis, style: softText(context))),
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
        if (empty && !talking && _link.ready.isNotEmpty && _link.isHopCell)
          SizedBox(
            height: 48,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 16),
              children: [
                for (final r in _link.ready)
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: ActionChip(label: Text(r.text), onPressed: () => _text.value = TextEditingValue(text: r.text, selection: TextSelection.collapsed(offset: r.text.length))),
                  ),
              ],
            ),
          ),
        Padding(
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
                        child: Text(sending ? 'Sending...' : 'Recording, $seconds of 30 seconds', style: TextStyle(fontSize: 16.5, fontWeight: FontWeight.w600, color: l.red)),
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
              if (talk && voice != null)
                Semantics(
                  button: true,
                  label: 'Hold to talk to $_name',
                  child: Listener(
                    onPointerDown: sending ? null : (_) => unawaited(holdStart(voice)),
                    onPointerUp: (_) => unawaited(holdEnd(voice)),
                    onPointerCancel: (_) => unawaited(holdEnd(voice)),
                    child: Container(width: 54, height: 54, decoration: BoxDecoration(color: talking ? l.red : l.pine, borderRadius: BorderRadius.circular(14)), child: Icon(Icons.mic, color: talking ? l.card : l.onPine)),
                  ),
                )
              else
                SizedBox.square(
                  dimension: 54,
                  child: IconButton.filled(
                    style: IconButton.styleFrom(foregroundColor: l.onPine, shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14))),
                    tooltip: 'Send',
                    onPressed: empty || _left < 0 || _busy ? null : () => unawaited(_send()),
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

extension on Look {
  Color get pineBubble => this == Look.night ? const Color(0xFF1F4D44) : pine;
  Color get onPineBubble => this == Look.night ? ink : onPine;
}
