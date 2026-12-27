// Hold to record. Letting go only stops the recording: the person then replays it, erases it or sends it.
// The microphone in every conversation. Live voice, for admins in an emergency, goes out while they speak.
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

bool get _handset => HopCellLink.instance.isHopCell && HopCellLink.instance.radio.isOn && HopCellLink.instance.status?.isTower == false;

List<VoiceTo> voicePlaces() {
  final link = HopCellLink.instance;
  if (!_handset) return [];
  return [
    const VoiceTo(winternetPublic, null, 'Public'),
    for (final c in link.radio.channels)
      if (c.number >= firstGroup && c.name.isNotEmpty) VoiceTo(c.number, null, c.name),
    for (final c in link.radio.contacts)
      if (link.people.containsKey(c.id)) VoiceTo(255, c.key, c.name),
  ];
}

/// A recording that is ready and not sent yet. [to] was chosen when the button went down, so that it can't
/// end up with anyone else.
class VoiceDraft {
  final VoiceTo to;
  final int seconds;
  final Uint8List sound;
  /// Why it could not be sent or played. It stands above the buttons: a message at the bottom would cover them.
  String? wrong;
  VoiceDraft(this.to, this.seconds, this.sound);
}

mixin HoldToTalk<T extends StatefulWidget> on State<T> {
  final recorder = Recorder();
  bool talking = false, sending = false, _live = false, _letGo = false, _starting = false;
  int seconds = 0;
  Timer? _clock;
  VoiceTo? _to;
  VoiceDraft? draft;

  void say(String s) {
    if (mounted) ScaffoldMessenger.of(context)..removeCurrentSnackBar()..showSnackBar(SnackBar(content: Text(s)));
  }

  Future<void> holdStart(VoiceTo to, {bool live = false}) async {
    if (sending || talking || _starting || draft != null) return;
    _starting = true;
    _letGo = false;
    _live = live;
    _to = to;
    final link = HopCellLink.instance;
    final talk = randomToken();
    var n = 0;
    final ok = await recorder.start(live: live ? (p) => unawaited(link.sendLive(talk, n++, p)) : null, full: () => unawaited(holdEnd()));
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
      if (!_live && seconds >= link.voiceMost) unawaited(holdEnd());
    });
    setState(() {
      talking = true;
      seconds = 0;
    });
    if (_letGo) unawaited(holdEnd());
  }

  Future<void> holdEnd() async {
    _letGo = true;
    final to = _to;
    if (!talking || to == null) return;
    _clock?.cancel();
    setState(() => talking = false);
    final sound = await recorder.stop();
    if (_live || !mounted) return;
    if (sound.length < 100) return say('Hold the button while you talk.');
    setState(() => draft = VoiceDraft(to, recorder.seconds.clamp(1, HopCellLink.instance.voiceMost), sound));
  }

  Future<void> replayDraft() async {
    final d = draft;
    if (d == null) return;
    try {
      await HopCellLink.instance.playSound(d.sound);
    } catch (_) {
      if (mounted) setState(() => d.wrong = 'This phone could not play it.');
    }
  }

  void eraseDraft() {
    unawaited(HopCellLink.instance.player.stop());
    setState(() => draft = null);
  }

  /// [range]: how far it goes in Public. If it can't be sent, it stays, to try again.
  Future<void> sendDraft({int range = 0}) async {
    final d = draft;
    if (d == null || sending) return;
    unawaited(HopCellLink.instance.player.stop());
    setState(() => sending = true);
    final wrong = await HopCellLink.instance.sendRecording(d.to.place, d.to.key, d.to.place == winternetPublic ? range : 0, false, d.seconds, d.sound);
    if (!mounted) return;
    setState(() {
      sending = false;
      d.wrong = wrong;
      if (wrong == null) draft = null;
    });
    if (wrong == null) say('On its way to ${d.to.name}.');
  }

  @override
  void dispose() {
    _clock?.cancel();
    if (talking) unawaited(recorder.stop());
    if (draft != null) unawaited(HopCellLink.instance.player.stop());
    super.dispose();
  }
}
