// A repeater, room or sensor far away: sign in, see how it is doing, and send it commands.
import 'dart:async';

import 'package:flutter/material.dart';

import 'contacts.dart';
import 'home.dart';
import 'knob_screens.dart';
import 'knobs.dart' show long;
import 'link.dart';
import 'look.dart';
import 'radio/frames.dart';
import 'radio/saved.dart';
import 'screens.dart';
import 'settings.dart';

final _radio = HopCellLink.instance.radio;

/// Returns whether it worked. The password is not kept.
Future<bool> signIn(BuildContext context, Contact c) async {
  final password = await askText(context, 'Password for ${c.name}', hint: 'Empty for a guest', max: 15, button: 'Sign in', hidden: true);
  if (password == null || !context.mounted) return false;
  say(context, 'Asking ${c.name}...');
  (bool, bool)? answer;
  if (!await attempt(context, () async => answer = await _radio.signIn(c, password)) || !context.mounted) return false;
  say(context, answer == null ? 'No answer. It may be out of range, or the password is wrong.' : !answer!.$1 ? 'It refused that password.' : answer!.$2 ? 'Signed in as admin.' : 'Signed in.');
  return answer?.$1 ?? false;
}

class RemoteScreen extends StatefulWidget {
  final Contact contact;
  const RemoteScreen(this.contact, {super.key});
  @override
  State<RemoteScreen> createState() => _RemoteScreenState();
}

class _RemoteScreenState extends State<RemoteScreen> {
  final _text = TextEditingController();
  NodeStatus? _status;
  bool _asking = false;

  Contact get _c => _radio.contact(widget.contact.id) ?? widget.contact;

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  Future<void> _ask() async {
    setState(() => _asking = true);
    NodeStatus? s;
    final ok = await attempt(context, () async => s = await _radio.askStatus(_c));
    if (!mounted) return;
    setState(() {
      _asking = false;
      _status = s ?? _status;
    });
    if (ok && s == null) say(context, 'No answer. Sign in first, or go closer.');
  }

  Future<void> _send() async {
    final t = _text.text.trim();
    if (t.isEmpty) return;
    _text.clear();
    await attempt(context, () => _radio.command(_c, t));
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: everything(),
    builder: (context, _) {
      final c = _c, s = _status, on = _radio.isOn;
      final lines = _radio.saved.conversations[c.id]?.messages.where((m) => m.command).toList() ?? const <Message>[];
      return Scaffold(
        appBar: AppBar(title: Text(c.name), actions: [IconButton(tooltip: 'More', icon: const Icon(Icons.more_vert), onPressed: () => contactSheet(context, c))]),
        body: SafeArea(
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              Row(children: [
                contactIcon(c),
                const SizedBox(width: 14),
                Expanded(child: Text('${c.kind.words}${c.lastHeard == null ? '' : ', last heard ${shortTime(context, c.lastHeard!)}'}', style: softText(context, 16))),
              ]),
              const SizedBox(height: 16),
              Row(children: [
                Expanded(child: FilledButton(onPressed: on ? () => unawaited(signIn(context, c)) : null, child: Text(_radio.signedIn[c.id] == null ? 'Sign in' : 'Sign in again'))),
                const SizedBox(width: 12),
                Expanded(child: OutlinedButton(onPressed: on && !_asking ? () => unawaited(_ask()) : null, child: Text(_asking ? 'Asking...' : 'Status'))),
              ]),
              if (s != null) ...[
                const SizedBox(height: 16),
                Panel(margin: EdgeInsets.zero, children: [
                  PanelRow(title: 'Battery', about: '${(s.millivolts / 1000).toStringAsFixed(2)} V'),
                  PanelRow(title: 'Running for', about: long(s.uptime)),
                  PanelRow(title: 'Signal of the last packet', about: '${s.rssi} dBm. Background noise: ${s.noise} dBm'),
                  PanelRow(title: 'Packets', about: '${s.received} received, ${s.sent} sent, ${s.waiting} waiting'),
                  PanelRow(title: 'Time on air', about: long(s.airtime)),
                ]),
              ],
              const SizedBox(height: 20),
              Text('Settings', style: smallTitle(context)),
              const SizedBox(height: 4),
              Text(switch (_radio.signedIn[c.id]) { true => 'You are signed in as admin.', false => 'You are signed in, but only admins can change settings.', null => 'Sign in with the admin password first.' }, style: softText(context)),
              const SizedBox(height: 10),
              SectionRows(c),
              const SizedBox(height: 20),
              Text('Command line', style: smallTitle(context)),
              const SizedBox(height: 4),
              Text('For admins. For example: ver, clock, neighbors, advert.', style: softText(context)),
              const SizedBox(height: 10),
              TextField(controller: _text, enabled: on, autocorrect: false, onSubmitted: (_) => unawaited(_send()), decoration: InputDecoration(hintText: 'Command', suffixIcon: IconButton(tooltip: 'Send', icon: const Icon(Icons.send), onPressed: on ? () => unawaited(_send()) : null))),
              const SizedBox(height: 12),
              for (final m in lines.reversed.take(100))
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 3),
                  child: SelectableText('${m.mine ? '> ' : ''}${m.text}${m.state == Sent.failed ? '  (not sent)' : ''}', style: TextStyle(fontFamily: 'monospace', fontSize: 14, fontWeight: m.mine ? FontWeight.w600 : FontWeight.w400)),
                ),
            ],
          ),
        ),
      );
    },
  );
}
