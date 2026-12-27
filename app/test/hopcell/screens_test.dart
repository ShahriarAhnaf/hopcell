// Opens every HopCell screen with a pretend radio, so a crash is caught before anyone installs it.
// The pictures are used in the wiki. Everything in them is made up.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:image/image.dart' as img;
import 'package:meshcore_open/connector/meshcore_connector.dart';
import 'package:meshcore_open/hopcell/chat.dart';
import 'package:meshcore_open/hopcell/connect.dart';
import 'package:meshcore_open/hopcell/data_dot.dart';
import 'package:meshcore_open/hopcell/files.dart';
import 'package:meshcore_open/hopcell/update.dart';
import 'package:meshcore_open/hopcell/home.dart';
import 'package:meshcore_open/hopcell/link.dart';
import 'package:meshcore_open/hopcell/map.dart';
import 'package:meshcore_open/hopcell/screens.dart';
import 'package:meshcore_open/l10n/app_localizations.dart';
import 'package:meshcore_open/models/channel.dart';
import 'package:meshcore_open/models/channel_message.dart';
import 'package:meshcore_open/models/contact.dart';
import 'package:meshcore_open/models/message.dart';
import 'package:meshcore_open/theme/mesh_theme.dart';
import 'package:package_info_plus/package_info_plus.dart';

final now = DateTime.now();
DateTime ago(int minutes) => now.subtract(Duration(minutes: minutes));
Uint8List key(int n) => Uint8List.fromList(List.filled(32, n));
Contact person(int n, String name, {int type = 1, double? lat, double? lon, int heard = 5}) =>
    Contact(publicKey: key(n), name: name, type: type, pathLength: 0, path: Uint8List(0), latitude: lat, longitude: lon, lastSeen: ago(heard));
Message direct(String text, int minutes, {bool mine = false, MessageStatus status = MessageStatus.delivered}) =>
    Message(senderKey: key(1), text: text, timestamp: ago(minutes), isOutgoing: mine, status: status);
ChannelMessage inGroup(String who, String text, int minutes, {bool mine = false}) =>
    ChannelMessage(senderName: who, text: text, timestamp: ago(minutes), isOutgoing: mine, status: ChannelMessageStatus.sent);

class PretendRadio extends MeshCoreConnector {
  final frames = StreamController<Uint8List>.broadcast(sync: true);
  final sent = <List<int>>[];
  bool on = true;
  bool empty = false;
  final texts = <String>[];
  final people = [
    person(1, 'Robin', lat: 51.04, lon: -104.02),
    person(2, 'Sam Field', lat: 50.98, lon: -103.92, heard: 50),
    person(3, 'Alex', heard: 3000),
    person(4, 'Ridge', type: 2, lat: 51.08, lon: -103.9),
    person(5, 'Hilltop', type: 2, lat: 51.0, lon: -104.1),
  ];
  final groups = [
    Channel(index: 0, name: 'Public', psk: Channel.parsePskHex(Channel.publicChannelPsk)),
    Channel(index: 8, name: 'Public', psk: Uint8List.fromList(List.filled(16, 2))),
    Channel(index: 9, name: 'Family', psk: Uint8List.fromList(List.filled(16, 3)), unreadCount: 2),
    Channel(index: 10, name: '#hiking', psk: Uint8List.fromList(List.filled(16, 4))),
  ];
  @override
  List<Contact> get contacts => empty ? [] : people;
  @override
  List<Channel> get channels => empty ? [] : groups;
  @override
  Contact? getContactByPubKeyHex(String hex) => people.where((c) => c.publicKeyHex == hex).firstOrNull;
  @override
  List<Message> getMessages(Contact contact) => contact.name != 'Robin'
      ? []
      : [
          direct('Are you up at the lake yet?', 42),
          direct('Just got here. Water is calm, no wind.', 40, mine: true),
          direct('Nice. We leave in ten minutes, and it is about an hour from the junction if the road is dry.', 38),
          direct('m:51.04,-104.02|Boat launch|', 37),
          direct('See you at the launch', 3, mine: true, status: MessageStatus.sent),
          direct('Bring the blue rope', 2, mine: true, status: MessageStatus.failed),
        ];
  @override
  List<ChannelMessage> getChannelMessages(Channel channel) => switch (channel.index) {
    9 => [inGroup('Sam Field', 'Supper is at six', 70), inGroup('Robin', 'We will be there', 66), inGroup('Me', 'Me too', 65, mine: true)],
    8 => [inGroup('Alex', 'Road is open past the bridge', 12)],
    _ => [],
  };
  @override
  Future<List<Message>> loadOlderMessages(String contactKeyHex, {int count = 50}) async => [];
  @override
  Future<List<ChannelMessage>> loadOlderChannelMessages(int channelIndex, {int count = 50}) async => [];
  @override
  int getUnreadCountForContact(Contact contact) => contact.name == 'Robin' ? 1 : 0;
  @override
  int getUnreadCountForChannel(Channel channel) => channel.unreadCount;
  @override
  int getTotalUnreadCount() => 3;
  @override
  String? get selfName => 'Jordan';
  @override
  int? get batteryPercent => 82;
  @override
  Future<void> sendMessage(Contact contact, String text, {String? originalText, String? translatedLanguageCode, String? translationModelId}) async => texts.add(text);
  @override
  double? get selfLatitude => empty ? null : 51.01;
  @override
  double? get selfLongitude => empty ? null : -104.0;
  @override
  MeshCoreConnectionState get state => on ? MeshCoreConnectionState.connected : MeshCoreConnectionState.disconnected;
  @override
  List<ScanResult> get scanResults => [
    for (final (id, name, rssi) in [('AA:01', 'HopCell Jordan', -58), ('AA:02', 'HopCell Hilltop', -79), ('AA:03', 'MeshCore-3F9A', -88)])
      ScanResult(
        device: BluetoothDevice.fromId(id),
        advertisementData: AdvertisementData(advName: name, txPowerLevel: null, appearance: null, connectable: true, manufacturerData: const {}, serviceData: const {}, serviceUuids: const []),
        rssi: rssi,
        timeStamp: now,
      ),
  ];
  @override
  Future<void> startScan({Duration timeout = const Duration(seconds: 10)}) async {}
  @override
  Future<void> stopScan() async {}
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
        case 0xCC || 0xCD || 0xC9:
          _files(data);
          if (data[0] == 0xCD) return;
      }
      say([0xDF, data[0], 1]);
    });
  }

  // A file going to the radio, and one waiting there for the phone.
  bool takesFiles = true;
  List<int> _token = [];
  int _size = 0;
  final uploaded = <int>[];
  Uint8List waiting = Uint8List(0);
  int skip = 0; // parts to lose
  void offer(int id, String name) => say([0xDD, ...List.filled(8, id), ...key(1), 255, 0, 0, 0, 0x60, waiting.length & 255, waiting.length >> 8 & 255, waiting.length >> 16, 0, ...utf8.encode(name)]);

  void _files(Uint8List f) {
    if (f[0] == 0xCC) {
      _token = f.sublist(1, 9);
      _size = f[42] | f[43] << 8 | f[44] << 16;
      uploaded.clear();
    } else if (f[0] == 0xCD) {
      uploaded.addAll(f.sublist(5));
      if (uploaded.length == _size) say([0xD7, ..._token, ...List.filled(8, takesFiles ? 0x77 : 0)]);
    } else if (f.length == 14) {
      var at = f[9] | f[10] << 8 | f[11] << 16;
      for (var i = 0; i < f[13] && at < waiting.length; i++, at += 150) {
        if (skip > 0 && --skip == 0) continue;
        say([0xDE, ...f.sublist(1, 9), at & 255, at >> 8 & 255, at >> 16, 0, ...waiting.sublist(at, at + 150 > waiting.length ? waiting.length : at + 150)]);
      }
    }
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
    say([0xD0, 1, (connected ? 1 : 0) | 2 | 4 | 8 | 16 | 64, tower ? 0xFF : 5, 87, 2, 0, 0, 0, 0xA0, 0x0F, 0, ...utf8.encode('Hilltop'), 0, ...utf8.encode('4 C, 61% humidity')]);
  }
}

void _nothing(int _) {}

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
    for (final (family, file) in [('Barlow', 'Barlow'), ('Barlow Semi Condensed', 'BarlowSemiCondensed')]) {
      final f = FontLoader(family);
      for (final w in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
        f.addFont(Future.value(ByteData.sublistView(File('assets/fonts/$file-$w.ttf').readAsBytesSync())));
      }
      await f.load();
    }
    await font('Inter', 'assets/fonts/Inter.ttf');
    await font('JetBrains Mono', 'assets/fonts/JetBrainsMono.ttf');
    final flutter = Platform.environment['FLUTTER_ROOT'];
    if (flutter != null) await font('MaterialIcons', '$flutter/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf');
    HopCellLink.instance.attach(radio);
    radio.say([13, ...utf8.encode('HopCell')]);
  });

  Future<void> open(WidgetTester tester, Widget screen, String picture, {Future<void> Function()? then, bool dark = false, Size size = const Size(1080, 2160), double text = 1}) async {
    HopCellLink.instance.attach(radio);  // in this test's own clock
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 2.6;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(debugShowCheckedModeBanner: false, theme: dark ? MeshTheme.dark() : MeshTheme.light(), localizationsDelegates: AppLocalizations.localizationsDelegates, supportedLocales: AppLocalizations.supportedLocales, builder: (c, w) => MediaQuery(data: MediaQuery.of(c).copyWith(textScaler: TextScaler.linear(text)), child: w!), home: screen));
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

  // The new screens: day, night, and on a small phone with large letters.
  Widget shell(int tab) => HopShell(tab: tab);
  for (final (kind, dark, size, text) in [('', false, const Size(1080, 2160), 1.0), ('-dark', true, const Size(1080, 2160), 1.0), ('-large', false, const Size(840, 1500), 1.6)]) {
    group('design$kind', () {
      setUp(() {
        radio.on = true;
        radio.empty = false;
        radio.status(tower: false);
        meter(0, true, 1, 4, -71);
        radio._devices();
        final link = HopCellLink.instance;
        link.recordings
          ..clear()
          ..add(Recording(id: '01', idBytes: Uint8List(8), from: key(1), place: 255, seconds: 8, emergency: false, mine: false, sent: ago(4), sound: Uint8List(3), have: 3))
          ..add(Recording(id: '02', idBytes: Uint8List(8), from: key(2), place: 9, seconds: 14, emergency: false, mine: false, sent: ago(6), sound: Uint8List(3), have: 3, state: 3));
        radio.say([0xD9, ...key(1), 1, 1]);
        link.files
          ..clear()
          ..add(SmallFile(id: 'f1', idBytes: Uint8List(8), from: key(1), place: 255, name: 'Trail map.pdf', mine: false, sent: ago(36), content: Uint8List(83000), have: 83000, seen: true))
          ..add(SmallFile(id: 'f2', idBytes: Uint8List(8), from: key(2), place: 9, name: 'Route.gpx', mine: false, sent: ago(7), content: Uint8List(21000), have: 21000, seen: true));
      });
      Future<void> show(WidgetTester t, Widget w, String name, {Future<void> Function()? then}) => open(t, w, '$name$kind', dark: dark, size: size, text: text, then: then);
      testWidgets('connect', (t) async {
        radio.on = false;
        await show(t, const FindRadioScreen(), 'connect', then: () async => expect(find.text('HopCell Hilltop'), findsOneWidget));
        radio.on = true;
      });
      testWidgets('chats', (t) => show(t, shell(0), 'chats', then: () async => expect(find.text('Family'), findsOneWidget)));
      testWidgets('conversation', (t) => show(t, ConversationScreen(person: radio.people.first), 'conversation'));
      testWidgets('group', (t) => show(t, ConversationScreen(group: radio.groups[2]), 'group'));
      testWidgets('talk', (t) => show(t, shell(1), 'talk'));
      testWidgets('map', (t) => show(t, const Scaffold(body: MapTab(ground: SizedBox.expand()), bottomNavigationBar: HopNav(tab: 2, onPick: _nothing)), 'map'));
      testWidgets('radio', (t) => show(t, shell(3), 'radio'));
    });
  }
  testWidgets('no radio, nothing saved', (t) async {
    radio.on = false;
    radio.empty = true;
    for (var i = 0; i < 4; i++) {
      await open(t, i == 2 ? const Scaffold(body: MapTab(ground: SizedBox.expand())) : shell(i), 'empty-$i', then: i != 1 ? null : () async => expect(find.text('Connect a HopCell radio to talk.'), findsOneWidget));
    }
    radio.on = true;
    radio.empty = false;
  });
  testWidgets('HaLow and LoRa are told apart', (t) async {
    radio.status(tower: false);
    expect(RadioLink.all().map((x) => x.ok), [true, true]);
    radio.status(tower: false, connected: false);
    expect(RadioLink.all().map((x) => x.ok), [false, true]);
    expect(RadioLink.all().first.words, 'no tower in range');
    HopCellLink.instance.isHopCell = false;
    expect(RadioLink.all().map((x) => x.ok), [false, true]);
    expect(RadioLink.all().first.words, 'this radio has none');
    HopCellLink.instance.isHopCell = true;
  });
  testWidgets('a message is written, counted and sent', (t) async {
    radio.status(tower: false);
    await t.pumpWidget(MaterialApp(theme: MeshTheme.light(), home: ConversationScreen(person: radio.people.first)));
    await t.pump(const Duration(seconds: 1));
    await t.enterText(find.byType(TextField), 'é' * 67);
    await t.pump();
    expect(find.text('-1'), findsOneWidget);
    await t.tap(find.byTooltip('Send'));
    expect(radio.texts, isEmpty);
    await t.enterText(find.byType(TextField), 'On my way');
    await t.pump();
    await t.tap(find.byTooltip('Send'));
    await t.pump(const Duration(seconds: 1));
    expect(radio.texts, ['On my way']);
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 10));
  });
  group('files', () {
    final link = HopCellLink.instance;
    setUpAll(() => link.attach(radio)); // the last screen test's clock has stopped
    setUp(() {
      radio.status(tower: false);
      link.files.clear();
      radio.sent.clear();
      radio.takesFiles = true;
    });
    final content = Uint8List.fromList(List.generate(maxFile, (i) => i * 7 + i ~/ 251 & 255));
    test('one is sent whole, and its progress is shown', () async {
      expect(await link.sendFile(255, key(1), 'map.pdf', content), isNull);
      expect(radio.uploaded, content);
      expect(link.files.single.state, 5);
      expect(link.sendingFile, isNull);
      radio.say([0xD4, ...List.filled(8, 0x77), 2]);
      expect(link.files.single.state, 2);
    });
    test('it says why one can not go', () async {
      expect(await link.sendFile(255, key(1), '../map', content), isNotNull);
      expect(await link.sendFile(255, key(1), 'map', Uint8List(maxFile + 1)), isNotNull);
      radio.takesFiles = false;
      expect(await link.sendFile(255, key(1), 'map', content), contains('Not sent'));
      radio.status(tower: false, connected: false);
      expect(await link.sendFile(255, key(1), 'map', content), contains('tower in range'));
      expect(link.files, isEmpty);
    });
    test('one is received, even when a part is lost, and confirmed once saved', () async {
      radio.waiting = content;
      radio.skip = 40;
      radio.offer(5, 'photo.jpg');
      for (var i = 0; i < 200 && !radio.sent.any((f) => f[0] == 0xC9 && f.length == 9); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      final f = link.files.single;
      expect(f.content, content);
      expect(f.name, 'photo.jpg');
      expect(link.unseenFiles(255, keyHex(key(1))), 1);
      expect(radio.sent.where((f) => f[0] == 0xC9 && f.length == 9).length, 1);
      expect(File('${folder.path}/hopcell_files/${'05' * 8}.file').existsSync(), isTrue);
      radio.offer(5, 'photo.jpg'); // offered again: not fetched twice
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(link.files.length, 1);
      expect(radio.sent.last.length, 9);
    });
    test('names are made safe', () {
      expect(cleanFileName('/a/b/../c.txt'), 'c.txt');
      expect(cleanFileName('..hidden'), 'hidden');
      expect(cleanFileName('a\u202Egpj.exe'), 'agpj.exe');
      expect(cleanFileName('a:b?.txt'), 'a_b_.txt');
      expect(cleanFileName(''), 'file');
      final long = cleanFileName('${'é' * 80}.jpeg');
      expect(long, endsWith('.jpeg'));
      expect(utf8.encode(long).length, lessThanOrEqualTo(maxFileName));
      expect(goodFileName(long), isTrue);
    });
    test('a saved copy never replaces another', () async {
      final d = folder.createTempSync();
      final f = SmallFile(id: 'x', idBytes: Uint8List(8), from: key(1), place: 255, name: 'a.txt', mine: false, sent: now, content: Uint8List.fromList([1, 2]), have: 2);
      expect(await saveCopy(f, into: d), 'a.txt');
      expect(await saveCopy(f, into: d), 'a (2).txt');
      expect(File('${d.path}/a (2).txt').readAsBytesSync(), [1, 2]);
      expect(await saveCopy(f, into: Directory('${d.path}/none')), isNull);
    });
    test('a photo is made small, and loses its place', () {
      final p = img.Image(width: 1600, height: 1200);
      for (final x in p) {
        x.setRgb(x.x * 13 ^ x.y * 7, x.x * x.y, x.y * 31);
      }
      p.exif.imageIfd['Software'] = 'secret place';
      final big = img.encodeJpg(p, quality: 95);
      expect(latin1.decode(big).contains('secret place'), isTrue);
      final small = shrinkPhoto(big)!;
      expect(small.length, lessThanOrEqualTo(maxFile));
      expect(latin1.decode(small).contains('secret place'), isFalse);
      expect(img.decodeJpg(small), isNotNull);
      expect(shrinkPhoto(Uint8List.fromList([1, 2, 3])), isNull);
    });
    testWidgets('nothing happens to one until it is tapped', (t) async {
      link.files.add(SmallFile(id: 'f1', idBytes: Uint8List(8), from: key(1), place: 255, name: 'Trail map.pdf', mine: false, sent: ago(1), content: Uint8List(83000), have: 83000));
      await open(t, ConversationScreen(person: radio.people.first), 'file', then: () async {
        await t.tap(find.text('Trail map.pdf'));
        await t.pump(const Duration(seconds: 1));
        await t.pump(const Duration(seconds: 1));
        expect(find.text('Save to Downloads'), findsOneWidget);
      });
      expect(link.unseenFiles(255, keyHex(key(1))), 0);
      link.files.clear();
    });
    testWidgets('Public has no file button', (t) async {
      for (final (screen, n) in [(ConversationScreen(group: radio.groups[1]), 0), (ConversationScreen(group: radio.groups[0]), 0), (ConversationScreen(group: radio.groups[2]), 1), (ConversationScreen(person: radio.people.first), 1)]) {
        await t.pumpWidget(MaterialApp(theme: MeshTheme.light(), home: screen));
        await t.pump(const Duration(seconds: 1));
        expect(find.byTooltip('Send a photo or file'), n == 0 ? findsNothing : findsOneWidget);
        await t.pumpWidget(const SizedBox());
      }
      await t.pump(const Duration(seconds: 10));
    });
  });
  group('updating the app', () {
    final u = AppUpdate.instance;
    final apk = Uint8List.fromList(List.generate(300000, (i) => i * 31 & 255));
    final opened = <String>[];
    var tag = 'v1.0.2', body = apk, stop = false;
    final asked = <String?>[];
    setUp(() {
      opened.clear();
      asked.clear();
      body = apk;
      stop = false;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('hopcell/update'), (c) async {
        opened.add(c.arguments as String);
        return null;
      });
      AppUpdate.client = () => MockClient.streaming((r, _) async {
        if (r.url.host == 'api.github.com') {
          return http.StreamedResponse(Stream.value(utf8.encode(jsonEncode({
            'tag_name': tag,
            'assets': [{'name': 'hopcell.apk', 'size': apk.length, 'digest': 'sha256:${sha256.convert(apk)}', 'browser_download_url': 'https://github.com/bclml/hopcell/releases/download/$tag/hopcell.apk'}],
          }))), 200);
        }
        final range = r.headers['Range'];
        asked.add(range);
        final from = range == null ? 0 : int.parse(range.substring(6, range.length - 1));
        Stream<List<int>> parts() async* {
          for (var i = from; i < body.length; i += 10000) {
            if (stop && i >= 100000) throw const SocketException('lost');
            yield body.sublist(i, i + 10000);
          }
        }
        return http.StreamedResponse(parts(), range == null ? 200 : 206);
      });
    });
    tearDownAll(() async {
      AppUpdate.client = http.Client.new;
      u.newer = null;
    });
    test('a newer version is downloaded, checked and handed to the installer', () async {
      tag = 'v1.0.2';
      await u.check();
      expect(u.newer, '1.0.2');
      await u.install();
      expect(u.wrong, isNull);
      expect(File(opened.single).readAsBytesSync(), apk);
      await u.install(); // the person said no the first time: not downloaded twice
      expect(opened.length, 2);
      expect(asked.length, 1);
    });
    test('a lost download goes on from where it was', () async {
      tag = 'v1.0.3';
      await u.check();
      stop = true;
      await u.install();
      expect(u.wrong, contains('stopped'));
      expect(opened, isEmpty);
      stop = false;
      await u.install();
      expect(asked, [null, 'bytes=100000-']);
      expect(File(opened.single).readAsBytesSync(), apk);
    });
    test('a changed file is never installed', () async {
      tag = 'v1.0.4';
      await u.check();
      body = Uint8List(apk.length);
      await u.install();
      expect(opened, isEmpty);
      expect(u.wrong, contains('damaged'));
      body = apk;
      await u.install();
      expect(opened.length, 1);
    });
    test('the same or an older version is not offered, and old downloads are removed', () async {
      for (final t in ['v1.0.0', 'v0.9.9']) {
        tag = t;
        await u.check();
        expect(u.newer, isNull);
      }
      expect(Directory('${folder.path}/update').existsSync(), isFalse);
      expect(AppUpdate.isNewer('1.0.10', '1.0.9'), isTrue);
    });
  });
  testWidgets('every tab has the dot, and it flashes', (t) async {
    radio.status(tower: false);
    await open(t, const HopShell(tab: 0), 'dot', then: () async {
      radio.say([0x88, 1]);
      await t.pump();
      expect(t.state<DataDotState>(find.byType(DataDot).first).lit, isTrue);
    });
  });
  testWidgets('the dot flashes once for each thing received, and not otherwise', (t) async {
    final frames = StreamController<Uint8List>.broadcast(sync: true);
    await t.pumpWidget(MaterialApp(theme: MeshTheme.light(), home: DataDot(frames: frames.stream)));
    bool lit() => t.state<DataDotState>(find.byType(DataDot)).lit;
    for (final quiet in [24, 0xD0, 0xDB, 0xDF, 0x82]) {
      frames.add(Uint8List.fromList([quiet, 1]));
      expect(lit(), isFalse);
    }
    frames.add(Uint8List.fromList([0x88, 1]));
    expect(lit(), isTrue);
    await t.pump(const Duration(milliseconds: 200));
    expect(lit(), isFalse);
    await t.pump(const Duration(seconds: 3));
    expect(lit(), isFalse);
    await t.pumpWidget(const SizedBox());
    unawaited(frames.close());
  });
  testWidgets('recordings', (t) => open(t, const RecordingsScreen(), 'recordings'));
  testWidgets('ready-made messages', (t) => open(t, const ReadyScreen(), 'messages'));
  testWidgets('command line', (t) => open(t, const CommandScreen(), 'commands'));
  testWidgets('report', (t) => open(t, const ReportScreen(), 'report'));

  Widget bar() => const Scaffold(body: Align(alignment: Alignment.topRight, child: Padding(padding: EdgeInsets.all(24), child: SignalPill())));
  testWidgets('bars, registered', (t) async {
    radio.status(tower: false);
    meter(0, true, 1, 4, -71);
    await open(t, bar(), 'signal-registered', then: () async {
      await t.tap(find.byType(SignalPill));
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
      await t.tap(find.byType(SignalPill));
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
    await t.pumpWidget(MaterialApp(theme: MeshTheme.light(), home: bar()));
    await t.tap(find.byType(SignalPill));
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
