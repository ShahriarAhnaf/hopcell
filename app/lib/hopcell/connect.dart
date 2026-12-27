// The first screen: find a radio and connect to it.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';

import '../connector/meshcore_connector.dart';
import '../helpers/radio_name.dart';
import '../screens/connect_screen.dart';
import '../utils/platform_info.dart';
import 'home.dart';
import 'link.dart';
import 'look.dart';
import 'screens.dart';

int _bars(int rssi) => rssi >= -60 ? 5 : rssi >= -70 ? 4 : rssi >= -80 ? 3 : rssi >= -90 ? 2 : 1;

class FindRadioScreen extends StatefulWidget {
  const FindRadioScreen({super.key});
  @override
  State<FindRadioScreen> createState() => _FindRadioScreenState();
}

class _FindRadioScreenState extends State<FindRadioScreen> {
  final MeshCoreConnector _radio = HopCellLink.instance.connector;
  StreamSubscription<BluetoothAdapterState>? _power;
  bool _off = false, _left = false, _mine = false;
  String? _chosen;

  @override
  void initState() {
    super.initState();
    _radio.addListener(_look);
    _power = FlutterBluePlus.adapterState.listen((s) {
      if (!mounted) return;
      setState(() => _off = s == BluetoothAdapterState.off);
      if (s == BluetoothAdapterState.on) {
        unawaited(_scan());
      } else {
        unawaited(_radio.stopScan());
      }
    }, onError: (Object _) {});
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(tellAboutUpdate(context));
    });
  }

  void _look() {
    if (!mounted) return;
    setState(() {});
    if (!_left && _radio.isConnected && (ModalRoute.of(context)?.isCurrent ?? false)) {
      _left = true;
      unawaited(Navigator.of(context).pushAndRemoveUntil(MaterialPageRoute<void>(builder: (_) => const HopShell()), (_) => false));
    }
  }

  Future<void> _scan() async {
    if (_radio.state != MeshCoreConnectionState.disconnected) return;
    try {
      await _radio.startScan();
    } catch (_) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Allow Bluetooth for HopCell to find your radio.')));
    }
  }

  Future<void> _connect(ScanResult r) async {
    setState(() {
      _chosen = r.device.remoteId.toString();
      _mine = true;
    });
    try {
      await _radio.connect(r.device, displayName: scannedRadioName(r, _radio.lastRadio).name);
    } catch (_) {
      _mine = false;
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('It did not connect. Move closer, check the PIN, and try again.')));
    } finally {
      if (mounted) setState(() => _chosen = null);
    }
  }

  @override
  void dispose() {
    _radio.removeListener(_look);
    unawaited(_power?.cancel());
    final state = _radio.state;
    final drop = _mine && !_left && state == MeshCoreConnectionState.connecting;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (drop) unawaited(_radio.disconnect(manual: true));
      if (_radio.state == MeshCoreConnectionState.scanning) unawaited(_radio.stopScan());
    });
    super.dispose();
  }

  void _other(MeshCoreTransportType t) {
    unawaited(_radio.stopScan());
    unawaited(Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => ConnectScreen(initialTransport: t))));
  }

  @override
  Widget build(BuildContext context) {
    final l = Look.of(context);
    final found = _radio.scanResults;
    final scanning = _radio.state == MeshCoreConnectionState.scanning;
    final busy = _radio.state == MeshCoreConnectionState.connecting;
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
                        trailing: PlatformInfo.isAndroid ? TextButton(onPressed: () => unawaited(FlutterBluePlus.turnOn().catchError((Object _) {})), child: const Text('Turn on')) : null,
                      ),
                    ])
                  else if (found.isNotEmpty)
                    Panel(margin: EdgeInsets.zero, children: [
                      for (final r in found)
                        RadioRow(
                          name: scannedRadioName(r, _radio.lastRadio).name,
                          rssi: r.rssi,
                          connecting: busy && _chosen == r.device.remoteId.toString(),
                          onTap: busy ? null : () => unawaited(_connect(r)),
                        ),
                    ]),
                  const SizedBox(height: 16),
                  if (scanning)
                    Semantics(liveRegion: true, child: Text(found.isEmpty ? 'Looking for radios nearby...' : 'Looking for more radios nearby...', style: softText(context, 16)))
                  else if (!_off && !busy) ...[
                    if (found.isEmpty) Padding(padding: const EdgeInsets.only(bottom: 14), child: Text('No radio found yet.', style: softText(context, 16))),
                    FilledButton.icon(onPressed: () => unawaited(_scan()), icon: const Icon(Icons.bluetooth_searching), label: Text(found.isEmpty ? 'Look for radios' : 'Look again')),
                  ],
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
              child: Builder(
                builder: (context) {
                  final buttons = [
                    if (PlatformInfo.supportsUsbSerial) OutlinedButton.icon(onPressed: () => _other(MeshCoreTransportType.usb), icon: const Icon(Icons.usb), label: const Text('USB cable')),
                    OutlinedButton.icon(onPressed: () => _other(MeshCoreTransportType.tcp), icon: const Icon(Icons.lan_outlined), label: const Text('Network')),
                  ];
                  if (bigLetters(context)) return Column(crossAxisAlignment: CrossAxisAlignment.stretch, spacing: 8, children: buttons);
                  return Row(spacing: 12, children: [for (final b in buttons) Expanded(child: b)]);
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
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
      about: connecting ? 'Connecting...' : hop ? 'HopCell radio or tower' : 'MeshCore radio, LoRa only',
      trailing: connecting ? const SizedBox.square(dimension: 22, child: CircularProgressIndicator(strokeWidth: 2.5)) : Semantics(label: '${_bars(rssi)} of 5 bars', child: Bars(_bars(rssi))),
      onTap: onTap,
    );
  }
}
