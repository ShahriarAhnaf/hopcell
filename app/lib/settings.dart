// The Settings tab: the radio, the app, and everything that belongs to them.
import 'dart:async';

import 'package:flutter/material.dart';

import 'connect.dart';
import 'device.dart';
import 'home.dart';
import 'knob_screens.dart';
import 'link.dart';
import 'look.dart';
import 'notices.dart';
import 'radio/frames.dart';
import 'radio/radio.dart';
import 'screens.dart';

final _link = HopCellLink.instance;
final _radio = _link.radio;

String loraWords(SelfInfo s) => '${(s.khz / 1000).toStringAsFixed(3)} MHz, ${_plain(s.bandwidth / 1000)} kHz, SF${s.spreading}';
String _plain(double v) => v == v.roundToDouble() ? '${v.round()}' : '$v';

void say(BuildContext c, String s) {
  if (c.mounted) ScaffoldMessenger.of(c).showSnackBar(SnackBar(content: Text(s)));
}

/// Does it, and says what went wrong if it did.
Future<bool> attempt(BuildContext c, Future<void> Function() f, {String? done}) async {
  try {
    await f();
    if (c.mounted && done != null) say(c, done);
    return true;
  } on RadioRefused catch (e) {
    if (c.mounted) say(c, '$e');
  } catch (_) {
    if (c.mounted) say(c, 'The radio didn\'t answer. Try again.');
  }
  return false;
}

Future<bool> sure(BuildContext c, String title, String about, String button) async =>
    await showDialog<bool>(
      context: c,
      builder: (c) => AlertDialog(
        title: Text(title),
        content: Text(about),
        actions: [TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')), FilledButton(onPressed: () => Navigator.pop(c, true), child: Text(button))],
      ),
    ) ??
    false;

Future<void> _name(BuildContext c) async {
  final v = await askText(c, 'Your name', start: _radio.myName, max: _link.isHopCell ? 24 : 31);
  if (v != null && v.isNotEmpty && c.mounted) await attempt(c, () => _radio.rename(v), done: 'Name saved. Others see it the next time you tell them you are here.');
}

Future<void> _restart(BuildContext c) async {
  if (await sure(c, 'Restart the radio?', 'It takes a few seconds. The app connects again by itself.', 'Restart') && c.mounted) await attempt(c, _radio.restart);
}

/// Sends this radio's name, so others can add it.
Future<void> sayHello(BuildContext c) async {
  final far = await showModalBottomSheet<bool>(
    context: c,
    showDragHandle: true,
    builder: (s) => SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ListTile(leading: const Icon(Icons.wifi_tethering), title: const Text('Nearby'), subtitle: const Text('Only radios that hear yours directly'), onTap: () => Navigator.pop(s, false)),
          ListTile(leading: const Icon(Icons.public), title: const Text('Everyone'), subtitle: const Text('Repeaters pass it on. Use it rarely: it keeps the whole network busy'), onTap: () => Navigator.pop(s, true)),
        ],
      ),
    ),
  );
  if (far != null && c.mounted) await attempt(c, () => _radio.advertise(far: far), done: 'Sent.');
}

class SettingsTab extends StatelessWidget {
  const SettingsTab({super.key});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: everything(),
    builder: (context, _) {
      final l = Look.of(context);
      final s = _link.status;
      final on = _radio.isOn, hop = on && _link.isHopCell && s != null;
      final tower = hop && s.isTower;
      final name = tower ? s.tower : (_radio.myName.isEmpty ? _radio.last?.name ?? '' : _radio.myName);
      final battery = hop && s.millivolts > 0 ? 'Battery ${(s.millivolts / 1000).toStringAsFixed(2)} V' : (_radio.millivolts ?? 0) == 0 ? '' : 'Battery ${(_radio.millivolts! / 1000).toStringAsFixed(2)} V';
      Widget act(IconData i, String t, String about, VoidCallback f) => PanelRow(leading: Icon(i, color: l.ink), title: t, about: about, trailing: Icon(Icons.chevron_right, color: l.soft), onTap: f);
      Widget row(IconData i, String t, String about, Widget to) => act(i, t, about, () => goTo(context, to));
      final me = _radio.self;
      final set = _link.devices.where((d) => d.current.isNotEmpty).map((d) => d.title.replaceAll(RegExp(r' \(.*'), '')).toList();
      return SafeArea(
        bottom: false,
        child: ListView(
          padding: const EdgeInsets.only(bottom: 24),
          children: [
            const TabTop('Settings'),
            const Padding(padding: EdgeInsets.fromLTRB(16, 0, 16, 20), child: EmergencyButton()),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (name.isNotEmpty) ...[Text(name, maxLines: 2, overflow: TextOverflow.ellipsis, style: smallTitle(context).copyWith(fontSize: 24)), const SizedBox(height: 12)],
                  if (!on) ...[
                    Text(_radio.state == LinkState.connecting ? 'Connecting...' : 'No radio connected', style: smallTitle(context)),
                    Text('Your saved messages are still here.', style: softText(context, 16)),
                    const SizedBox(height: 14),
                    FilledButton.icon(onPressed: () => findRadio(context), icon: const Icon(Icons.bluetooth_searching), label: const Text('Connect a radio')),
                  ] else
                    Flex(
                      direction: bigLetters(context) ? Axis.vertical : Axis.horizontal,
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: bigLetters(context) ? CrossAxisAlignment.start : CrossAxisAlignment.end,
                      children: [
                        if (!tower) ...[Semantics(label: '${hop ? _link.bars : _radio.signal.$1} of 5 bars', child: Bars(hop ? _link.bars : _radio.signal.$1, height: 92, color: !hop || _link.hasKey ? l.ok : l.red)), const SizedBox.square(dimension: 20)],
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
            if (_link.recordings.any((r) => r.complete)) Panel(children: [row(Icons.mic_none, 'Voice messages', 'All of them in one list', const RecordingsScreen())]),
            if (hop)
              Panel(children: [
                row(Icons.cell_tower, 'Test a tower spot', 'HaLow, LoRa and Bluetooth strength', const PlacementScreen()),
                if (!tower) row(Icons.format_list_numbered, 'Ready-made messages', _link.ready.isEmpty ? 'For the rotary switch and send button' : '${_link.ready.length} on the rotary switch', const ReadyScreen()),
                row(Icons.cable, 'Pins and sensors', set.isEmpty ? 'Lights, beeper, buttons, sensors' : set.join(', '), const DevicesScreen()),
                row(Icons.vpn_key_outlined, 'Network access', tower ? 'Owner, requests and bans' : 'Your key, name and level', const AccessScreen()),
                row(Icons.tune, tower ? 'All tower settings' : 'All radio settings', 'Everything else it can be set to', const DeviceScreen()),
              ]),
            if (hop) const SizedBox(height: 14),
            if (on && !tower && me != null) ...[
              Panel(children: [
                act(Icons.badge_outlined, 'Name', me.name, () => unawaited(_name(context))),
                act(Icons.cell_tower, 'LoRa', '${loraWords(me)}, ${me.power} dBm', () => goTo(context, const LoraScreen())),
                act(Icons.place_outlined, 'Position', _radio.hasPlace ? '${me.lat.toStringAsFixed(5)}, ${me.lon.toStringAsFixed(5)}' : 'Not set', () => goTo(context, const PlaceScreen())),
                if (!hop) act(Icons.tune, 'All radio settings', 'Everything this radio can be set to', () => goTo(context, const RadioSettingsScreen())),
                act(Icons.campaign_outlined, 'Tell others you are here', 'Sends your name over LoRa', () => unawaited(sayHello(context))),
                act(Icons.restart_alt, 'Restart the radio', _radio.about?.board ?? '', () => unawaited(_restart(context))),
              ]),
              const SizedBox(height: 14),
            ],
            Panel(children: [
              row(Icons.notifications_outlined, 'Notifications', noticesInWords(), const NoticesScreen()),
              row(Icons.system_update_alt, 'Updates', hop && (s.updateWaiting || s.updateReady) ? 'A newer version is waiting' : 'App and firmware', const UpdatesScreen()),
              if (hop) row(Icons.terminal, 'Command line', 'Everything the radio can do', const CommandScreen()),
              row(Icons.bug_report_outlined, 'Report a problem', 'Sends a log to GitHub', const ReportScreen()),
            ]),
            if (on)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
                child: OutlinedButton.icon(onPressed: () => unawaited(_radio.disconnect(stay: true)), icon: const Icon(Icons.link_off), label: const Text('Disconnect')),
              ),
            Padding(padding: const EdgeInsets.fromLTRB(16, 10, 16, 0), child: TextButton(onPressed: () => showLicensePage(context: context, applicationName: 'HopCell'), child: const Text('Licences'))),
          ],
        ),
      );
    },
  );
}

/// Everyone on one network needs the same settings.
class LoraScreen extends StatefulWidget {
  const LoraScreen({super.key});
  @override
  State<LoraScreen> createState() => _LoraScreenState();
}

class _LoraScreenState extends State<LoraScreen> {
  static const _widths = [7800, 10400, 15600, 20800, 31250, 41700, 62500, 125000, 250000, 500000];
  late final SelfInfo _was = _radio.self!;
  late final _mhz = TextEditingController(text: (_was.khz / 1000).toStringAsFixed(3)), _power = TextEditingController(text: '${_was.power}');
  late int _width = _was.bandwidth, _spreading = _was.spreading, _coding = _was.coding;

  @override
  void dispose() {
    _mhz.dispose();
    _power.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final mhz = double.tryParse(_mhz.text.trim().replaceAll(',', '.')), power = int.tryParse(_power.text.trim());
    if (mhz == null || mhz < 150 || mhz > 2500) return say(context, 'That is not a frequency in MHz.');
    if (power == null || power < -9 || power > _was.maxPower) return say(context, 'The power is -9 to ${_was.maxPower} dBm.');
    final khz = (mhz * 1000).round(), now = _radio.self ?? _was;
    final ok = await attempt(context, () async {
      if (khz != now.khz || _width != now.bandwidth || _spreading != now.spreading || _coding != now.coding) await _radio.setLora(khz, _width, _spreading, _coding);
      if (power != now.power) await _radio.setPower(power);
    }, done: 'Saved in the radio.');
    if (ok && mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('LoRa')),
    body: SafeArea(
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text('Everyone on a network needs the same frequency, bandwidth and spreading. Use only what is allowed where you are.', style: softText(context, 15.5)),
          const SizedBox(height: 16),
          TextField(controller: _mhz, keyboardType: const TextInputType.numberWithOptions(decimal: true), decoration: const InputDecoration(labelText: 'Frequency', suffixText: 'MHz')),
          const SizedBox(height: 12),
          _choice('Bandwidth', _width, {..._widths, _width}.toList()..sort(), (v) => '${_plain(v / 1000)} kHz', (v) => _width = v),
          const SizedBox(height: 12),
          _choice('Spreading factor', _spreading, [5, 6, 7, 8, 9, 10, 11, 12], (v) => '$v', (v) => _spreading = v),
          const SizedBox(height: 12),
          _choice('Coding rate', _coding, [5, 6, 7, 8], (v) => '4/$v', (v) => _coding = v),
          const SizedBox(height: 12),
          TextField(controller: _power, keyboardType: const TextInputType.numberWithOptions(signed: true), decoration: InputDecoration(labelText: 'Transmit power, up to ${_was.maxPower}', suffixText: 'dBm')),
          const SizedBox(height: 20),
          FilledButton(onPressed: () => unawaited(_save()), child: const Text('Save')),
        ],
      ),
    ),
  );

  Widget _choice(String label, int now, List<int> all, String Function(int) words, void Function(int) set) => DropdownButtonFormField<int>(
    initialValue: all.contains(now) ? now : null,
    isExpanded: true,
    decoration: InputDecoration(labelText: label),
    items: [for (final v in all) DropdownMenuItem(value: v, child: Text(words(v)))],
    onChanged: (v) => set(v ?? now),
  );
}

class PlaceScreen extends StatefulWidget {
  const PlaceScreen({super.key});
  @override
  State<PlaceScreen> createState() => _PlaceScreenState();
}

class _PlaceScreenState extends State<PlaceScreen> {
  late final SelfInfo _was = _radio.self!;
  late final _place = TextEditingController(text: _radio.hasPlace ? '${_was.lat.toStringAsFixed(5)}, ${_was.lon.toStringAsFixed(5)}' : '');
  late bool _share = _was.sharePlace != 0;

  @override
  void dispose() {
    _place.dispose();
    super.dispose();
  }

  Future<void> _save({bool clear = false}) async {
    final p = clear ? [0.0, 0.0] : _place.text.split(',').map((x) => double.tryParse(x.trim())).toList();
    if (p.length != 2 || p[0] == null || p[1] == null || p[0]!.abs() > 90 || p[1]!.abs() > 180) return say(context, 'Write it as two numbers: 51.01000, -104.00000');
    final ok = await attempt(context, () => _radio.setPlace(p[0]!, p[1]!, share: !clear && _share), done: clear ? 'Position removed.' : 'Saved in the radio.');
    if (ok && mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Position')),
    body: SafeArea(
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          TextField(controller: _place, decoration: const InputDecoration(labelText: 'Latitude, longitude', hintText: '51.01000, -104.00000')),
          const SizedBox(height: 8),
          Text('On the Map tab you can hold your finger on a place to put it here.', style: softText(context, 15.5)),
          if (_link.isHopCell)
            Padding(padding: const EdgeInsets.symmetric(vertical: 12), child: Text('Goes out when you tell others you are here, and to the admins in an emergency.', style: softText(context, 15.5)))
          else
            SwitchListTile(contentPadding: EdgeInsets.zero, title: const Text('Share it with others'), subtitle: const Text('Everyone who hears your radio can see it on their map'), value: _share, onChanged: (v) => setState(() => _share = v)),
          const SizedBox(height: 12),
          FilledButton(onPressed: () => unawaited(_save()), child: const Text('Save')),
          if (_radio.hasPlace) TextButton(onPressed: () => unawaited(_save(clear: true)), child: const Text('Remove my position')),
        ],
      ),
    ),
  );
}
