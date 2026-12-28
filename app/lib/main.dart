// Where the app starts: it loads what was saved, starts the notifications, and shows the first screen.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

import 'air.dart';
import 'boxes.dart';
import 'connect.dart';
import 'home.dart';
import 'link.dart';
import 'look.dart';
import 'map_things.dart';
import 'message_tools.dart';
import 'networks.dart';
import 'notices.dart';
import 'old.dart';
import 'place.dart';
import 'range.dart';
import 'safety.dart';
import 'signal_map.dart';

final _link = HopCellLink.instance;
final _radio = _link.radio;

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  addFontLicence();
  await _radio.load();
  await _link.attach();
  Notices.start();
  PhoneGps.instance.start();
  Air.instance.start();
  Boxes.instance.start();
  Networks.instance.start();
  Later.instance.start();
  MapThings.instance.start();
  CheckIns.instance.start();
  Links.instance.start();
  LoraScan.instance.start();
  SosFollow.instance.start();
  SignalMap.instance.begin();
  unawaited(bringOld(_radio));
  _radio.reconnect();
  runApp(const HopCellApp());
}

class HopCellApp extends StatefulWidget {
  const HopCellApp({super.key});
  @override
  State<HopCellApp> createState() => _HopCellAppState();
}

class _HopCellAppState extends State<HopCellApp> {
  late final AppLifecycleListener _life;

  @override
  void initState() {
    super.initState();
    _life = AppLifecycleListener(onResume: _resume, onHide: () => unawaited(_radio.saved.write()));
    WidgetsBinding.instance.addPostFrameCallback((_) => unawaited(Notices.first()));
  }

  void _resume() {
    Notices.seen();
    PhoneGps.instance.again();
    _radio.reconnect();
  }

  @override
  void dispose() {
    _life.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'HopCell',
    navigatorKey: pages,
    builder: (_, screen) => WithTabs(screen!),
    debugShowCheckedModeBanner: false,
    theme: hopTheme(Look.day),
    darkTheme: hopTheme(Look.night),
    localizationsDelegates: GlobalMaterialLocalizations.delegates, // dates the way this phone writes them
    supportedLocales: const [Locale('en', 'CA'), Locale('en', 'US'), Locale('en', 'GB'), Locale('en')],
    home: _radio.last == null ? const FindRadioScreen() : const HopShell(),
  );
}
