// The map's own menus: layers, pins, lines, areas, trails, the saved map, and sharing where you are.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import 'package:share_plus/share_plus.dart';

import 'channels.dart';
import 'chat.dart';
import 'home.dart';
import 'look.dart';
import 'map_things.dart';
import 'person_tools.dart';
import 'places.dart';
import 'radio/frames.dart';
import 'radio/radio.dart';
import 'screens.dart' show askText;
import 'settings.dart';
import 'signal_map.dart';
import 'terrain.dart';

final _radio = MeshRadio.instance;
final _things = MapThings.instance;

/// Goes to the map, at this place.
final wantedPlace = ValueNotifier<LatLng?>(null);
void placeOnMap(LatLng p) {
  wantedPlace.value = p;
  showTab(2);
}

Widget _sheetItem(BuildContext sheet, IconData i, String t, VoidCallback f, {String? about, bool on = true}) => ListTile(
  enabled: on,
  leading: Icon(i),
  title: Text(t),
  subtitle: about == null ? null : Text(about),
  onTap: () {
    Navigator.pop(sheet);
    f();
  },
);

Future<void> _sheet(BuildContext context, String title, List<Widget> Function(BuildContext) items) => showModalBottomSheet<void>(
  context: context,
  showDragHandle: true,
  isScrollControlled: true,
  builder: (sheet) => SafeArea(
    child: SingleChildScrollView(
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        Padding(padding: const EdgeInsets.fromLTRB(24, 0, 24, 8), child: Text(title, textAlign: TextAlign.center, style: smallTitle(sheet))),
        ...items(sheet),
      ]),
    ),
  ),
);

// --- Sending something from the map ---

/// Asks which conversation, and writes it there. [text] gets the most bytes that fit.
Future<void> sendFromMap(BuildContext context, String Function(int most) text) async {
  if (!_radio.isOn) return say(context, 'Connect your radio first.');
  Contact? person;
  Channel? group;
  final people = _radio.contacts.where((c) => c.kind == Kind.person).toList()..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
  await _sheet(context, 'Send to', (sheet) => [
    for (final c in _radio.channels) _sheetItem(sheet, channelIcon(c), channelName(c), () => group = c, about: whoReads(c)),
    for (final c in people) _sheetItem(sheet, Icons.person_outline, c.name, () => person = c),
  ]);
  if ((person == null && group == null) || !context.mounted) return;
  final t = text(group != null && !ofHopCell(group!) ? mostOverLora : MeshRadio.maxText);
  await attempt(context, () => person != null ? _radio.write(person!, t) : _radio.writeTo(group!, t), done: 'Sent to ${person?.name ?? channelName(group!)}.');
}

// --- Press and hold on the map ---

void holdSheet(BuildContext context, LatLng p, {VoidCallback? putRadio, VoidCallback? onReach}) => unawaited(_sheet(context, inNumbers(p), (sheet) => [
  _sheetItem(sheet, Icons.push_pin_outlined, 'Put a pin here', () => unawaited(_newPin(context, p))),
  _sheetItem(sheet, Icons.explore_outlined, 'Compass to here', () => goTo(context, CompassScreen('this place', p.latitude, p.longitude))),
  _sheetItem(sheet, Icons.notifications_active_outlined, 'Tell me when someone comes or leaves', () => goTo(context, NewAreaScreen(p))),
  _sheetItem(sheet, Icons.landscape_outlined, 'Line of sight', () => sightFrom(context, 'this place', p)),
  if (onReach != null) _sheetItem(sheet, Icons.cell_tower, 'What an antenna here could reach', onReach),
  if (putRadio != null) _sheetItem(sheet, Icons.my_location, 'My radio is here', putRadio),
]));

/// Asks where the other antenna is, then looks at the land between.
void sightFrom(BuildContext context, String name, LatLng p) {
  final me = _radio.hasPlace ? LatLng(_radio.self!.lat, _radio.self!.lon) : null;
  final others = _radio.contacts.where((c) => c.hasPlace && c.name != name).toList()..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
  if (me == null && others.isEmpty) return say(context, 'There is no other place to look at yet.');
  void go(String from, LatLng a) => goTo(context, SightScreen(from, a, name, p));
  unawaited(_sheet(context, 'Line of sight from', (sheet) => [
    if (me != null) _sheetItem(sheet, Icons.my_location, 'My radio', () => go('My radio', me)),
    for (final c in others) _sheetItem(sheet, c.kind == Kind.person ? Icons.person_outline : Icons.cell_tower, c.name, () => go(c.name, LatLng(c.lat!, c.lon!))),
  ]));
}

/// How high the antenna stands and how far to look. Null: never mind.
Future<(double high, double metres)?> askReach(BuildContext context) {
  var high = 6.0, far = 10.0;
  return showModalBottomSheet<(double, double)>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (sheet) => StatefulBuilder(
      builder: (sheet, set) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(24, 0, 24, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('What an antenna here could reach', textAlign: TextAlign.center, style: smallTitle(sheet)),
              const SizedBox(height: 16),
              Text('Antenna ${high.round()} m above the ground'),
              Slider(value: high, min: 1, max: 60, divisions: 59, onChanged: (v) => set(() => high = v)),
              Text('Look up to ${far.round()} km away'),
              Slider(value: far, min: 5, max: 30, divisions: 5, onChanged: (v) => set(() => far = v)),
              const SizedBox(height: 8),
              FilledButton(onPressed: () => Navigator.pop(sheet, (high, far * 1000)), child: const Text('Show it')),
            ],
          ),
        ),
      ),
    ),
  );
}

Future<void> _newPin(BuildContext context, LatLng p, {String start = ''}) async {
  final name = await askText(context, 'Name of the pin', start: start, max: pinName);
  if (name != null && name.isNotEmpty) _things.addPin(Pin(name, p));
}

void pinSheet(BuildContext context, Pin p) => unawaited(_sheet(context, p.name, (sheet) => [
  _sheetItem(sheet, Icons.explore_outlined, 'Compass', () => goTo(context, CompassScreen(p.name, p.at.latitude, p.at.longitude))),
  _sheetItem(sheet, Icons.send_outlined, 'Send it to someone', () => unawaited(sendFromMap(context, (_) => pinText(p.name, p.at)))),
  _sheetItem(sheet, Icons.edit_outlined, 'Change the name', () async {
    final name = await askText(context, 'Name of the pin', start: p.name, max: pinName);
    if (name == null || name.isEmpty) return;
    _things
      ..removePin(p)
      ..addPin(Pin(name, p.at));
  }),
  _sheetItem(sheet, Icons.delete_outline, 'Delete', () => _things.removePin(p)),
]));

/// What a message about a place offers: only ever after a tap.
List<Widget> placeItems(BuildContext context, BuildContext sheet, String text) {
  final line = readLine(text);
  if (line != null) {
    return [
      _sheetItem(sheet, Icons.map_outlined, 'Keep the line on my map', () {
        _things
          ..addLine(DrawnLine('Line', line))
          ..show('lines', yes: true);
        placeOnMap(line.first);
      }),
    ];
  }
  final at = placeIn(text), pin = readPin(text);
  if (at == null) return const [];
  return [
    _sheetItem(sheet, Icons.map_outlined, 'Show the place on the map', () => placeOnMap(at)),
    _sheetItem(sheet, Icons.explore_outlined, 'Compass to there', () => goTo(context, CompassScreen(pin?.$1 ?? 'this place', at.latitude, at.longitude))),
    if (pin != null)
      _sheetItem(sheet, Icons.push_pin_outlined, 'Keep the pin', () {
        _things.addPin(Pin(pin.$1, at));
        placeOnMap(at);
      })
    else
      _sheetItem(sheet, Icons.push_pin_outlined, 'Put a pin there', () => unawaited(_newPin(context, at))),
  ];
}

// --- Sharing where I am ---

/// In the menu of a person or channel.
Widget liveItem(BuildContext context, BuildContext sheet, {Contact? person, Channel? group}) {
  final id = person?.id ?? group!.id, name = person?.name ?? channelName(group!), share = LiveShare.instance;
  if (share.to == id) return _sheetItem(sheet, Icons.location_off_outlined, 'Stop sharing where I am', () => unawaited(share.stop()));
  return _sheetItem(sheet, Icons.share_location, 'Share where I am for a while', () {
    unawaited(_sheet(context, 'Share where you are with $name', (sheet) => [
      Padding(padding: const EdgeInsets.fromLTRB(24, 0, 24, 8), child: Text('${group == null ? 'Only $name can read it' : whoReads(group)}. It is sent when you move, at most every ${group != null && ofHopCell(group) ? 'minute' : '5 minutes'}, and stops by itself.', textAlign: TextAlign.center, style: softText(sheet))),
      for (final (words, minutes) in const [('15 minutes', 15), ('1 hour', 60), ('4 hours', 240), ('8 hours', 480)])
        _sheetItem(sheet, Icons.schedule, words, () async {
          final wrong = await share.start(id, Duration(minutes: minutes));
          if (context.mounted) say(context, wrong ?? 'Sharing where you are with $name for $words.');
        }),
    ]));
  }, on: _radio.isOn);
}

// --- Layers ---

void layersSheet(BuildContext context, {required VoidCallback onTrace, required VoidCallback onDraw, required VoidCallback onSave}) => unawaited(showModalBottomSheet<void>(
  context: context,
  showDragHandle: true,
  isScrollControlled: true,
  builder: (sheet) => ListenableBuilder(
    listenable: Listenable.merge([_things, Trails.instance]),
    builder: (sheet, _) => SafeArea(
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('Map', style: smallTitle(sheet)),
            RadioGroup<bool>(
              groupValue: _things.canada,
              onChanged: (v) => _things.canada = v ?? false,
              child: const Column(children: [
                RadioListTile(value: false, title: Text('OpenStreetMap'), subtitle: Text('The whole world. Needs internet')),
                RadioListTile(value: true, title: Text('Map of Canada'), subtitle: Text('Areas you save work without internet')),
              ]),
            ),
            const Divider(height: 1),
            for (final (layer, words) in const [('pins', 'Pins'), ('lines', 'Lines'), ('areas', 'Areas with an alert'), ('links', 'Who hears whom')])
              SwitchListTile(title: Text(words), value: _things.shows(layer), onChanged: (v) => _things.show(layer, yes: v)),
            const Divider(height: 1),
            // See-through, so the map stays readable under them.
            for (final (layer, words, about) in const [('lora', 'LoRa signal', 'How well LoRa works in each place'), ('halow', 'HaLow signal', 'How well HaLow works in each place')])
              SwitchListTile(
                title: Text(words),
                subtitle: Text(_things.shows('lora') && _things.shows('halow') ? (layer == 'lora' ? 'The left half of each square' : 'The right half of each square') : about),
                value: _things.shows(layer),
                onChanged: (v) {
                  _things.show(layer, yes: v);
                  if (v) unawaited(SignalMap.instance.sync().catchError((Object _) {}));
                },
              ),
            if (_things.shows('lora') || _things.shows('halow'))
              SwitchListTile(title: const Text('Only what I recorded'), value: _things.shows('only mine'), onChanged: (v) => _things.show('only mine', yes: v)),
            const Divider(height: 1),
            _sheetItem(sheet, Icons.route_outlined, 'Trace a path', onTrace),
            _sheetItem(sheet, Icons.draw_outlined, 'Draw a line', onDraw),
            if (Trails.instance.now == null)
              _sheetItem(sheet, Icons.fiber_manual_record_outlined, 'Record my trail', () async {
                if (!await Trails.instance.start() && context.mounted) say(context, 'Android did not allow it to use your location.');
              })
            else
              _sheetItem(sheet, Icons.stop_circle_outlined, 'Stop recording my trail', Trails.instance.stop),
            _sheetItem(sheet, Icons.download_outlined, 'Save this area for offline', onSave),
            _sheetItem(sheet, Icons.list, 'Everything I kept', () => goTo(context, const KeptScreen())),
          ],
        ),
      ),
    ),
  ),
));

/// Asks first: it uses the phone's internet.
Future<void> saveArea(BuildContext context, LatLngBounds b) async {
  final m = CanadaMap.instance;
  if (m.busy) return say(context, 'It is still saving the last one.');
  final close = CanadaMap.detail(b);
  if (close == null) return say(context, 'That area is too big. Zoom in first.');
  final n = CanadaMap.squares(b, to: close).length;
  final less = close < CanadaMap.closest ? ' This area is large, so the smallest streets are left out. For those, zoom in and save that part too.' : '';
  if (!await sure(context, 'Save this area?', 'It downloads about ${inMegabytes(n * 28000)} with your phone\'s internet. Only Canada is on this map.$less', 'Save')) return;
  _things.canada = true;
  await m.save(b);
  if (context.mounted) say(context, m.failed == 0 ? 'Saved. This area works without internet now.' : '${m.failed} of $n squares did not come in. Save it again to get the rest.');
}

// --- A new area ---

class NewAreaScreen extends StatefulWidget {
  final LatLng at;
  const NewAreaScreen(this.at, {super.key});
  @override
  State<NewAreaScreen> createState() => _NewAreaScreenState();
}

class _NewAreaScreenState extends State<NewAreaScreen> {
  static const _sizes = [100, 200, 500, 1000, 2000, 5000, 10000];
  final _name = TextEditingController();
  int _size = 2;
  String _who = '';

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final people = _radio.contacts.where((c) => c.kind == Kind.person).toList()..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    return Scaffold(
      appBar: AppBar(title: const Text('Area with an alert')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Text('Your phone tells you when someone comes into this area or leaves it. It goes by the places they share, so it can be late.', style: softText(context, 15.5)),
            const SizedBox(height: 16),
            TextField(controller: _name, maxLength: pinName, textCapitalization: TextCapitalization.sentences, decoration: const InputDecoration(hintText: 'Name, like Camp')),
            const SizedBox(height: 8),
            Text('Up to ${howFar(_sizes[_size].toDouble())} away', style: smallTitle(context)),
            Slider(value: _size.toDouble(), max: _sizes.length - 1.0, divisions: _sizes.length - 1, label: howFar(_sizes[_size].toDouble()), onChanged: (v) => setState(() => _size = v.round())),
            const SizedBox(height: 8),
            DropdownButtonFormField<String>(
              initialValue: _who,
              isExpanded: true,
              decoration: const InputDecoration(labelText: 'Who'),
              items: [const DropdownMenuItem(value: '', child: Text('Everyone')), for (final c in people) DropdownMenuItem(value: c.id, child: Text(c.name, overflow: TextOverflow.ellipsis))],
              onChanged: (v) => setState(() => _who = v ?? ''),
            ),
            const SizedBox(height: 24),
            FilledButton(
              onPressed: () {
                final name = _name.text.trim();
                _things
                  ..addArea(Area(name.isEmpty ? 'Area' : name, widget.at, _sizes[_size], who: _who))
                  ..show('areas', yes: true);
                Navigator.pop(context);
              },
              child: const Text('Save'),
            ),
          ],
        ),
      ),
    );
  }
}

// --- Everything kept ---

class KeptScreen extends StatefulWidget {
  const KeptScreen({super.key});
  @override
  State<KeptScreen> createState() => _KeptScreenState();
}

class _KeptScreenState extends State<KeptScreen> {
  List<Trail> _trails = const [];
  int _size = 0;

  @override
  void initState() {
    super.initState();
    Trails.instance.addListener(_read);
    unawaited(_read());
  }

  Future<void> _read() async {
    final t = await Trails.instance.all(), n = await CanadaMap.instance.size();
    if (!mounted) return;
    setState(() {
      _trails = t;
      _size = n;
    });
  }

  @override
  void dispose() {
    Trails.instance.removeListener(_read);
    super.dispose();
  }

  void _onMap(VoidCallback f) {
    f();
    Navigator.pop(context);
    showTab(2);
  }

  void _trail(Trail t) => unawaited(_sheet(context, 'Trail of ${shortTime(context, t.start)}', (sheet) => [
    _sheetItem(sheet, Icons.map_outlined, 'Show it on the map', () => _onMap(() {
      Trails.instance.show(t);
      if (t.points.isNotEmpty) wantedPlace.value = t.points.first.at;
    })),
    _sheetItem(sheet, Icons.share_outlined, 'Share it as a GPX file', () async {
      try {
        await SharePlus.instance.share(ShareParams(files: [XFile.fromData(gpxFile(t), mimeType: 'application/gpx+xml')], fileNameOverrides: ['HopCell trail.gpx']));
      } catch (_) {
        if (mounted) say(context, 'That didn\'t work.');
      }
    }),
    _sheetItem(sheet, Icons.delete_outline, 'Delete', () async {
      if (await sure(context, 'Delete this trail?', 'It can\'t be brought back.', 'Delete')) await Trails.instance.remove(t);
    }),
  ]));

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([_things, CanadaMap.instance]),
    builder: (context, _) {
      final pins = _things.pins, lines = _things.lines, areas = _things.areas, map = CanadaMap.instance;
      Widget head(String s) => Padding(padding: const EdgeInsets.fromLTRB(16, 18, 16, 4), child: Text(s, style: smallTitle(context)));
      Widget bin(VoidCallback f) => IconButton(tooltip: 'Delete', icon: const Icon(Icons.delete_outline), onPressed: f);
      return Scaffold(
        appBar: AppBar(title: const Text('Everything I kept')),
        body: SafeArea(
          child: ListView(
            children: [
              if (pins.isEmpty && lines.isEmpty && areas.isEmpty && _trails.isEmpty && _size == 0)
                Padding(padding: const EdgeInsets.all(16), child: Text('Nothing yet. Press and hold on the map to put a pin, or press its Layers button.', style: softText(context, 15.5))),
              if (pins.isNotEmpty) head('Pins'),
              for (final p in pins) PanelRow(leading: const Icon(Icons.push_pin_outlined), title: p.name, about: inNumbers(p.at), onTap: () => _onMap(() => wantedPlace.value = p.at), trailing: bin(() => _things.removePin(p))),
              if (lines.isNotEmpty) head('Lines'),
              for (final (i, x) in lines.indexed) PanelRow(leading: const Icon(Icons.draw_outlined), title: x.name, about: howFar(lengthOf(x.points)), onTap: x.points.isEmpty ? null : () => _onMap(() => wantedPlace.value = x.points.first), trailing: bin(() => _things.removeLine(i))),
              if (areas.isNotEmpty) head('Areas with an alert'),
              for (final (i, a) in areas.indexed) PanelRow(leading: const Icon(Icons.notifications_active_outlined), title: a.name, about: 'Within ${howFar(a.metres.toDouble())}. ${a.who.isEmpty ? 'Everyone' : _radio.contact(a.who)?.name ?? 'Someone not in your contacts'}', onTap: () => _onMap(() => wantedPlace.value = a.at), trailing: bin(() => _things.removeArea(i))),
              if (_trails.isNotEmpty) head('Trails'),
              for (final t in _trails) PanelRow(leading: const Icon(Icons.hiking), title: shortTime(context, t.start), about: '${howFar(t.metres)}, ${t.took.inHours > 0 ? '${t.took.inHours} h ' : ''}${t.took.inMinutes % 60} min', onTap: () => _trail(t)),
              if (_size > 0 || map.busy) ...[
                head('Saved map'),
                PanelRow(
                  leading: const Icon(Icons.map_outlined),
                  title: map.busy ? 'Saving, ${map.done} of ${map.wanted} squares' : inMegabytes(_size),
                  trailing: map.busy
                      ? TextButton(onPressed: map.stop, child: const Text('Stop'))
                      : bin(() async {
                          if (!await sure(context, 'Delete the saved map?', 'You need internet to get it back.', 'Delete')) return;
                          await map.remove();
                          await _read();
                        }),
                ),
              ],
              const SizedBox(height: 24),
            ],
          ),
        ),
      );
    },
  );
}

double lengthOf(List<LatLng> line) {
  const d = Distance(roundResult: false);
  var n = 0.0;
  for (var i = 1; i < line.length; i++) {
    n += d.as(LengthUnit.Meter, line[i - 1], line[i]);
  }
  return n;
}

/// The finger's way over the map, as a line on it.
class DrawingPad extends StatelessWidget {
  final MapController map;
  final List<LatLng> line;
  final VoidCallback onChange;
  const DrawingPad(this.map, this.line, this.onChange, {super.key});

  void _add(Offset o) {
    if (line.isNotEmpty && (map.camera.latLngToScreenOffset(line.last) - o).distance < 5) return;
    line.add(map.camera.screenOffsetToLatLng(o));
    onChange();
  }

  @override
  Widget build(BuildContext context) => GestureDetector(
    behavior: HitTestBehavior.opaque,
    onPanStart: (d) {
      line.clear();
      _add(d.localPosition);
    },
    onPanUpdate: (d) => _add(d.localPosition),
    child: const SizedBox.expand(),
  );
}
