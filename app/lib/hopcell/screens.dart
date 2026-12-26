import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:package_info_plus/package_info_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import 'link.dart';

final _link = HopCellLink.instance;
const _repo = 'bclml/hopcell';

void openHopCell(BuildContext context) => _go(context, const HopCellHome());
void _go(BuildContext c, Widget w) => Navigator.of(c).push(MaterialPageRoute<void>(builder: (_) => w));
void _say(BuildContext c, String s) {
  if (c.mounted) ScaffoldMessenger.of(c).showSnackBar(SnackBar(content: Text(s)));
}

/// Rebuilds when anything about the radio changes.
class _Live extends StatelessWidget {
  final String title;
  final List<Widget> Function(BuildContext context) children;
  final List<Widget>? actions;
  const _Live({required this.title, required this.children, this.actions});
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _link,
    builder: (context, _) => Scaffold(
      appBar: AppBar(title: Text(title), actions: actions),
      body: SafeArea(child: ListView(padding: const EdgeInsets.fromLTRB(16, 12, 16, 96), children: children(context))),
    ),
  );
}

Widget _note(BuildContext c, String s) => Padding(
  padding: const EdgeInsets.symmetric(vertical: 8),
  child: Text(s, style: Theme.of(c).textTheme.bodyMedium?.copyWith(color: Theme.of(c).colorScheme.onSurfaceVariant)),
);
Widget _head(BuildContext c, String s) => Padding(
  padding: const EdgeInsets.only(top: 20, bottom: 4),
  child: Text(s, style: Theme.of(c).textTheme.titleMedium),
);

Future<String?> _askText(BuildContext context, String title, {String start = '', String? hint, int? max}) {
  final c = TextEditingController(text: start);
  return showDialog<String>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(title),
      content: TextField(controller: c, autofocus: true, maxLength: max, decoration: InputDecoration(hintText: hint)),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(context, c.text.trim()), child: const Text('Save')),
      ],
    ),
  );
}

Future<void> _runAndShow(BuildContext context, String line) async {
  final said = await _link.ask(line);
  if (context.mounted) _say(context, said.isEmpty ? 'No answer from the radio.' : said.join('\n'));
}

class HopCellHome extends StatelessWidget {
  const HopCellHome({super.key});
  @override
  Widget build(BuildContext context) => _Live(
    title: 'HopCell',
    children: (context) {
      final s = _link.status;
      final on = _link.isHopCell;
      final waiting = _link.recordings.where((r) => !r.mine && r.state != 3 && r.complete).length;
      return [
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(_headline(s, on), style: Theme.of(context).textTheme.titleLarge),
                const SizedBox(height: 4),
                Text(_details(s, on)),
                if (s != null && s.readings.isNotEmpty) Text(s.readings),
              ],
            ),
          ),
        ),
        if (_link.emergencyFrom != null && _link.emergencyOpen)
          Card(
            color: Theme.of(context).colorScheme.errorContainer,
            child: ListTile(leading: const Icon(Icons.warning), title: const Text('Emergency open'), subtitle: Text('Opened by ${_link.emergencyFrom}. Keep Public clear.')),
          ),
        if (_link.helperComing != null)
          Card(
            child: ListTile(leading: const Icon(Icons.volunteer_activism), title: Text('${_link.helperComing} is helping you')),
          ),
        const SizedBox(height: 8),
        const EmergencyButton(),
        const SizedBox(height: 8),
        _item(context, Icons.mic, 'Talk', 'Record and send a voice message', const TalkScreen(), on && s?.isTower == false),
        _item(context, Icons.graphic_eq, 'Recordings', waiting == 0 ? 'Voice messages you sent and received' : '$waiting not played yet', const RecordingsScreen(), true),
        _item(context, Icons.vpn_key, 'Network access', 'Join a network, your name and your level', const AccessScreen(), on),
        _item(context, Icons.format_list_numbered, 'Ready-made messages', 'What the rotary switch and send button send', const ReadyScreen(), on && s?.isTower == false),
        _item(context, Icons.cable, 'Pins and sensors', 'Lights, beeper, buttons, sensors, GPS, LoRa', const DevicesScreen(), on),
        _item(context, Icons.signal_cellular_alt, 'Placement test', 'Is this a good spot? Signal strength of every connection', const PlacementScreen(), on),
        _item(context, Icons.system_update, 'Updates', 'App and firmware', const UpdatesScreen(), true),
        _item(context, Icons.terminal, 'Command line', 'Everything the radio can do', const CommandScreen(), on),
        _item(context, Icons.bug_report, 'Report a problem', 'Review the logs, then send them to GitHub', const ReportScreen(), true),
        _note(context, 'Based on MeshCore Open (MIT). Normal MeshCore radios work in this app too, without the HopCell features.'),
      ];
    },
  );

  static String _headline(RadioStatus? s, bool on) {
    if (!on) return 'No HopCell radio connected';
    if (s == null) return 'Connecting...';
    if (s.isTower) return 'Tower: ${s.tower}';
    return s.connected ? 'Tower: ${s.tower}' : 'NO TOWER';
  }

  static String _details(RadioStatus? s, bool on) {
    if (!on) return 'Texting still works with a MeshCore radio.';
    if (s == null) return '';
    return [
      if (!s.isTower) 'Your level: ${levelNames[s.level.clamp(0, 5)]}',
      if (!s.transmits) 'HaLow is off: confirm the module\'s label in Network access',
      if (s.lora) 'LoRa connected',
      if (s.millivolts > 0) 'Battery ${(s.millivolts / 1000).toStringAsFixed(2)} V',
      'Firmware ${s.version}',
      if (s.updateWaiting) 'a newer version is available',
    ].join(' · ');
  }

  Widget _item(BuildContext c, IconData i, String t, String sub, Widget to, bool enabled) =>
      Card(child: ListTile(enabled: enabled, leading: Icon(i), title: Text(t), subtitle: Text(sub), trailing: const Icon(Icons.chevron_right), onTap: () => _go(c, to)));
}

/// Three seconds, so it can't happen by accident.
class EmergencyButton extends StatefulWidget {
  const EmergencyButton({super.key});
  @override
  State<EmergencyButton> createState() => _EmergencyButtonState();
}

class _EmergencyButtonState extends State<EmergencyButton> with SingleTickerProviderStateMixin {
  late final AnimationController _hold = AnimationController(vsync: this, duration: const Duration(seconds: 3))
    ..addStatusListener((s) {
      if (s == AnimationStatus.completed) unawaited(_call());
    });
  final _recorder = Recorder();
  Timer? _end;
  bool _recording = false, _sending = false;

  @override
  void dispose() {
    _hold.dispose();
    _end?.cancel();
    if (_recording) unawaited(_recorder.stop());
    super.dispose();
  }

  Future<void> _call() async {
    HapticFeedback.heavyImpact();
    final place = _place();
    await _link.command('emergency${place.isEmpty ? '' : ' $place'}');
    _link.event('Emergency used');
    if (!mounted) return;
    if (!await _recorder.start(full: () => unawaited(_finish()))) {
      if (mounted) _say(context, 'Text sent. The microphone is not allowed, so there is no voice message.');
      return;
    }
    if (!mounted) return;
    setState(() => _recording = true);
    _end = Timer(const Duration(seconds: 30), _finish);
  }

  /// Where the phone's owner set their position in the app, if they did.
  String _place() {
    final c = _link.connector;
    final lat = c.selfLatitude, lon = c.selfLongitude;
    if (lat == null || lon == null || (lat == 0 && lon == 0)) return '';
    return 'at ${lat.toStringAsFixed(5)}, ${lon.toStringAsFixed(5)}';
  }

  Future<void> _finish() async {
    if (!_recording) return;
    _end?.cancel();
    setState(() {
      _recording = false;
      _sending = true;
    });
    final sound = await _recorder.stop();
    final wrong = await _link.sendRecording(winternetPublic, null, 2, true, _recorder.seconds.clamp(1, 30), sound);
    if (!mounted) return;
    setState(() => _sending = false);
    _say(context, wrong ?? 'Your voice message is on its way.');
  }

  @override
  Widget build(BuildContext context) {
    final on = _link.isHopCell && _link.status?.isTower == false;
    final red = Theme.of(context).colorScheme.error;
    if (_recording) {
      return FilledButton.icon(
        style: FilledButton.styleFrom(backgroundColor: red, minimumSize: const Size.fromHeight(96)),
        onPressed: _finish,
        icon: const Icon(Icons.stop),
        label: const Text('Say what is wrong and where you are.\nTap when finished. (30 seconds at most)', textAlign: TextAlign.center),
      );
    }
    return Semantics(
      button: true,
      label: 'Emergency. Hold for 3 seconds. This does not call 911.',
      child: GestureDetector(
        onTapDown: on && !_sending ? (_) => _hold.forward(from: 0) : null,
        onTapUp: (_) => _hold.isCompleted ? null : _hold.reset(),
        onTapCancel: () => _hold.isCompleted ? null : _hold.reset(),
        child: AnimatedBuilder(
          animation: _hold,
          builder: (context, _) => Opacity(
            opacity: on ? 1 : .4,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(16),
              child: Stack(
                children: [
                  Container(height: 84, color: red),
                  FractionallySizedBox(widthFactor: _hold.value, child: Container(height: 84, color: Colors.black38)),
                  SizedBox(
                    height: 84,
                    width: double.infinity,
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Text(_sending ? 'Sending...' : 'EMERGENCY: hold for 3 seconds', style: TextStyle(color: Theme.of(context).colorScheme.onError, fontWeight: FontWeight.bold, fontSize: 17)),
                        Text('Tells every admin and Public. This does not call 911.', style: TextStyle(color: Theme.of(context).colorScheme.onError)),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _To {
  final int place;
  final Uint8List? key;
  final String name;
  _To(this.place, this.key, this.name);
}

List<_To> _voicePlaces() => [
  _To(winternetPublic, null, 'Public (not private)'),
  for (final c in _link.connector.channels)
    if (c.index >= firstGroup && c.name.isNotEmpty) _To(c.index, null, 'Group: ${c.name}'),
  for (final c in _link.connector.contacts)
    if (_link.people.containsKey(keyHex(c.publicKey))) _To(255, c.publicKey, c.name),
];

class TalkScreen extends StatefulWidget {
  const TalkScreen({super.key});
  @override
  State<TalkScreen> createState() => _TalkScreenState();
}

class _TalkScreenState extends State<TalkScreen> {
  final _recorder = Recorder();
  int _to = 0, _range = 0;
  bool _busy = false, _on = false, _live = false, _letGo = false;
  Timer? _clock;
  int _seconds = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_link.refresh());
  }

  @override
  void dispose() {
    _clock?.cancel();
    if (_on) unawaited(_recorder.stop());
    super.dispose();
  }

  Future<void> _down(_To to) async {
    if (_busy || _on) return;
    _letGo = false;
    final live = _live;
    final talk = randomToken();
    var n = 0;
    final ok = await _recorder.start(live: live ? (p) => unawaited(_link.sendLive(talk, n++, p)) : null, full: () => unawaited(_up(to)));
    if (!mounted) return;
    if (!ok) return _say(context, 'Allow the microphone to send voice.');
    HapticFeedback.mediumImpact();
    _seconds = 0;
    _clock = Timer.periodic(const Duration(seconds: 1), (_) => setState(() => _seconds++));
    setState(() => _on = true);
    if (_letGo) unawaited(_up(to));
  }

  Future<void> _up(_To to) async {
    _letGo = true;
    if (!_on) return;
    _clock?.cancel();
    setState(() => _on = false);
    final sound = await _recorder.stop();
    if (_live || !mounted) return;
    if (sound.length < 100) return _say(context, 'Hold the button while you talk.');
    setState(() => _busy = true);
    final wrong = await _link.sendRecording(to.place, to.key, to.place == winternetPublic ? _range : 0, false, _recorder.seconds.clamp(1, 30), sound);
    if (!mounted) return;
    setState(() => _busy = false);
    _say(context, wrong ?? 'On its way to ${to.name}.');
  }

  @override
  Widget build(BuildContext context) => _Live(
    title: 'Talk',
    children: (context) {
      final places = _voicePlaces();
      if (_to >= places.length) _to = 0;
      final to = places[_to];
      final level = _link.status?.level ?? 0;
      final canLive = level == 5 && _link.emergencyOpen;
      if (!canLive) _live = false;
      return [
        DropdownButtonFormField<int>(
          key: ValueKey(places.length),
          initialValue: _to,
          isExpanded: true,
          decoration: const InputDecoration(labelText: 'Send to'),
          items: [for (var i = 0; i < places.length; i++) DropdownMenuItem(value: i, child: Text(places[i].name))],
          onChanged: _on ? null : (v) => setState(() => _to = v ?? 0),
        ),
        if (to.place == winternetPublic && level >= 2) ...[
          const SizedBox(height: 16),
          SegmentedButton<int>(
            segments: [
              const ButtonSegment(value: 0, label: Text('Local')),
              const ButtonSegment(value: 1, label: Text('Area')),
              if (level == 3 || level == 5) const ButtonSegment(value: 2, label: Text('Cluster')),
            ],
            selected: {_range},
            onSelectionChanged: (v) => setState(() => _range = v.first),
          ),
          _note(context, 'Local is your tower and the ones next to it. Area is up to 3 towers away. Cluster is every linked tower.'),
        ],
        if (canLive)
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Live voice'),
            subtitle: const Text('Only for admins, while an emergency is open. 60 seconds at a time.'),
            value: _live,
            onChanged: _on ? null : (v) => setState(() { _live = v; if (v) _to = 0; }),
          ),
        const SizedBox(height: 32),
        Center(
          child: Semantics(
            button: true,
            label: 'Hold to talk',
            child: GestureDetector(
              onTapDown: (_) => _down(to),
              onTapUp: (_) => _up(to),
              onTapCancel: () => _up(to),
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 120),
                width: 200,
                height: 200,
                alignment: Alignment.center,
                decoration: BoxDecoration(shape: BoxShape.circle, color: _on ? Theme.of(context).colorScheme.error : Theme.of(context).colorScheme.primary),
                child: Text(
                  _busy ? 'Sending...' : _on ? (_live ? 'LIVE\n$_seconds s' : '$_seconds of 30 s') : 'Hold to talk',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: Theme.of(context).colorScheme.onPrimary, fontSize: 22, fontWeight: FontWeight.bold),
                ),
              ),
            ),
          ),
        ),
        const SizedBox(height: 24),
        if (_link.someoneSpeaking) Center(child: Text('${_link.speaking} is speaking')),
        if (_link.status?.connected != true) _note(context, 'NO TOWER. Voice needs a HopCell tower in range. Texts may still go over LoRa.'),
      ];
    },
  );
}

class RecordingsScreen extends StatelessWidget {
  const RecordingsScreen({super.key});
  @override
  Widget build(BuildContext context) => _Live(
    title: 'Recordings',
    children: (context) {
      final all = _link.recordings.where((r) => r.complete).toList().reversed.toList();
      if (all.isEmpty) return [_note(context, 'Voice messages appear here.')];
      return [
        for (final r in all)
          Card(
            color: r.emergency ? Theme.of(context).colorScheme.errorContainer : null,
            child: ListTile(
              leading: IconButton(icon: const Icon(Icons.play_arrow), tooltip: 'Play', onPressed: () => _link.playRecording(r)),
              title: Text(_who(r)),
              subtitle: Text('${r.emergency ? 'EMERGENCY · ' : ''}${r.seconds} s · ${TimeOfDay.fromDateTime(r.sent).format(context)}, ${MaterialLocalizations.of(context).formatShortDate(r.sent)} · ${_state(r)}'),
              trailing: IconButton(icon: const Icon(Icons.delete_outline), tooltip: 'Delete', onPressed: () => _link.deleteRecording(r)),
            ),
          ),
      ];
    },
  );
  static String _who(Recording r) {
    final where = r.place == 255 ? '' : _link.placeName(r.place);
    if (r.mine) return 'To ${r.place == 255 ? _link.nameOf(r.from) : where}';
    return '${_link.nameOf(r.from)}${where.isEmpty ? '' : ' in $where'}';
  }

  static String _state(Recording r) {
    if (!r.mine) return r.state == 3 ? 'played' : 'new';
    return const ['sent', 'waiting to be delivered', 'delivered', 'played', 'failed'][r.state.clamp(0, 4)];
  }
}

class AccessScreen extends StatelessWidget {
  const AccessScreen({super.key});
  @override
  Widget build(BuildContext context) => _Live(
    title: 'Network access',
    children: (context) {
      final s = _link.status;
      if (s == null) return [_note(context, 'Connect to a radio first.')];
      return [
        _step(context, s.transmits, 'Confirm the HaLow module', 'Read the "IC:" number on the module and type it. The radio stays off until then.', () async {
          final v = await _askText(context, 'IC number on the label', hint: '10224A-...');
          if (v != null && v.isNotEmpty && context.mounted) await _runAndShow(context, 'label $v');
        }),
        if (!s.isTower) ...[
          _step(context, s.hasOwner, 'Choose the network', 'Paste the network owner\'s public key. The owner or an admin gives it to you.', () async {
            final v = await _askText(context, 'Network owner\'s key', hint: '64 letters and numbers');
            if (v != null && v.isNotEmpty && context.mounted) await _runAndShow(context, 'owner ${v.replaceFirst('owner ', '')}');
          }),
          _step(context, (_link.connector.selfName ?? '').isNotEmpty, 'Your name', _link.connector.selfName ?? 'Not set', () async {
            final v = await _askText(context, 'Your name', start: _link.connector.selfName ?? '', max: 24);
            if (v != null && v.isNotEmpty && context.mounted) await _runAndShow(context, 'name $v');
          }),
          _step(context, s.hasKey, 'Get your key', s.hasKey ? 'You are: ${levelNames[s.level.clamp(0, 5)]}' : 'When a tower is in range, it asks an admin. Tap to see your code, and read it to the admin so they know it is you.', () => _runAndShow(context, 'id')),
        ] else ...[
          _step(context, s.hasOwner, 'Set up this tower', 'Paste the line made by the owner\'s computer. It holds a secret: don\'t send it to anyone.', () async {
            final v = await _askText(context, 'Setup line', hint: 'setup ...');
            if (v != null && v.startsWith('setup ') && context.mounted) await _runAndShow(context, v);
          }),
          ListTile(leading: const Icon(Icons.person_add), title: const Text('People asking for access'), subtitle: const Text('Check each code with the person'), onTap: () => _go(context, const RequestsScreen())),
          ListTile(leading: const Icon(Icons.hub), title: const Text('Link to another tower'), subtitle: const Text('Type the other tower\'s HaLow address, or "off"'), onTap: () async {
            final v = await _askText(context, 'Other tower\'s address');
            if (v != null && v.isNotEmpty && context.mounted) await _runAndShow(context, 'uplink $v');
          }),
          ListTile(leading: const Icon(Icons.tag), title: const Text('This tower\'s HaLow address'), onTap: () => _runAndShow(context, 'address')),
        ],
        _head(context, 'This device'),
        ListTile(
          leading: const Icon(Icons.swap_horiz),
          title: Text(s.isTower ? 'Turn it into a radio' : 'Turn it into a tower'),
          subtitle: const Text('The same program does both'),
          onTap: () async {
            await _runAndShow(context, s.isTower ? 'role radio' : 'role tower');
            await _link.command('restart');
          },
        ),
      ];
    },
  );
  Widget _step(BuildContext c, bool done, String t, String sub, VoidCallback tap) =>
      ListTile(leading: Icon(done ? Icons.check_circle : Icons.radio_button_unchecked, color: done ? Theme.of(c).colorScheme.primary : null), title: Text(t), subtitle: Text(sub), onTap: tap);
}

/// On a tower: who is asking to join. The keys themselves are made on the owner's computer.
class RequestsScreen extends StatefulWidget {
  const RequestsScreen({super.key});
  @override
  State<RequestsScreen> createState() => _RequestsScreenState();
}

class _RequestsScreenState extends State<RequestsScreen> {
  List<(String code, String key, String tag, String name)> _open = [];
  @override
  void initState() {
    super.initState();
    unawaited(_read());
  }

  Future<void> _read() async {
    final said = await _link.ask('requests');
    final form = RegExp(r'^(\S+)  key ([0-9a-f]{64})  tag ([0-9a-f]{32})  "(.*?)"  ');
    if (!mounted) return;
    setState(() => _open = [
      for (final l in said)
        if (form.firstMatch(l) case final m?) (m[1]!, m[2]!, m[3]!, m[4]!),
    ]);
  }

  @override
  Widget build(BuildContext context) => _Live(
    title: 'People asking for access',
    actions: [IconButton(icon: const Icon(Icons.refresh), tooltip: 'Look again', onPressed: _read)],
    children: (context) => [
      _note(context, 'First ask the person to read you their code. If it is not the same, decline. Then copy the command, run it on the owner\'s computer, and paste the line it prints here.'),
      if (_open.isEmpty) _note(context, 'Nobody is waiting.'),
      for (final q in _open)
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(q.$4, style: Theme.of(context).textTheme.titleMedium),
                Text('Code ${q.$1}', style: Theme.of(context).textTheme.titleLarge),
                Wrap(
                  spacing: 8,
                  children: [
                    TextButton(
                      onPressed: () async {
                        await Clipboard.setData(ClipboardData(text: 'hopcell_admin key owner.txt ${q.$2} ${q.$3} user "${q.$4.replaceAll('"', '')}"'));
                        if (context.mounted) _say(context, 'Copied. Change "user" for another level.');
                      },
                      child: const Text('Copy the command'),
                    ),
                    TextButton(
                      onPressed: () async {
                        final v = await _askText(context, 'Paste the "approve" line');
                        if (v == null || !v.startsWith('approve ') || !context.mounted) return;
                        await _runAndShow(context, v);
                        await _read();
                      },
                      child: const Text('Paste the approval'),
                    ),
                    TextButton(
                      onPressed: () async {
                        await _link.ask('decline ${q.$1}');
                        await _read();
                      },
                      child: const Text('Decline'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      const Divider(),
      ListTile(leading: const Icon(Icons.block), title: const Text('Paste a ban or removal'), subtitle: const Text('The "notice" line from the owner\'s computer. It spreads to linked towers.'), onTap: () async {
        final v = await _askText(context, 'Paste the "notice" line');
        if (v != null && v.startsWith('notice ') && context.mounted) await _runAndShow(context, v);
      }),
    ],
  );
}

class ReadyScreen extends StatelessWidget {
  const ReadyScreen({super.key});

  Future<void> _edit(BuildContext context, ReadyMessage m) async {
    final places = <String>{
      'Public',
      for (final c in _link.connector.channels)
        if (c.index >= firstGroup && c.name.isNotEmpty) c.name,
      for (final c in _link.connector.contacts) _link.people.containsKey(keyHex(c.publicKey)) ? c.name : 'mesh ${c.name}',
      for (final c in _link.connector.channels)
        if (c.index < winternetPublic && c.name.isNotEmpty) 'mesh ${c.name}',
    }.toList();
    var to = m.type == 0 ? 'Public' : m.target;
    if (!places.contains(to)) places.add(to);
    final text = TextEditingController(text: m.text);
    final result = await showDialog<String>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, set) => AlertDialog(
          title: Text('Message ${m.number}'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              DropdownButtonFormField<String>(
                initialValue: to,
                isExpanded: true,
                decoration: const InputDecoration(labelText: 'Send to'),
                items: [for (final p in places) DropdownMenuItem(value: p, child: Text(p.startsWith('mesh ') ? '${p.substring(5)} (MeshCore)' : p))],
                onChanged: (v) => set(() => to = v ?? to),
              ),
              TextField(controller: text, maxLines: null, decoration: InputDecoration(labelText: 'Text', helperText: '${utf8.encode(text.text).length} of 133'), onChanged: (_) => set(() {})),
            ],
          ),
          actions: [
            if (m.type != 0) TextButton(onPressed: () => Navigator.pop(context, 'message ${m.number} off'), child: const Text('Remove')),
            TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
            FilledButton(
              onPressed: text.text.trim().isEmpty || utf8.encode(text.text.trim()).length > 133 ? null : () => Navigator.pop(context, 'message ${m.number} $to: ${text.text.trim()}'),
              child: const Text('Save'),
            ),
          ],
        ),
      ),
    );
    if (result == null || !context.mounted) return;
    await _runAndShow(context, result);
    await _link.refresh();
  }

  @override
  Widget build(BuildContext context) => _Live(
    title: 'Ready-made messages',
    actions: [IconButton(icon: const Icon(Icons.refresh), tooltip: 'Read from the radio', onPressed: _link.refresh)],
    children: (context) => [
      _note(context, 'Turn the rotary switch or knob to choose one, then press the send button. A switch position sends the message with the same number. They are kept in the radio, so they work without the phone.'),
      for (final m in _link.ready)
        Card(
          child: ListTile(
            leading: CircleAvatar(child: Text('${m.number}')),
            title: Text(m.type == 0 ? 'Empty' : m.text),
            subtitle: m.type == 0 ? null : Text('To ${m.to}${m.type >= 4 ? ' (MeshCore)' : ''}${m.number == (_link.status?.selected ?? -1) + 1 ? ' · selected' : ''}'),
            trailing: m.type == 0 ? null : IconButton(icon: const Icon(Icons.send), tooltip: 'Send now', onPressed: () => _runAndShow(context, 'message ${m.number} send')),
            onTap: () => _edit(context, m),
          ),
        ),
    ],
  );
}

class DevicesScreen extends StatelessWidget {
  const DevicesScreen({super.key});

  Future<void> _edit(BuildContext context, DeviceInfo d) async {
    final n = d.numbers;
    final isSwitch = d.name == 'switch';
    final pins = <int?>[for (var i = 0; i < d.wires.length; i++) i < n.length && (d.option.isEmpty || i < d.wires.length) ? n[i] : null];
    final option = TextEditingController(text: n.length > d.wires.length ? '${n[d.wires.length]}' : '');
    final result = await showDialog<String>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, set) => AlertDialog(
          title: Text(d.title),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (var i = 0; i < d.wires.length; i++)
                  DropdownButtonFormField<int?>(
                    initialValue: pins[i],
                    decoration: InputDecoration(labelText: d.wires[i]),
                    items: [const DropdownMenuItem(value: null, child: Text('Not connected')), for (final p in {..._link.freePins, ?pins[i]}) DropdownMenuItem(value: p, child: Text('Pin $p'))],
                    onChanged: (v) => set(() => pins[i] = v),
                  ),
                if (d.option.isNotEmpty) TextField(controller: option, keyboardType: TextInputType.number, decoration: InputDecoration(labelText: _optionName(d.option), hintText: 'Leave empty for the usual value')),
              ],
            ),
          ),
          actions: [
            if (d.current.isNotEmpty) TextButton(onPressed: () => Navigator.pop(context, 'device ${d.name} off'), child: const Text('Remove')),
            TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
            FilledButton(
              onPressed: (isSwitch ? pins.whereType<int>().length < 2 : pins.contains(null)) ? null : () => Navigator.pop(context, 'device ${d.name} ${pins.whereType<int>().join(' ')} ${option.text.trim()}'.trim()),
              child: const Text('Save'),
            ),
          ],
        ),
      ),
    );
    if (result == null || !context.mounted) return;
    await _runAndShow(context, result);
    await _link.refresh();
  }

  static String _optionName(String o) => switch (o) {
    'divider' => 'Voltage divider x 100 (200 = half)',
    'speed' => 'Speed in baud',
    'message' => 'Ready-made message to send (1 to 16)',
    _ => o,
  };

  @override
  Widget build(BuildContext context) => _Live(
    title: 'Pins and sensors',
    actions: [IconButton(icon: const Icon(Icons.refresh), tooltip: 'Read from the radio', onPressed: _link.refresh)],
    children: (context) => [
      _note(context, 'Choose what you wired to which pin. Buttons and contacts connect the pin to ground. A light or beeper needs its own resistor or transistor. The radio refuses pins that are already used.'),
      for (final d in _link.devices)
        Card(
          child: ListTile(
            title: Text(d.title),
            subtitle: Text(d.current.isEmpty ? 'Not connected' : d.wires.length == 1 ? 'Pin ${d.numbers.first}' : [for (var i = 0; i < d.numbers.length && i < d.wires.length; i++) '${d.wires[i]}: pin ${d.numbers[i]}'].join(', ')),
            trailing: const Icon(Icons.edit),
            onTap: () => _edit(context, d),
          ),
        ),
      const SizedBox(height: 12),
      FilledButton(onPressed: () => _link.command('restart'), child: const Text('Restart the radio to use the changes')),
    ],
  );
}

/// Five bars, like a phone. Green: this radio has a key for the network. Red: it doesn't. Tap it to
/// see why, and what to do.
class TowerSignal extends StatelessWidget {
  const TowerSignal({super.key});

  static const _green = Color(0xFF2E9E4F), _red = Color(0xFFD93A3A);

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _link,
    builder: (context, _) {
      final s = _link.status;
      if (!_link.isHopCell || s == null || s.isTower) return const SizedBox.shrink();
      final color = _link.hasKey ? _green : _red;
      final words = '${_link.hasKey ? 'Registered' : 'Not registered'}, ${_link.bars} of 5 bars';
      return Tooltip(
        message: words,
        child: Semantics(
          button: true,
          label: words,
          excludeSemantics: true,
          child: InkWell(
            borderRadius: BorderRadius.circular(8),
            onTap: () => showModalBottomSheet<void>(context: context, showDragHandle: true, isScrollControlled: true, builder: (_) => const _SignalSheet()),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 10),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  for (var i = 1; i <= 5; i++)
                    Container(
                      width: 4,
                      height: 4.0 + i * 3,
                      margin: const EdgeInsets.only(right: 2),
                      decoration: BoxDecoration(color: i <= _link.bars ? color : color.withValues(alpha: .25), borderRadius: BorderRadius.circular(1)),
                    ),
                  // Not by colour alone.
                  Icon(_link.hasKey ? Icons.check : Icons.close, size: 14, color: color),
                ],
              ),
            ),
          ),
        ),
      );
    },
  );
}

class _SignalSheet extends StatelessWidget {
  const _SignalSheet();

  static (String, String) _why(int r) => switch (r) {
    0 => ('Connected', 'This radio is on the network.'),
    1 => ('The HaLow radio is off', 'Confirm the certification number on the HaLow module.'),
    2 => ('No network chosen', 'Paste the network owner\'s key. The owner or an admin gives it to you.'),
    3 => ('No name yet', 'The admin needs to know who is asking. Set your name.'),
    4 => ('The radio doesn\'t know the time', 'Reconnect the app: it sets the clock.'),
    5 => ('No HopCell tower in range', _link.hasKey ? 'You have a key. The radio connects by itself when a tower is near.' : 'Go closer to a tower to ask for a key.'),
    6 => ('Waiting for an admin', 'Your request was sent. Read your code to an admin, so they know it is you.'),
    7 => ('This radio is banned', 'Only the network\'s owner can undo a ban. Talk to them.'),
    8 => ('Your key no longer works', 'It expired or was removed. The radio is asking for a new one.'),
    10 => ('The tower has too many requests', 'It tries again by itself. Ask an admin to look at the waiting list.'),
    _ => ('The tower refused this radio', 'Check that you chose the right network and that the time is right.'),
  };

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _link,
    builder: (context, _) {
      final r = _link.registration;
      final why = _why(r);
      final setup = r >= 1 && r <= 3;
      return SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(_link.hasKey ? 'Registered' : 'Not registered', style: Theme.of(context).textTheme.headlineSmall?.copyWith(color: _link.hasKey ? TowerSignal._green : TowerSignal._red)),
              const SizedBox(height: 12),
              Text(why.$1, style: Theme.of(context).textTheme.titleMedium),
              Text(why.$2),
              const SizedBox(height: 12),
              Text(_link.bars == 0
                  ? 'Signal: none'
                  : 'Signal: ${_link.bars} of 5${_link.rssi == 0 ? '' : ' (${_link.rssi} dBm)'}, ${_link.meterMethod == 2 ? 'from the nearest LoRa repeater' : 'HaLow, ${_link.status?.tower ?? ''}'}'),
              const SizedBox(height: 20),
              if (setup)
                FilledButton(
                  onPressed: () {
                    Navigator.pop(context);
                    _go(context, const AccessScreen());
                  },
                  child: const Text('Fix it'),
                )
              else if (!_link.hasKey && r != 7)
                FilledButton(
                  onPressed: () async {
                    final said = await _link.ask('join');
                    if (!context.mounted) return;
                    await showDialog<void>(
                      context: context,
                      builder: (context) => AlertDialog(
                        title: const Text('Key requested'),
                        content: Text('${said.join('\n')}\n\nThe request reaches the admins through the nearest tower.'),
                        actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('OK'))],
                      ),
                    );
                  },
                  child: const Text('Ask for a key'),
                ),
            ],
          ),
        ),
      );
    },
  );
}

/// Shown while choosing where a tower goes.
class PlacementScreen extends StatefulWidget {
  const PlacementScreen({super.key});
  @override
  State<PlacementScreen> createState() => _PlacementScreenState();
}

class _PlacementScreenState extends State<PlacementScreen> {
  Timer? _again;
  @override
  void initState() {
    super.initState();
    unawaited(_link.listenAround());
    _again = Timer.periodic(const Duration(seconds: 3), (_) => unawaited(_link.listenAround()));
  }

  @override
  void dispose() {
    _again?.cancel();
    super.dispose();
  }

  static const _words = ['May not work', 'Weak', 'Good', 'Strong'];

  @override
  Widget build(BuildContext context) => _Live(
    title: 'Placement test',
    children: (context) {
      final s = _link.status;
      return [
        _note(context, 'Stand the device where you want it, with its antennas on, and wait about 20 seconds. Then try another spot. Higher is nearly always better.'),
        _method(context, 1, 'HaLow', 'Other towers', s?.transmits == true
            ? 'No other tower heard here. That is fine for a first tower: it still serves the people around it.'
            : 'HaLow is off. Confirm the module\'s label in Network access first.'),
        _method(context, 2, 'LoRa', 'MeshCore repeaters heard directly', _link.devices.any((d) => d.name == 'lora' && d.current.isNotEmpty)
            ? 'No repeater heard yet. Quiet networks can take a few minutes.'
            : 'No LoRa radio is set up. Add it in Pins and sensors.'),
        _method(context, 3, 'Bluetooth', 'Between this device and your phone', 'Not measured yet.'),
        _note(context, 'The words are rules of thumb. They have not been checked against real radios yet. Looking for other towers pauses while people are connected to this one.'),
      ];
    },
  );

  Widget _method(BuildContext context, int method, String title, String about, String none) {
    final all = _link.heard.where((h) => h.method == method).toList();
    final colors = Theme.of(context).colorScheme;
    final best = all.isEmpty ? null : all.map((h) => h.quality).reduce((a, b) => a > b ? a : b);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(children: [
              Expanded(child: Text(title, style: Theme.of(context).textTheme.titleLarge)),
              if (best != null) Text(_words[best], style: Theme.of(context).textTheme.titleMedium?.copyWith(color: best >= 2 ? colors.primary : colors.error)),
            ]),
            Text(about),
            if (all.isEmpty) _note(context, none),
            for (final h in all) ...[
              const SizedBox(height: 12),
              Text(h.name.isNotEmpty ? h.name : method == 2 ? 'Repeater ${h.id}' : 'Tower ${h.id}'),
              const SizedBox(height: 4),
              LinearProgressIndicator(
                minHeight: 10,
                borderRadius: BorderRadius.circular(5),
                value: ((h.rssi + 120) / 80).clamp(0.02, 1.0),
                color: h.quality >= 2 ? colors.primary : colors.error,
              ),
              const SizedBox(height: 4),
              Text('${_words[h.quality]} · ${h.rssi} dBm${h.snr == null ? '' : ' · ${h.snr!.toStringAsFixed(0)} dB above the noise'} · ${h.age < 5 ? 'now' : '${h.age} s ago'}'),
            ],
          ],
        ),
      ),
    );
  }
}

/// The newest release on GitHub, over the phone's own connection.
class AppUpdate {
  static String? newer, page;
  static Future<void> check() async {
    try {
      final r = await http.get(Uri.parse('https://api.github.com/repos/$_repo/releases/latest'), headers: {'Accept': 'application/vnd.github+json'}).timeout(const Duration(seconds: 10));
      if (r.statusCode != 200) return;
      final j = jsonDecode(r.body) as Map<String, dynamic>;
      final tag = (j['tag_name'] as String).replaceFirst('v', '');
      final mine = (await PackageInfo.fromPlatform()).version;
      if (_isNewer(tag, mine)) {
        newer = tag;
        page = 'https://github.com/$_repo/releases/latest';
      }
    } catch (e) {
      _link.event('App update check failed: ${e.runtimeType}');
    }
  }

  static bool _isNewer(String a, String b) {
    List<int> n(String s) => s.split('.').map((x) => int.tryParse(x) ?? 0).toList();
    final x = n(a), y = n(b);
    for (var i = 0; i < 3; i++) {
      final p = i < x.length ? x[i] : 0, q = i < y.length ? y[i] : 0;
      if (p != q) return p > q;
    }
    return false;
  }

  static bool _told = false;
  static Future<void> tell(BuildContext context) async {
    if (_told) return;
    _told = true;
    await check();
    if (newer == null || !context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(duration: const Duration(seconds: 12), content: Text('HopCell $newer is out.'), action: SnackBarAction(label: 'Get it', onPressed: () => unawaited(launchUrl(Uri.parse(page!), mode: LaunchMode.externalApplication)))),
    );
  }
}

class UpdatesScreen extends StatefulWidget {
  const UpdatesScreen({super.key});
  @override
  State<UpdatesScreen> createState() => _UpdatesScreenState();
}

class _UpdatesScreenState extends State<UpdatesScreen> {
  String _app = '';
  bool _checked = false;
  @override
  void initState() {
    super.initState();
    unawaited(_look());
  }

  Future<void> _look() async {
    final p = await PackageInfo.fromPlatform();
    await AppUpdate.check();
    if (mounted) setState(() { _app = p.version; _checked = true; });
  }

  Future<void> _push() async {
    final f = await openFile();
    if (f == null) return;
    final wrong = await _link.pushUpdate(await f.readAsBytes());
    if (mounted && wrong != null) _say(context, wrong);
  }

  @override
  Widget build(BuildContext context) => _Live(
    title: 'Updates',
    children: (context) {
      final s = _link.status;
      final what = s?.isTower == true ? 'tower' : 'radio';
      return [
        _head(context, 'App'),
        ListTile(
          leading: const Icon(Icons.phone_android),
          title: Text('HopCell $_app'),
          subtitle: Text(AppUpdate.newer != null ? 'Version ${AppUpdate.newer} is out' : _checked ? 'No newer version found' : 'Checking...'),
          trailing: AppUpdate.newer == null ? null : FilledButton(onPressed: () => launchUrl(Uri.parse(AppUpdate.page!), mode: LaunchMode.externalApplication), child: const Text('Get it')),
        ),
        _note(context, 'This check uses your phone\'s own internet. The radio network never does.'),
        _head(context, 'Connected $what'),
        if (s == null) _note(context, 'Connect to a HopCell radio or tower to see its firmware.'),
        if (s != null) ...[
          ListTile(leading: const Icon(Icons.memory), title: Text('Firmware ${s.version}'), subtitle: Text(s.updateReady ? 'A new version is installed. It starts at the next restart.' : s.percent > 0 ? 'Getting a new version: ${s.percent}%' : 'Running')),
          SwitchListTile(
            secondary: const Icon(Icons.autorenew),
            title: const Text('Install updates automatically'),
            subtitle: Text(s.isTower
                ? 'On: this tower takes a newer version from another tower by itself. Only versions signed by the network\'s owner.'
                : 'On: this radio takes a newer version from its tower by itself. Only versions signed by the network\'s owner.'),
            value: s.automatic,
            onChanged: (v) => _link.command(v ? 'updates on' : 'updates off'),
          ),
          if (!s.automatic) ListTile(leading: const Icon(Icons.download), title: const Text('Install the waiting version now'), enabled: s.updateWaiting || s.isTower, onTap: () => _runAndShow(context, 'update')),
          _head(context, 'Push an update to this $what'),
          _note(context, 'Pick a firmware file from this phone. "hopcell-update.bin" goes to this device only. A ".hop" file signed by the network\'s owner also spreads to other towers and radios. Stay close: it takes several minutes.'),
          if (_link.updateProgress != null) ...[
            LinearProgressIndicator(value: _link.updateProgress),
            _note(context, '${(_link.updateProgress! * 100).toStringAsFixed(0)}%  ${_link.updateNote}'),
            if (_link.updateProgress! < 1) TextButton(onPressed: _link.stopUpdate, child: const Text('Stop')),
          ] else
            FilledButton.icon(onPressed: _push, icon: const Icon(Icons.upload_file), label: const Text('Choose a file')),
          if (s.updateReady) FilledButton(onPressed: () => _link.command('restart'), child: const Text('Restart now')),
        ],
      ];
    },
  );
}

class CommandScreen extends StatefulWidget {
  const CommandScreen({super.key});
  @override
  State<CommandScreen> createState() => _CommandScreenState();
}

class _CommandScreenState extends State<CommandScreen> {
  final _text = TextEditingController();
  void _send() {
    if (_text.text.trim().isEmpty) return;
    unawaited(_link.command(_text.text.trim()));
    _text.clear();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _link,
    builder: (context, _) => Scaffold(
      appBar: AppBar(title: const Text('Command line')),
      body: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: ListView(
                reverse: true,
                padding: const EdgeInsets.all(12),
                children: [for (final l in _link.lines.reversed) SelectableText(l, style: const TextStyle(fontFamily: 'JetBrains Mono', fontSize: 13))],
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(8),
              child: TextField(
                controller: _text,
                autocorrect: false,
                onSubmitted: (_) => _send(),
                decoration: InputDecoration(hintText: 'status', suffixIcon: IconButton(icon: const Icon(Icons.send), tooltip: 'Send', onPressed: _send)),
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

class ReportScreen extends StatefulWidget {
  const ReportScreen({super.key});
  @override
  State<ReportScreen> createState() => _ReportScreenState();
}

class _ReportScreenState extends State<ReportScreen> {
  final _what = TextEditingController(), _log = TextEditingController();
  String _about = 'app';

  @override
  void initState() {
    super.initState();
    _about = !_link.isHopCell ? 'app' : _link.status?.isTower == true ? 'tower firmware' : 'radio firmware';
    unawaited(_gather());
  }

  Future<void> _gather() async {
    final p = await PackageInfo.fromPlatform();
    final radio = _link.isHopCell ? await _link.ask('report') : <String>[];
    _log.text = [
      'App ${p.version} (${p.buildNumber}), ${Platform.operatingSystem} ${Platform.operatingSystemVersion}',
      '',
      'App log (UTC):',
      ..._link.events,
      if (radio.isNotEmpty) ...['', 'Firmware log:', ...radio],
    ].join('\n');
    if (mounted) setState(() {});
  }

  Future<void> _send() async {
    var log = _log.text;
    // A web address can only be so long. The newest lines matter most.
    if (log.length > 5000) {
      await Clipboard.setData(ClipboardData(text: log));
      log = '(The full log was copied to the clipboard. Paste it here.)\n...\n${log.substring(log.length - 4500)}';
    }
    final body = '**What happened**\n${_what.text.trim()}\n\n**Part**: $_about\n\n**Log**\n```\n${log.replaceAll('```', "'''")}\n```';
    final title = _what.text.trim().split('\n').first;
    await launchUrl(Uri.https('github.com', '/$_repo/issues/new', {'title': '[$_about] ${title.length > 80 ? title.substring(0, 80) : title}', 'body': body}), mode: LaunchMode.externalApplication);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Report a problem')),
    body: SafeArea(
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          DropdownButtonFormField<String>(
            initialValue: _about,
            decoration: const InputDecoration(labelText: 'What is it about?'),
            items: [for (final x in const ['app', 'radio firmware', 'tower firmware']) DropdownMenuItem(value: x, child: Text(x[0].toUpperCase() + x.substring(1)))],
            onChanged: (v) => setState(() => _about = v ?? _about),
          ),
          const SizedBox(height: 12),
          TextField(controller: _what, maxLines: null, minLines: 3, onChanged: (_) => setState(() {}), decoration: const InputDecoration(labelText: 'What happened, and what did you expect?', alignLabelWithHint: true)),
          _head(context, 'What will be sent'),
          _note(context, 'The logs leave out names, keys, places and messages. Read them, and remove anything you don\'t want to share: GitHub issues are public.'),
          TextField(controller: _log, maxLines: null, style: const TextStyle(fontFamily: 'JetBrains Mono', fontSize: 12)),
          const SizedBox(height: 16),
          FilledButton.icon(onPressed: _what.text.trim().isEmpty ? null : _send, icon: const Icon(Icons.open_in_new), label: const Text('Open it in GitHub')),
          _note(context, 'You need a GitHub account. Nothing is sent until you press Submit there.'),
        ],
      ),
    ),
  );
}
