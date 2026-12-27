import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

import 'channels.dart';
import 'chat.dart';
import 'connect.dart';
import 'home.dart';
import 'link.dart';
import 'look.dart';
import 'radio/radio.dart';

final _link = HopCellLink.instance;
final _radio = _link.radio;
final _pages = GlobalKey<NavigatorState>();

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  addFontLicence();
  await _radio.load();
  await _link.attach();
  _Notices.start();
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
    _life = AppLifecycleListener(onResume: _radio.reconnect, onHide: () => unawaited(_radio.saved.write()));
    WidgetsBinding.instance.addPostFrameCallback((_) => unawaited(_Notices.first()));
  }

  @override
  void dispose() {
    _life.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'HopCell',
    navigatorKey: _pages,
    debugShowCheckedModeBanner: false,
    theme: hopTheme(Look.day),
    darkTheme: hopTheme(Look.night),
    localizationsDelegates: GlobalMaterialLocalizations.delegates, // dates the way this phone writes them
    supportedLocales: const [Locale('en', 'CA'), Locale('en', 'US'), Locale('en', 'GB'), Locale('en')],
    home: _radio.last == null ? const FindRadioScreen() : const HopShell(),
  );
}

/// Notifications, and keeping the radio connected while the app is closed. The other half is Notices.kt.
class _Notices {
  static const _phone = MethodChannel('hopcell/notices');
  static bool _staying = false;

  static Future<T?> _call<T>(String what, [Object? with_]) async {
    try {
      return await _phone.invokeMethod<T>(what, with_);
    } catch (e) {
      _link.event('Notification: ${e.runtimeType}');
      return null;
    }
  }

  static void start() {
    _phone.setMethodCallHandler((c) async {
      if (c.method == 'open') _open(c.arguments as String);
    });
    _radio.onMessage = (id, who, text) {
      if (!_radio.choice('notify')) return;
      final group = _radio.channels.where((c) => c.id == id).firstOrNull, person = _radio.contact(id);
      final where = group != null ? channelName(group) : person?.name ?? who;
      unawaited(_call<void>('show', {'where': id, 'title': where, 'text': where == who || who.isEmpty ? inWords(text) : '$who: ${inWords(text)}'}));
    };
    _radio.onRead = (id) => unawaited(_call<void>('clear', id));
    _radio.addListener(() {
      final stay = _radio.isOn || (_staying && _radio.saved.app['stay'] != true);
      if (stay == _staying) return;
      _staying = stay;
      unawaited(_call<void>('stay', stay ? (_radio.last?.name ?? _radio.myName) : null));
    });
  }

  /// The app was started by pressing a notification.
  static Future<void> first() async {
    final id = await _call<String>('opened');
    if (id != null) _open(id);
  }

  static void _open(String id) {
    final person = _radio.contact(id), group = _radio.channels.where((c) => c.id == id).firstOrNull;
    if ((person == null && group == null) || _radio.open == id) return;
    unawaited(_pages.currentState?.push(MaterialPageRoute<void>(builder: (_) => ConversationScreen(person: person, group: group))));
  }
}
