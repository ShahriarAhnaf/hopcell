// Opens every HopCell screen with a pretend radio, so a crash is caught before anyone installs it.
// The pictures are used in the wiki. Everything in them is made up.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:meshcore_open/connector/meshcore_connector.dart';
import 'package:meshcore_open/hopcell/link.dart';
import 'package:meshcore_open/hopcell/screens.dart';
import 'package:meshcore_open/theme/mesh_theme.dart';
import 'package:package_info_plus/package_info_plus.dart';

class PretendRadio extends MeshCoreConnector {
  final frames = StreamController<Uint8List>.broadcast(sync: true);
  final sent = <List<int>>[];
  bool on = true;
  @override
  Stream<Uint8List> get receivedFrames => frames.stream;
  @override
  bool get isConnected => on;
  @override
  Uint8List? get selfPublicKey => Uint8List(32);

  void say(List<int> f) => frames.add(Uint8List.fromList(f));
  void text(int code, String s) => say([code, ...utf8.encode(s)]);

  @override
  Future<void> sendFrame(Uint8List data, {String? channelSendQueueId, bool expectsGenericAck = false, bool waitForGenericAck = false}) async {
    sent.add(data);
    scheduleMicrotask(() {
      switch (data[0]) {
        case 0xC1:
          final line = utf8.decode(data.sublist(1));
          if (line == 'requests') {
            text(0xD1, 'K7QF-2M9X  key ${'a1' * 32}  tag ${'b2' * 16}  "Sam"  ""');
            text(0xD1, '1 waiting');
          }
          if (line == 'join') text(0xD1, 'Asking the nearest tower now. Your code is K7QF-2M9X');
        case 0xC4:
          for (final (m, q, rssi, snr, age, id, name) in [
            (1, 3, -66, 112, 2, 'aabbccddeeff', 'Hilltop'),
            (1, 1, -91, 20, 9, 'aabbccddee01', ''),
            (2, 3, -78, 38, 4, '3f', 'Water tower repeater'),
            (2, 1, -118, -14, 41, '9c', ''),
            (3, 3, -52, 127, 1, 'phone', 'This phone'),
          ]) {
            say([0xDA, m, q, rssi & 255, snr & 255, age, 0, ...utf8.encode(id), 0, ...utf8.encode(name)]);
          }
        case 0xC7:
          _devices();
      }
      say([0xDF, data[0], 1]);
    });
  }

  void _devices() {
    for (final d in [
      'led|Light (LED)|pin||led 47',
      'beeper|Beeper|pin||beeper 48',
      'emergency|Emergency button|pin||emergency 21',
      'talk|Talk button|pin||',
      'switch|Rotary switch|position 1,position 2,position 3,position 4||switch 38 39 40 41',
      'battery|Battery voltage (lithium-ion)|pin|divider|battery 1 200',
      'lora|LoRa radio (MeshCore KISS modem)|receive,send||lora 17 18',
      'bme280|Temperature, humidity and pressure (BME280)|data,clock||bme280 8 9',
    ]) {
      say([0xD8, 0, ...utf8.encode(d)]);
    }
    say([0xD8, 0xFF, ...utf8.encode('1,2,7,8,9,15,16,17,18,21,38,39,40,41,42,47,48')]);
    for (final (n, type, to, words) in [(1, 1, 'Public', 'I made it to camp'), (2, 1, 'Public', 'Running late'), (3, 2, 'Family', 'Please come and get me'), (4, 4, 'Public', 'Testing over LoRa')]) {
      say([0xD8, n, type, ...utf8.encode(to), 0, ...utf8.encode(words)]);
    }
  }

  void status({required bool tower, bool connected = true}) {
    say([0xD0, 1, (connected ? 1 : 0) | 2 | 4 | 8 | 16 | 64, tower ? 0xFF : 5, 87, 1, 0, 0, 0, 0xA0, 0x0F, 0, ...utf8.encode('Hilltop'), 0, ...utf8.encode('4 C, 61% humidity')]);
  }
}

Future<void> font(String family, String path) async {
  final f = File(path);
  if (!f.existsSync()) return;
  await (FontLoader(family)..addFont(Future.value(ByteData.sublistView(f.readAsBytesSync())))).load();
}

void main() {
  final radio = PretendRadio();
  final folder = Directory.systemTemp.createTempSync('hopcell');

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    PackageInfo.setMockInitialValues(appName: 'HopCell', packageName: 'io.github.bclml.hopcell', version: '1.0.0', buildNumber: '1', buildSignature: '');
    final m = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    m.setMockMethodCallHandler(const MethodChannel('plugins.flutter.io/path_provider'), (_) async => folder.path);
    m.setMockMethodCallHandler(const MethodChannel('com.llfbandit.record/messages'), (_) async => null);
    await font('Inter', 'assets/fonts/Inter.ttf');
    await font('JetBrains Mono', 'assets/fonts/JetBrainsMono.ttf');
    final flutter = Platform.environment['FLUTTER_ROOT'];
    if (flutter != null) await font('MaterialIcons', '$flutter/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf');
    HopCellLink.instance.attach(radio);
    radio.say([13, ...utf8.encode('HopCell')]);
  });

  Future<void> open(WidgetTester tester, Widget screen, String picture, {Future<void> Function()? then}) async {
    HopCellLink.instance.attach(radio);  // in this test's own clock
    tester.view.physicalSize = const Size(1080, 2160);
    tester.view.devicePixelRatio = 2.6;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(debugShowCheckedModeBanner: false, theme: MeshTheme.light(), home: screen));
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));
    if (then != null) await then();
    expect(tester.takeException(), isNull);
    await expectLater(find.byType(MaterialApp), matchesGoldenFile('pictures/$picture.png'));
    // Scroll to the end, to build everything.
    final list = find.byType(Scrollable);
    if (list.evaluate().isNotEmpty) await tester.drag(list.first, const Offset(0, -3000));
    await tester.pump(const Duration(seconds: 1));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 10));
  }

  void meter(int registration, bool key, int method, int bars, int rssi) => radio.say([0xDB, registration, key ? 1 : 0, method, bars, rssi & 255]);

  for (final tower in [false, true]) {
    final kind = tower ? 'tower' : 'radio';
    group(kind, () {
      setUp(() {
        radio.status(tower: tower);
        meter(0, true, 1, 4, -71);
        radio._devices();
      });
      testWidgets('home', (t) => open(t, const HopCellHome(), '$kind-home'));
      testWidgets('access', (t) => open(t, const AccessScreen(), '$kind-access'));
      testWidgets('pins', (t) => open(t, const DevicesScreen(), '$kind-pins'));
      testWidgets('updates', (t) => open(t, const UpdatesScreen(), '$kind-updates'));
    });
  }
  testWidgets('placement test', (t) async {
    radio.status(tower: true);
    await open(t, const PlacementScreen(), 'placement');
    expect(HopCellLink.instance.heard.length, 5);
  });
  testWidgets('requests', (t) => open(t, const RequestsScreen(), 'requests', then: () async => expect(find.text('Code K7QF-2M9X'), findsOneWidget)));
  testWidgets('talk', (t) async {
    radio.status(tower: false);
    await open(t, const TalkScreen(), 'talk');
  });
  testWidgets('recordings', (t) => open(t, const RecordingsScreen(), 'recordings'));
  testWidgets('ready-made messages', (t) => open(t, const ReadyScreen(), 'messages'));
  testWidgets('command line', (t) => open(t, const CommandScreen(), 'commands'));
  testWidgets('report', (t) => open(t, const ReportScreen(), 'report'));

  Widget bar() => const Scaffold(body: Align(alignment: Alignment.topRight, child: Padding(padding: EdgeInsets.all(24), child: TowerSignal())));
  testWidgets('bars, registered', (t) async {
    radio.status(tower: false);
    meter(0, true, 1, 4, -71);
    await open(t, bar(), 'signal-registered', then: () async {
      await t.tap(find.byType(TowerSignal));
      await t.pump(const Duration(seconds: 1));
      await t.pump(const Duration(seconds: 1));
      expect(find.text('Registered'), findsOneWidget);
      expect(find.text('Ask for a key'), findsNothing);
    });
  });
  testWidgets('bars, not registered', (t) async {
    radio.status(tower: false, connected: false);
    meter(6, false, 2, 2, -112);
    await open(t, bar(), 'signal-not-registered', then: () async {
      await t.tap(find.byType(TowerSignal));
      await t.pump(const Duration(seconds: 1));
      await t.pump(const Duration(seconds: 1));
      expect(find.text('Not registered'), findsOneWidget);
      expect(find.text('Ask for a key'), findsOneWidget);
    });
  });
  testWidgets('ask for a key', (t) async {
    radio.status(tower: false, connected: false);
    meter(5, false, 1, 0, 0);
    HopCellLink.instance.attach(radio);
    await t.pumpWidget(MaterialApp(home: bar()));
    await t.tap(find.byType(TowerSignal));
    await t.pump(const Duration(seconds: 1));
    await t.pump(const Duration(seconds: 1));
    await t.tap(find.text('Ask for a key'));
    await t.pump(const Duration(seconds: 1));
    await t.pump(const Duration(seconds: 1));
    expect(find.textContaining('K7QF-2M9X'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 10));
  });

  test('a long command goes in parts, in order', () async {
    radio.sent.clear();
    final line = 'setup ${'ab' * 300}';
    await HopCellLink.instance.command(line);
    expect(radio.sent.every((f) => f.length <= 161), isTrue);
    expect(radio.sent.sublist(0, radio.sent.length - 1).every((f) => f[0] == 0xCB), isTrue);
    expect(radio.sent.last[0], 0xC1);
    expect(utf8.decode([for (final f in radio.sent) ...f.skip(1)]), line);
  });
  test('damaged frames are ignored', () {
    for (var code = 0xC0; code < 0xE0; code++) {
      for (var n = 0; n < 60; n++) {
        radio.say([code, ...List.filled(n, n * 7 & 255)]);
      }
    }
  });
}
