// Hold to record, let go to send. Used by the Talk tab and by conversations.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'link.dart';

/// Where a voice message goes.
class VoiceTo {
  final int place;
  final Uint8List? key;
  final String name;
  const VoiceTo(this.place, this.key, this.name);
}

bool get _handset => HopCellLink.instance.isHopCell && HopCellLink.instance.connector.isConnected && HopCellLink.instance.status?.isTower == false;

List<VoiceTo> voicePlaces() {
  final link = HopCellLink.instance;
  if (!_handset) return [];
  return [
    const VoiceTo(winternetPublic, null, 'Public'),
    for (final c in link.connector.channels)
      if (c.index >= firstGroup && c.name.isNotEmpty) VoiceTo(c.index, null, c.name),
    for (final c in link.connector.contacts)
      if (link.people.containsKey(keyHex(c.publicKey))) VoiceTo(255, c.publicKey, c.name),
  ];
}

mixin HoldToTalk<T extends StatefulWidget> on State<T> {
  final recorder = Recorder();
  bool talking = false, sending = false, _live = false, _letGo = false, _starting = false;
  int seconds = 0;
  Timer? _clock;

  void say(String s) {
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(s)));
  }

  Future<void> holdStart(VoiceTo to, {bool live = false, int range = 0}) async {
    if (sending || talking || _starting) return;
    _starting = true;
    _letGo = false;
    _live = live;
    final link = HopCellLink.instance;
    final talk = randomToken();
    var n = 0;
    final ok = await recorder.start(live: live ? (p) => unawaited(link.sendLive(talk, n++, p)) : null, full: () => unawaited(holdEnd(to, range: range)));
    _starting = false;
    if (!mounted) {
      if (ok) unawaited(recorder.stop());
      return;
    }
    if (!ok) return say('Allow the microphone to send voice.');
    unawaited(HapticFeedback.mediumImpact());
    _clock?.cancel();
    _clock = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() => seconds++);
    });
    setState(() {
      talking = true;
      seconds = 0;
    });
    if (_letGo) unawaited(holdEnd(to, range: range));
  }

  Future<void> holdEnd(VoiceTo to, {int range = 0}) async {
    _letGo = true;
    if (!talking) return;
    _clock?.cancel();
    setState(() => talking = false);
    final sound = await recorder.stop();
    if (_live || !mounted) return;
    if (sound.length < 100) return say('Hold the button while you talk.');
    setState(() => sending = true);
    final wrong = await HopCellLink.instance.sendRecording(to.place, to.key, to.place == winternetPublic ? range : 0, false, recorder.seconds.clamp(1, 30), sound);
    if (!mounted) return;
    setState(() => sending = false);
    say(wrong ?? 'On its way to ${to.name}.');
  }

  @override
  void dispose() {
    _clock?.cancel();
    if (talking) unawaited(recorder.stop());
    super.dispose();
  }
}
