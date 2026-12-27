// Brings over what versions up to 1.0.1 kept on the phone: messages, unread counts and notification choices.
// They used Android's settings file and a small database (Old.kt reads both). Nothing there is changed or deleted.
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'radio/frames.dart';
import 'radio/radio.dart';
import 'radio/saved.dart';

typedef AskPhone = Future<Object?> Function(String what, [Object? about]);

Future<Object?> _phone(String what, [Object? about]) => const MethodChannel('hopcell/old').invokeMethod<Object?>(what, about);

/// Once for each phone. If it fails halfway it runs again at the next start, and nothing is there twice.
Future<void> bringOld(MeshRadio radio, {AskPhone ask = _phone}) async {
  final app = radio.saved.app;
  if (app['old'] == true) return;
  try {
    final kept = (await ask('settings') as Map? ?? const {}).cast<String, String>();
    final old = _Old(kept);
    old.choices(radio);
    final all = <String, List<String>>{
      for (final e in kept.entries)
        if (_place(e.key, old) != null) e.key: [for (final m in _json(e.value) as List? ?? const []) jsonEncode(m)],
    };
    for (final k in (await ask('keys') as List? ?? const []).cast<String>()) {
      if (_place(k, old) != null) all[k] = [...?all[k], ...(await ask('entries', k) as List).cast<String>()];
    }
    var n = 0;
    for (final e in all.entries) {
      n += old.messages(radio, _place(e.key, old)!, e.value);
    }
    if (n > 0) radio.onEvent?.call('Brought over $n messages from the older app');
    radio.choose('old', true);
  } catch (e) {
    radio.onEvent?.call('Older messages not read: ${e.runtimeType}');
  }
}

Object? _json(String? s) {
  try {
    return s == null ? null : jsonDecode(s);
  } on FormatException {
    return null;
  }
}

/// The conversation that one of their lists belongs to. Null: not messages, or a channel whose secret is gone.
String? _place(String key, _Old old) {
  final person = RegExp(r'^messages_[0-9a-f]{10}([0-9a-f]{64})$', caseSensitive: false).firstMatch(key);
  if (person != null) return person[1]!.toLowerCase();
  final channel = RegExp(r'^channel_messages_[0-9a-f]{10}_([0-9a-f]{16})$', caseSensitive: false).firstMatch(key);
  return channel == null ? null : old._channels[channel[1]!.toLowerCase()];
}

class _Old {
  final Map<String, String> _kept;
  final Map<String, String> _names = {}; // people, by key
  final Map<String, String> _channels = {}; // their id for a channel: ours
  final Map<String, Set<String>> _called = {}; // a channel's name: our ids
  final Map<String, int> _unread = {};

  _Old(this._kept) {
    for (final x in _lists(RegExp(r'^(contacts|discovered_contacts)[0-9a-f]{0,10}$'))) {
      if (x['publicKey'] case final String k) _names[hex(base64Decode(k))] = x['name'] as String? ?? '';
    }
    for (final x in _lists(RegExp(r'^channels[0-9a-f]{0,10}$'))) {
      if (x['psk'] case final String k) _channel(base64Decode(k), x['name'] as String? ?? '', x['index'] as int? ?? 0, x['unreadCount'] as int? ?? 0);
    }
    for (final k in _kept.keys.where((k) => k.startsWith('contact_unread_count'))) {
      if (_json(_kept[k]) case final Map<String, dynamic> m) {
        for (final e in m.entries) {
          if (e.value case final int n) _unread[e.key.toLowerCase()] = n;
        }
      }
    }
  }

  Iterable<Map<String, dynamic>> _lists(RegExp name) => _kept.keys.where(name.hasMatch).expand((k) => (_json(_kept[k]) as List? ?? const []).whereType<Map<String, dynamic>>());

  void _channel(Uint8List secret, String name, int number, int unread) {
    if (secret.every((b) => b == 0)) return;
    final id = Channel(number, name, secret).id;
    _channels[hex(sha256.convert([...utf8.encode('meshcore-channel:'), ...secret]).bytes.sublist(0, 8))] = id;
    (_called[name.isEmpty ? 'Channel $number' : name] ??= {}).add(id);
    if (unread > 0) _unread[id] = unread;
  }

  /// What was chosen in the new app since then stays.
  void choices(MeshRadio radio) {
    for (final c in radio.channels) {
      _channel(c.secret, c.name, c.number, 0);
    }
    for (final c in radio.contacts) {
      _names.putIfAbsent(c.id, () => c.name);
    }
    final app = radio.saved.app;
    app['met'] = {...(app['met'] as List? ?? const []).cast<String>(), ..._names.keys}.toList();
    final s = _json(_kept['app_settings']);
    if (s is! Map<String, dynamic>) return;
    for (final (theirs, ours) in [('notifications_enabled', 'notify'), ('notify_on_new_message', 'notifyPeople'), ('notify_on_new_channel_message', 'notifyChannels'), ('notify_on_new_advert', 'notifyNew')]) {
      if (s[theirs] case final bool v) app.putIfAbsent(ours, () => v);
    }
    final modes = <String, Object?>{
      for (final n in s['muted_channels'] as List? ?? const []) '$n': 'muted',
      ...?s['channel_notification_modes'] as Map<String, dynamic>?,
    };
    for (final e in modes.entries) {
      final how = switch (e.value) { 'muted' => Alerts.muted, 'mentionsOnly' => Alerts.mentions, _ => Alerts.all };
      for (final id in _called[e.key] ?? const <String>{}) {
        if (radio.alerts(id) == Alerts.all) radio.setAlerts(id, how);
      }
    }
  }

  int messages(MeshRadio radio, String id, List<String> entries) {
    final here = radio.saved.of(id), first = here.messages.isEmpty;
    String mark(Message m) => '${m.mine}|${m.stamp}|${m.text}';
    final there = here.messages.map(mark).toSet();
    var n = 0;
    for (final e in entries) {
      final Message m;
      try {
        final j = jsonDecode(e) as Map<String, dynamic>;
        if (j['filterReason'] != null) continue; // it was hidden as spam
        m = _message(j, id, radio.myName);
      } catch (_) {
        continue; // one damaged message doesn't lose the others
      }
      if (!there.add(mark(m))) continue;
      here.messages.add(m);
      n++;
    }
    if (n == 0) return 0;
    mergeSort(here.messages, compare: (a, b) => a.at.compareTo(b.at));
    if (first) here.unread = _unread[id] ?? 0;
    radio.foldReactions(id);
    radio.saved.changed(id);
    return n;
  }

  Message _message(Map<String, dynamic> j, String id, String me) {
    final mine = j['isOutgoing'] == true, channel = id.startsWith('c') && id.length == 33;
    final sent = j['timestamp'] as int, state = j['status'] as int? ?? 0;
    var text = j['text'] as String;
    var who = channel ? j['senderName'] as String? ?? '' : mine ? me : _names[id] ?? 'Someone';
    if (channel && (j['replyToSenderName'] as String? ?? '').isNotEmpty) text = '@[${j['replyToSenderName']}] $text';
    final author = j['fourByteRoomContactKey'] as String? ?? '';
    if (!channel && !mine && author.isNotEmpty) {
      final start = hex(base64Decode(author)); // a room says who wrote it
      if (start.contains(RegExp('[1-9a-f]'))) who = _names.entries.where((e) => e.key.startsWith(start)).firstOrNull?.value ?? 'Someone';
    }
    final reactions = <String, List<String>>{
      for (final e in (j['reactions'] as Map<String, dynamic>? ?? const {}).entries)
        e.key: e.value is List ? [for (final n in e.value as List) n as String? ?? (mine && _names.containsKey(id) ? _names[id]! : 'Someone')] : List.filled(e.value as int, 'Someone', growable: true),
    };
    return Message(
      reactions: reactions, mine: mine, who: who, text: text, command: j['isCli'] == true,
      at: DateTime.fromMillisecondsSinceEpoch(j['receivedAt'] as int? ?? sent), stamp: sent ~/ 1000,
      state: !mine ? Sent.no : channel ? (state == 1 ? Sent.sent : Sent.failed) : const [Sent.failed, Sent.sent, Sent.delivered, Sent.failed][state.clamp(0, 3)],
    );
  }
}
