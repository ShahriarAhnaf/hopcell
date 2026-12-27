// Hold to talk, and the emergency button.
import 'dart:async';

import 'package:flutter/material.dart';

import 'home.dart';
import 'link.dart';
import 'look.dart';
import 'screens.dart';
import 'voice.dart';

final _link = HopCellLink.instance;
final _radio = _link.radio;

class TalkTab extends StatefulWidget {
  const TalkTab({super.key});
  @override
  State<TalkTab> createState() => _TalkTabState();
}

class _TalkTabState extends State<TalkTab> with HoldToTalk {
  String _to = 'Public';
  int _range = 0;
  bool _live = false;

  @override
  void initState() {
    super.initState();
    if (_link.isHopCell) unawaited(_link.refresh());
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: everything(),
    builder: (context, _) {
      final l = Look.of(context);
      final places = voicePlaces();
      final to = places.where((p) => p.name == _to).firstOrNull ?? places.firstOrNull;
      final level = _link.status?.level ?? 0;
      final mayLive = level == 5 && _link.emergencyOpen;
      final live = mayLive && _live;
      final target = live ? places.firstOrNull : to;
      final newest = _link.recordings.where((r) => r.complete && !r.mine).fold<Recording?>(null, (a, r) => a == null || r.sent.isAfter(a.sent) ? r : a);
      final range = target?.place == winternetPublic && level >= 2 ? _range : 0;
      return SafeArea(
        bottom: false,
        child: LayoutBuilder(
          builder: (context, box) => SingleChildScrollView(
            physics: talking ? const NeverScrollableScrollPhysics() : null,
            child: ConstrainedBox(
              constraints: BoxConstraints(minHeight: box.maxHeight),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Column(children: [
                    const TabTop('Talk'),
                    if (places.isNotEmpty)
                      SizedBox(
                        height: 48,
                        child: SingleChildScrollView(
                          scrollDirection: Axis.horizontal,
                          padding: const EdgeInsets.symmetric(horizontal: 16),
                          child: Row(
                            children: [
                              for (final p in places)
                                Padding(
                                  padding: const EdgeInsets.only(right: 8),
                                  child: ChoiceChip(label: Text(p.name), selected: p == target, showCheckmark: false, selectedColor: l.pine, labelStyle: TextStyle(fontFamily: 'Barlow', fontSize: 16, fontWeight: FontWeight.w600, color: p == target ? l.onPine : l.ink), onSelected: talking || live ? null : (_) => setState(() => _to = p.name)),
                                ),
                            ],
                          ),
                        ),
                      ),
                    if (target?.place == winternetPublic && level >= 2 && !live)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
                        child: MediaQuery.withClampedTextScaling(maxScaleFactor: 1.25, child: SegmentedButton<int>(
                          showSelectedIcon: false,
                          segments: [
                            const ButtonSegment(value: 0, label: Text('Nearby')),
                            const ButtonSegment(value: 1, label: Text('3 towers')),
                            if (level == 3 || level == 5) const ButtonSegment(value: 2, label: Text('All towers')),
                          ],
                          selected: {_range},
                          onSelectionChanged: (v) => setState(() => _range = v.first),
                        )),
                      ),
                    if (mayLive)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
                        child: Panel(margin: EdgeInsets.zero, children: [
                          SwitchListTile(
                            title: const Text('Live voice'),
                            subtitle: const Text('Admins only, while an emergency is open. 60 seconds at a time.'),
                            value: _live,
                            onChanged: talking ? null : (v) => setState(() => _live = v),
                          ),
                        ]),
                      ),
                  ]),
                  Column(children: [
                    const SizedBox(height: 16),
                    _button(l, target, live, range),
                    const SizedBox(height: 12),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 24),
                      child: Text(
                        _link.someoneSpeaking
                            ? '${_link.speaking} is speaking'
                            : target == null
                            ? !_radio.isOn
                                  ? 'Connect a HopCell radio to talk.'
                                  : _link.isHopCell
                                  ? 'This is a tower. Connect to your own radio to talk.'
                                  : 'Voice needs a HopCell radio. Text works with this one, in Contacts and Channels.'
                            : _link.status?.connected != true
                            ? 'No tower in range. Voice needs one. Text may still go over LoRa.'
                            : target.place == winternetPublic
                            ? 'Everyone can hear this. Public is not private.'
                            : 'Only ${target.name} can hear this',
                        textAlign: TextAlign.center,
                        style: softText(context, 16),
                      ),
                    ),
                    const SizedBox(height: 16),
                  ]),
                  Column(children: [
                    if (newest != null)
                      Panel(children: [
                        PanelRow(
                          leading: IconButton.filled(style: IconButton.styleFrom(foregroundColor: l.onPine), icon: const Icon(Icons.play_arrow), tooltip: 'Play', onPressed: () => unawaited(_link.playRecording(newest))),
                          title: newest.place == 255 ? _link.nameOf(newest.from) : '${_link.nameOf(newest.from)}, ${_link.placeName(newest.place)}',
                          about: '${newest.seconds} seconds, ${shortTime(context, newest.sent)}${newest.state == 3 ? '' : ', new'}',
                          strong: newest.state != 3,
                          trailing: TextButton(onPressed: () => goTo(context, const RecordingsScreen()), child: const Text('All')),
                        ),
                      ]),
                    const SizedBox(height: 12),
                    const Padding(padding: EdgeInsets.symmetric(horizontal: 16), child: EmergencyButton()),
                    const SizedBox(height: 14),
                  ]),
                ],
              ),
            ),
          ),
        ),
      );
    },
  );

  Widget _button(Look l, VoiceTo? to, bool live, int range) {
    final on = to != null && !sending;
    final color = talking ? l.red : l.pine;
    final ink = talking ? l.card : l.onPine;
    return Semantics(
      button: true,
      enabled: on,
      label: 'Hold to talk',
      child: Listener(
        onPointerDown: on ? (_) => unawaited(holdStart(to, live: live, range: range)) : null,
        onPointerUp: to == null ? null : (_) => unawaited(holdEnd(to, range: range)),
        onPointerCancel: to == null ? null : (_) => unawaited(holdEnd(to, range: range)),
        child: Opacity(
          opacity: to == null ? .35 : 1,
          child: AnimatedScale(
            scale: talking ? 1.05 : 1,
            duration: const Duration(milliseconds: 120),
            child: SizedBox.square(
              dimension: 270,
              child: CustomPaint(
                painter: HexPainter(color, ring: l.bg),
                child: ExcludeSemantics(
                  child: MediaQuery.withClampedTextScaling(maxScaleFactor: 1.15, child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(Icons.mic, size: 72, color: ink),
                      const SizedBox(height: 4),
                      Text(sending ? 'Sending...' : talking ? (live ? 'Live' : 'Recording') : 'Hold to talk', style: TextStyle(fontSize: 26, fontWeight: FontWeight.w700, color: ink)),
                      Text(talking ? '$seconds of ${live ? 60 : 30} seconds' : live ? 'Live, up to 60 seconds' : 'Up to 30 seconds', style: TextStyle(fontSize: 16, color: ink)),
                    ],
                  )),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
