// Notifications: which ones to show, their settings, and keeping the radio connected while the app is closed.
// The other half is Notices.kt.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'box_screens.dart';
import 'boxes.dart';
import 'channels.dart';
import 'chat.dart';
import 'home.dart';
import 'link.dart';
import 'look.dart';
import 'map_things.dart';
import 'networks.dart';
import 'radio/frames.dart';
import 'radio/radio.dart';
import 'safety.dart';

final _link = HopCellLink.instance;
final _radio = _link.radio;
const _phone = MethodChannel('hopcell/notices');

Future<T?> _call<T>(String what, [Object? about]) async {
  try {
    return await _phone.invokeMethod<T>(what, about);
  } catch (e) {
    _link.event('Notification: ${e.runtimeType}');
    return null;
  }
}

/// Whether a text says @name, or @[name] as answers do.
bool mentions(String text, String name) {
  if (name.isEmpty) return false;
  const letter = r'[\p{L}\p{N}_]';
  final n = RegExp.escape(name);
  return RegExp('(?<!$letter)@(\\[$n\\]|$n(?!$letter))', caseSensitive: false, unicode: true).hasMatch(text);
}

/// The emergency button's message: the app's own, or the one a HopCell radio sends.
bool isSos(String text) => RegExp(r'^(\*\*\* )?(SOS|EMERGENCY)\. ').hasMatch(text);

/// Whether a new message makes a notification. An SOS has its own switch in each channel.
bool wanted(String id, String text) {
  if (!_radio.choice('notify')) return false;
  if (!_radio.channels.any((c) => c.id == id)) return _radio.choice('notifyPeople');
  if (isSos(text) && _radio.sosRings(id)) return true;
  if (!_radio.choice('notifyChannels')) return false;
  return switch (_radio.alerts(id)) { Alerts.all => true, Alerts.mentions => mentions(text, _radio.myName), Alerts.muted => false };
}

abstract final class Notices {
  static String? _staying; // why the app keeps running while it is closed
  static final List<String> _new = []; // contacts heard since the app was last on screen

  static void start() {
    _phone.setMethodCallHandler((c) async {
      if (c.method == 'open') open(c.arguments as String);
      if (c.method == 'act') await act((c.arguments as Map).cast<String, String?>());
    });
    _radio.onMessage = (id, who, text) {
      if (!wanted(id, text)) return;
      final group = _group(id), person = _radio.contact(id);
      final where = group != null ? channelName(group) : person?.name ?? who;
      unawaited(_call<void>('show', {
        'where': id, 'title': where, 'text': where == who || who.isEmpty ? inWords(text) : '$who: ${inWords(text)}',
        'kind': isSos(text) && _radio.sosRings(id) ? 'sos' : group != null ? 'channel_messages' : 'messages', 'reply': group != null || person != null,
      }));
    };
    _radio.onRead = (id) => unawaited(_call<void>('clear', id));
    _radio.onNew = (c) {
      if (!_radio.choice('notify') || !_radio.choice('notifyNew')) return;
      _new.add(c.name.isEmpty ? 'No name' : c.name);
      unawaited(_call<void>('show', {'where': 'new', 'title': _new.length == 1 ? 'New on the network' : '${_new.length} new on the network', 'text': _new.reversed.take(8).join(', '), 'kind': 'adverts'}));
    };
    _radio.onLowBattery = (percent) {
      if (_radio.choice('notify')) unawaited(_call<void>('show', {'where': 'battery', 'title': 'Radio battery low', 'text': '${_radio.myName} is at about $percent%.', 'kind': 'low_battery'}));
    };
    MapThings.instance.onArea = (title, text) {
      if (_radio.choice('notify')) unawaited(_call<void>('show', {'where': 'map', 'title': title, 'text': text, 'kind': 'messages'}));
    };
    Boxes.instance.onAlert = (id, name, text) {
      if (_radio.choice('notify')) unawaited(_call<void>('show', {'where': 'box', 'title': name, 'text': text, 'kind': 'messages'}));
    };
    Networks.instance.onNews = (text) {
      if (_radio.choice('notify')) unawaited(_call<void>('show', {'where': 'net', 'title': 'Networks', 'text': text, 'kind': 'messages'}));
    };
    CheckIns.instance.onNews = (id, title, text, {required alarm}) {
      if (alarm || _radio.choice('notify')) unawaited(_call<void>('show', {'where': id, 'title': title, 'text': text, 'kind': alarm ? 'sos' : 'messages'}));
    };
    _radio.addListener(_stay);
    Trails.instance.addListener(_stay);
  }

  static void _stay() {
    final radio = _radio.isOn || (_staying != null && _staying != _trail && _radio.saved.app['stay'] != true);
    final why = radio ? 'Keeping ${_radio.last?.name ?? _radio.myName} connected' : Trails.instance.now != null ? _trail : null;
    if (why == _staying) return;
    _staying = why;
    unawaited(_call<void>('stay', why));
  }

  static const _trail = 'Recording your trail';

  static Channel? _group(String id) => _radio.channels.where((c) => c.id == id).firstOrNull;

  /// The app was started by pressing a notification.
  static Future<void> first() async {
    final id = await _call<String>('opened');
    if (id != null) open(id);
  }

  static void seen() => _new.clear();

  static void open(String id) {
    if (id == 'new') return showTab(0);
    if (id == 'battery') return showTab(4);
    if (id == 'map') return showTab(2);
    if (id == 'net') {
      showTab(4);
      return unawaited(pages.currentState?.push(MaterialPageRoute<void>(builder: (_) => const NetworksScreen())));
    }
    if (id == 'box') {
      showTab(4);
      return unawaited(pages.currentState?.push(MaterialPageRoute<void>(builder: (_) => const BoxesScreen())));
    }
    final person = _radio.contact(id), group = _group(id);
    if ((person == null && group == null) || _radio.open == id) return;
    showTab(group != null ? 1 : 0);
    unawaited(pages.currentState?.push(MaterialPageRoute<void>(builder: (_) => ConversationScreen(person: person, group: group))));
  }

  /// A button on a notification: answer, mark as read, or mute the channel.
  static Future<void> act(Map<String, String?> what) async {
    final id = what['where']!, person = _radio.contact(id), group = _group(id);
    if (what['do'] == 'mute') _radio.setAlerts(id, Alerts.muted);
    if (what['do'] == 'reply') {
      final text = (what['text'] ?? '').trim();
      final most = group == null || ofHopCell(group) ? MeshRadio.maxText : mostOverLora;
      String? wrong;
      if (person == null && group == null) wrong = 'It is not on the connected radio.';
      if (bytesOf(text) > most) wrong = 'It is too long. Send it from the app in parts.';
      if (!_radio.isOn) wrong = 'No radio is connected.';
      if (text.isNotEmpty && wrong == null) {
        try {
          person != null ? await _radio.write(person, text) : await _radio.writeTo(group!, text);
        } catch (_) {
          wrong = 'Check the connection to your radio.';
        }
      }
      if (wrong != null) return _call<void>('show', {'where': id, 'title': 'Answer not sent', 'text': '$wrong You wrote: $text', 'kind': 'messages'});
    }
    _radio.read(id);
    await _call<void>('clear', id);
  }
}

// --- Settings ---

const _ways = {
  Alerts.all: (Icons.notifications_outlined, 'All messages'),
  Alerts.mentions: (Icons.alternate_email, 'Only when someone mentions you'),
  Alerts.muted: (Icons.notifications_off_outlined, 'Muted'),
};
IconData alertIcon(Channel c) => _ways[_radio.alerts(c.id)]!.$1;
String alertWords(Channel c) => _ways[_radio.alerts(c.id)]!.$2;

/// Choose what one channel tells you about.
void alertSheet(BuildContext context, Channel c) => unawaited(showModalBottomSheet<void>(
  context: context,
  showDragHandle: true,
  isScrollControlled: true,
  builder: (sheet) => SafeArea(
    child: SingleChildScrollView(child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(padding: const EdgeInsets.fromLTRB(24, 0, 24, 8), child: Text('Notifications from ${channelName(c)}', textAlign: TextAlign.center, style: smallTitle(sheet))),
        for (final e in _ways.entries)
          ListTile(
            leading: Icon(e.value.$1),
            title: Text(e.value.$2),
            selected: _radio.alerts(c.id) == e.key,
            trailing: _radio.alerts(c.id) == e.key ? const Icon(Icons.check) : null,
            onTap: () {
              Navigator.pop(sheet);
              _radio.setAlerts(c.id, e.key);
            },
          ),
        const Divider(),
        ListenableBuilder(
          listenable: _radio,
          builder: (context, _) => SwitchListTile(
            secondary: const Icon(Icons.sos),
            title: const Text('SOS alarm'),
            subtitle: Text(_radio.sosRings(c.id) ? 'An SOS here rings like an alarm, even if the channel is muted' : 'An SOS here is treated like any other message'),
            value: _radio.sosRings(c.id),
            onChanged: (v) => _radio.setSos(c.id, v),
          ),
        ),
      ],
    )),
  ),
));

String noticesInWords() {
  if (!_radio.choice('notify')) return 'Off';
  final quiet = _radio.channels.where((c) => _radio.alerts(c.id) == Alerts.muted).length;
  return quiet == 0 ? 'On' : 'On, $quiet ${quiet == 1 ? 'channel' : 'channels'} muted';
}

class NoticesScreen extends StatefulWidget {
  const NoticesScreen({super.key});
  @override
  State<NoticesScreen> createState() => _NoticesScreenState();
}

class _NoticesScreenState extends State<NoticesScreen> {
  bool _blocked = false; // by Android
  late final AppLifecycleListener _life;

  @override
  void initState() {
    super.initState();
    _life = AppLifecycleListener(onResume: () => unawaited(_look()));
    unawaited(_look());
  }

  @override
  void dispose() {
    _life.dispose();
    super.dispose();
  }

  Future<void> _look([String how = 'allowed']) async {
    final ok = await _call<bool>(how) ?? true;
    if (mounted) setState(() => _blocked = !ok);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: everything(),
    builder: (context, _) {
      final l = Look.of(context);
      final on = _radio.choice('notify');
      Widget choice(IconData i, String name, String title, String about, {bool all = false}) => SwitchListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 16),
        secondary: Icon(i, color: all || on ? l.ink : l.soft),
        title: Text(title, style: rowTitle(context)),
        subtitle: Text(about, style: softText(context)),
        value: _radio.choice(name) && (all || on),
        onChanged: !all && !on
            ? null
            : (v) {
                _radio.choose(name, v);
                if (all && v) unawaited(_look('allow'));
              },
      );
      return Scaffold(
        appBar: AppBar(title: const Text('Notifications')),
        body: SafeArea(
          child: ListView(
            padding: const EdgeInsets.only(top: 8, bottom: 24),
            children: [
              if (_blocked && on)
                Panel(margin: const EdgeInsets.fromLTRB(16, 0, 16, 14), children: [
                  PanelRow(
                    leading: Icon(Icons.notifications_off_outlined, color: l.red),
                    title: 'Android blocks them',
                    about: 'Tap to allow notifications for HopCell.',
                    trailing: Icon(Icons.chevron_right, color: l.soft),
                    onTap: () => unawaited(_call<void>('settings')),
                  ),
                ]),
              Panel(children: [
                choice(Icons.notifications_outlined, 'notify', 'Notifications', 'All of the ones below', all: true),
                choice(Icons.person_outline, 'notifyPeople', 'Messages', 'When someone writes to you'),
                choice(Icons.forum_outlined, 'notifyChannels', 'Channel messages', 'When someone writes in a channel'),
                choice(Icons.person_add_alt, 'notifyNew', 'New contacts', 'When your radio hears someone new'),
              ]),
              if (_radio.channels.isNotEmpty) ...[
                Padding(padding: const EdgeInsets.fromLTRB(20, 20, 20, 8), child: Text('For each channel', style: smallTitle(context))),
                Panel(children: [
                  for (final c in _radio.channels)
                    PanelRow(
                      leading: Icon(alertIcon(c), color: on && _radio.choice('notifyChannels') ? l.ink : l.soft),
                      title: channelName(c),
                      about: '${alertWords(c)}${_radio.sosRings(c.id) ? '' : '. SOS alarm off'}',
                      trailing: Icon(Icons.chevron_right, color: l.soft),
                      onTap: () => alertSheet(context, c),
                    ),
                ]),
              ],
            ],
          ),
        ),
      );
    },
  );
}
