// The first screen: find a radio and connect to it.
import 'dart:async';

import 'package:flutter/material.dart';

import 'home.dart';
import 'link.dart';
import 'look.dart';
import 'radio/home.dart';
import 'radio/pipe.dart';
import 'radio/radio.dart';
import 'screens.dart';

/// Opens the first screen over the one that is there.
void findRadio(BuildContext c) => unawaited(Navigator.of(c).push(MaterialPageRoute<void>(builder: (_) => const FindRadioScreen())));

/// Words, not bars: the five bars are only ever the signal between a radio and its tower.
String _distance(int rssi) => rssi >= -65 ? 'very close' : rssi >= -80 ? 'near' : 'far';

class FindRadioScreen extends StatefulWidget {
  /// Tests give their own.
  final Stream<bool>? power;
  final Stream<FoundRadio> Function()? look;
  final Stream<FoundHome> Function()? homes;
  const FindRadioScreen({super.key, this.power, this.look, this.homes});
  @override
  State<FindRadioScreen> createState() => _FindRadioScreenState();
}

class _FindRadioScreenState extends State<FindRadioScreen> {
  final MeshRadio _radio = HopCellLink.instance.radio;
  late final StreamSubscription<bool> _power;
  StreamSubscription<FoundRadio>? _looking;
  Timer? _enough;
  final Map<String, FoundRadio> _found = {};
  bool _off = false, _left = false, _busy = false;
  String? _chosen;

  bool get _scanning => _looking != null;

  @override
  void initState() {
    super.initState();
    _radio.addListener(_look);
    _power = (widget.power ?? Ports.instance.power()).listen((on) {
      if (!mounted) return;
      setState(() => _off = !on);
      on ? _scan() : _stop();
    }, onError: (Object _) {});
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(tellAboutUpdate(context));
    });
  }

  void _look() {
    if (!mounted) return;
    setState(() {});
    if (!_left && _radio.isOn && (ModalRoute.of(context)?.isCurrent ?? false)) {
      _left = true;
      HopShell.open(context, 0);
    }
  }

  void _say(String s) {
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(s)));
  }

  void _scan() {
    if (_scanning || _busy) return;
    final s = (widget.look ?? Ports.instance.look)().listen((r) {
      if (mounted) setState(() => _found[r.address] = r);
    }, onError: (Object e) {
      _stop();
      _say(e is PhoneRefused && e.code == 'off' ? 'Turn on Bluetooth first.' : 'Allow Bluetooth for HopCell to find your radio.');
    });
    setState(() => _looking = s);
    _enough = Timer(const Duration(seconds: 15), _stop);
  }

  void _stop() {
    _enough?.cancel();
    unawaited(_looking?.cancel());
    _looking = null;
    if (mounted) setState(() {});
  }

  Future<void> _connect(LastRadio r) async {
    _stop();
    setState(() {
      _chosen = r.address;
      _busy = true;
    });
    try {
      await _radio.connect(r);
    } on PhoneRefused catch (e) {
      _say(switch (e.code) {
        'pairing' => 'The code was not right, or the radio forgot this phone. In the phone\'s Bluetooth settings, forget the radio, then try again.',
        'permission' => 'Allow it, so HopCell can use your radio.',
        'homeGone' => 'The home radio didn\'t answer. Check that this phone is on the same Wi-Fi, and that the radio is on.',
        'homeFull' => 'The home radio already has 8 people on it.',
        'homeOff' => 'The owner of that radio turned Home Wi-Fi off.',
        'homeSaved' => 'What this phone saved for the home radio can\'t be read.',
        'notARadio' => 'That device is not a radio HopCell can use.',
        _ => 'It did not connect. Move closer and try again.',
      });
    } catch (_) {
      _say('It did not connect. Check that the radio is on, and try again.');
    } finally {
      if (mounted) {
        setState(() {
          _chosen = null;
          _busy = false;
        });
      }
    }
  }

  @override
  void dispose() {
    _radio.removeListener(_look);
    unawaited(_power.cancel());
    _enough?.cancel();
    unawaited(_looking?.cancel());
    super.dispose();
  }

  Future<void> _usb() async {
    List<(String, String)> all;
    try {
      all = await Ports.instance.usbDevices();
    } catch (_) {
      all = const [];
    }
    if (!mounted) return;
    if (all.isEmpty) return _say('No radio found on the USB port. Some cables only charge.');
    if (all.length == 1) return _connect(LastRadio('usb', all.first.$1, all.first.$2));
    final one = await showModalBottomSheet<(String, String)>(
      context: context,
      showDragHandle: true,
      builder: (sheet) => SafeArea(child: Column(mainAxisSize: MainAxisSize.min, children: [for (final d in all) ListTile(leading: const Icon(Icons.usb), title: Text(d.$2), subtitle: Text(d.$1), onTap: () => Navigator.pop(sheet, d))])),
    );
    if (one != null) await _connect(LastRadio('usb', one.$1, one.$2));
  }

  Future<void> _network() async {
    final last = _radio.last;
    final v = await askText(context, 'Radio\'s network address', start: last?.way == 'network' ? last!.address : '', hint: '192.168.1.50:5000', button: 'Connect');
    if (v == null || v.isEmpty) return;
    final address = v.contains(':') ? v : '$v:5000';
    final port = int.tryParse(address.substring(address.lastIndexOf(':') + 1));
    if (port == null || port < 1 || port > 65535) return _say('That is not an address.');
    await _connect(LastRadio('network', address, address));
  }

  /// One radio that everyone in the house shares.
  Future<void> _home() async {
    _stop();
    final h = await showModalBottomSheet<FoundHome>(context: context, showDragHandle: true, isScrollControlled: true, builder: (_) => HomeSheet(find: widget.homes));
    if (h == null || !mounted) return;
    if (h.address.isNotEmpty) return _connect(LastRadio('home', h.address, h.name.isEmpty ? noHomeName : h.name));
    final last = _radio.last;
    final v = await askText(context, 'Home radio\'s address', start: last?.way == 'home' ? last!.address : '', hint: '192.168.1.50', button: 'Connect');
    if (v == null || v.isEmpty) return;
    final address = v.contains(':') ? v : '$v:$homePort';
    final port = int.tryParse(address.substring(address.lastIndexOf(':') + 1));
    if (port == null || port < 1 || port > 65535) return _say('That is not an address.');
    await _connect(LastRadio('home', address, noHomeName));
  }

  @override
  Widget build(BuildContext context) {
    final l = Look.of(context);
    final found = _found.values.toList()..sort((a, b) => b.rssi - a.rssi);
    final scanning = _scanning, busy = _busy;
    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(20, 20, 20, 20),
                children: [
                  if (Navigator.of(context).canPop()) const Align(alignment: Alignment.centerLeft, child: BackButton()),
                  Text('Find your radio', style: bigTitle(context).copyWith(fontSize: 40)),
                  const SizedBox(height: 10),
                  Text('Turn it on and keep it close to your phone.', style: softText(context, 17)),
                  const SizedBox(height: 22),
                  if (_off)
                    Panel(margin: EdgeInsets.zero, children: [
                      PanelRow(
                        leading: Icon(Icons.bluetooth_disabled, color: l.red),
                        title: 'Bluetooth is off',
                        about: 'The app talks to your radio over Bluetooth.',
                        trailing: TextButton(onPressed: () => unawaited(Ports.instance.turnOn().catchError((Object _) {})), child: const Text('Turn on')),
                      ),
                    ])
                  else if (found.isNotEmpty)
                    Panel(margin: EdgeInsets.zero, children: [
                      for (final r in found)
                        RadioRow(
                          name: r.name,
                          rssi: r.rssi,
                          connecting: busy && _chosen == r.address,
                          onTap: busy ? null : () => unawaited(_connect(LastRadio('bluetooth', r.address, r.name))),
                        ),
                    ]),
                  const SizedBox(height: 16),
                  if (scanning)
                    Semantics(liveRegion: true, child: Text(found.isEmpty ? 'Looking for radios nearby...' : 'Looking for more radios nearby...', style: softText(context, 16)))
                  else if (!_off && !busy) ...[
                    if (found.isEmpty) Padding(padding: const EdgeInsets.only(bottom: 14), child: Text('No radio found yet.', style: softText(context, 16))),
                    FilledButton.icon(onPressed: _scan, icon: const Icon(Icons.bluetooth_searching), label: Text(found.isEmpty ? 'Look for radios' : 'Look again')),
                  ],
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
              child: Builder(
                builder: (context) {
                  final buttons = [
                    OutlinedButton.icon(onPressed: busy ? null : () => unawaited(_usb()), icon: const Icon(Icons.usb), label: const Text('USB cable')),
                    OutlinedButton.icon(onPressed: busy ? null : () => unawaited(_network()), icon: const Icon(Icons.lan_outlined), label: const Text('Network')),
                  ];
                  final home = OutlinedButton.icon(onPressed: busy ? null : () => unawaited(_home()), icon: const Icon(Icons.home_outlined), label: const Text('Home Wi-Fi'));
                  return Column(crossAxisAlignment: CrossAxisAlignment.stretch, spacing: 8, mainAxisSize: MainAxisSize.min, children: [
                    home,
                    if (bigLetters(context)) ...buttons else Row(spacing: 12, children: [for (final b in buttons) Expanded(child: b)]),
                  ]);
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The home radios on this Wi-Fi. An empty address: the person wants to type it.
class HomeSheet extends StatefulWidget {
  final Stream<FoundHome> Function()? find;
  const HomeSheet({super.key, this.find});
  @override
  State<HomeSheet> createState() => _HomeSheetState();
}

class _HomeSheetState extends State<HomeSheet> {
  final _found = <FoundHome>[];
  StreamSubscription<FoundHome>? _sub;
  bool _looking = true;

  @override
  void initState() {
    super.initState();
    _look();
  }

  void _look() {
    unawaited(_sub?.cancel());
    _found.clear();
    _looking = true;
    _sub = (widget.find ?? findHomes)().listen((h) => setState(() => _found.add(h)), onDone: () => setState(() => _looking = false));
  }

  @override
  void dispose() {
    unawaited(_sub?.cancel());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SafeArea(
    child: SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(padding: const EdgeInsets.fromLTRB(16, 0, 16, 4), child: Text('Home Wi-Fi', style: smallTitle(context))),
          Padding(padding: const EdgeInsets.fromLTRB(16, 0, 16, 8), child: Text('One radio for everyone in the house, each with their own name. Its owner turns this on in Settings > Home Wi-Fi.', style: softText(context, 15.5))),
          for (final h in _found) ListTile(leading: const Icon(Icons.home_outlined), title: Text(h.name.isEmpty ? noHomeName : h.name), subtitle: Text(h.address.split(':').first), onTap: () => Navigator.pop(context, h)),
          if (_looking)
            const ListTile(leading: SizedBox.square(dimension: 24, child: CircularProgressIndicator(strokeWidth: 2.5)), title: Text('Looking on this Wi-Fi...'))
          else
            ListTile(leading: const Icon(Icons.refresh), title: Text(_found.isEmpty ? 'None found. Look again' : 'Look again'), subtitle: _found.isEmpty ? const Text('This phone has to be on the same Wi-Fi as the radio') : null, onTap: () => setState(_look)),
          ListTile(leading: const Icon(Icons.keyboard_outlined), title: const Text('Type its address'), onTap: () => Navigator.pop(context, const FoundHome('', ''))),
        ],
      ),
    ),
  );
}

class RadioRow extends StatelessWidget {
  final String name;
  final int rssi;
  final bool connecting;
  final VoidCallback? onTap;
  const RadioRow({super.key, required this.name, required this.rssi, this.connecting = false, this.onTap});
  @override
  Widget build(BuildContext context) {
    final hop = name.toLowerCase().contains('hopcell');
    return PanelRow(
      leading: HexIcon(hop ? Icons.cell_tower : Icons.settings_input_antenna, color: hop ? null : Look.of(context).soft),
      title: name.isEmpty ? 'Unnamed radio' : name,
      about: connecting ? 'Connecting...' : '${hop ? 'HopCell radio or tower' : 'MeshCore radio, LoRa only'}, ${_distance(rssi)}',
      trailing: connecting ? const SizedBox.square(dimension: 22, child: CircularProgressIndicator(strokeWidth: 2.5)) : Icon(Icons.chevron_right, color: Look.of(context).soft),
      onTap: onTap,
    );
  }
}
