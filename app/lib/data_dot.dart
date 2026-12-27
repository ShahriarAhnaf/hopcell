// The dot at the top of a screen: one short flash each time the radio receives something.
import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import 'look.dart';

class DataDot extends StatefulWidget {
  final Stream<Uint8List> frames;
  const DataDot({super.key, required this.frames});

  /// A MeshCore packet from the air, a message, voice or a file. Answers to
  /// the app's own questions don't count.
  static bool isData(Uint8List f) => f.isNotEmpty && const {0x88, 0x83, 0xD2, 0xD5, 0xDD}.contains(f[0]);

  @override
  State<DataDot> createState() => DataDotState();
}

class DataDotState extends State<DataDot> {
  late final StreamSubscription<Uint8List> _frames;
  Timer? _off;
  bool lit = false;

  @override
  void initState() {
    super.initState();
    _frames = widget.frames.listen((f) {
      if (!DataDot.isData(f) || lit) return;
      setState(() => lit = true);
      _off = Timer(const Duration(milliseconds: 180), () {
        if (mounted) setState(() => lit = false);
      });
    });
  }

  @override
  void dispose() {
    unawaited(_frames.cancel());
    _off?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l = Look.of(context);
    return Container(width: 11, height: 11, decoration: BoxDecoration(shape: BoxShape.circle, color: lit ? l.ok : l.line));
  }
}
