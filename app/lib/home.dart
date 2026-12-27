// The tabs: Contacts, Channels, Talk, Map and Settings.
import 'dart:async';

import 'package:flutter/material.dart';

import 'channels.dart';
import 'chat.dart';
import 'contacts.dart';
import 'link.dart';
import 'look.dart';
import 'map.dart';
import 'screens.dart';
import 'settings.dart';
import 'talk.dart';

final _link = HopCellLink.instance;
final _radio = _link.radio;

/// Changes when anything about the radio does.
Listenable everything() => Listenable.merge([_link, _radio]);

void goTo(BuildContext c, Widget w) => unawaited(Navigator.of(c).push(MaterialPageRoute<void>(builder: (_) => w)));

class HopShell extends StatefulWidget {
  final int tab;
  const HopShell({super.key, this.tab = 0});

  static void open(BuildContext c, int tab) =>
      unawaited(Navigator.of(c).pushAndRemoveUntil(PageRouteBuilder<void>(pageBuilder: (_, _, _) => HopShell(tab: tab), transitionDuration: Duration.zero), (_) => false));

  @override
  State<HopShell> createState() => _HopShellState();
}

class _HopShellState extends State<HopShell> {
  late int _tab = widget.tab;
  late final Set<int> _made = {_tab};

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(tellAboutUpdate(context));
    });
  }

  void _pick(int i) {
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      _tab = i;
      _made.add(i);
    });
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: _tab == 0,
    onPopInvokedWithResult: (left, _) {
      if (!left) _pick(0);
    },
    child: Scaffold(
      body: IndexedStack(
        index: _tab,
        children: [
          for (var i = 0; i < 5; i++)
            !_made.contains(i)
                ? const SizedBox.shrink()
                : TickerMode(enabled: i == _tab, child: switch (i) { 0 => const ContactsTab(), 1 => const ChannelsTab(), 2 => const TalkTab(), 3 => const MapTab(), _ => const SettingsTab() }),
        ],
      ),
      bottomNavigationBar: HopNav(tab: _tab, onPick: _pick),
    ),
  );
}

class HopNav extends StatelessWidget {
  final int tab;
  final ValueChanged<int> onPick;
  const HopNav({super.key, required this.tab, required this.onPick});
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: everything(),
    builder: (context, _) {
      final l = Look.of(context);
      Widget item(int i, IconData icon, IconData full, String label, int count) {
        final on = i == tab;
        return Expanded(
          child: Semantics(
            selected: on,
            button: true,
            child: InkResponse(
              onTap: () => onPick(i),
              radius: 40,
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 9, horizontal: 2),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Badge(isLabelVisible: count > 0, backgroundColor: l.blaze, textColor: l.onBlaze, label: Text(count > 99 ? '99+' : '$count'), child: Icon(on ? full : icon, size: 26, color: on ? l.pine : l.soft)),
                    const SizedBox(height: 3),
                    FittedBox(fit: BoxFit.scaleDown, child: Text(label, style: TextStyle(fontSize: 13.5, fontWeight: on ? FontWeight.w700 : FontWeight.w500, color: on ? l.pine : l.soft))),
                  ],
                ),
              ),
            ),
          ),
        );
      }

      return Material(
        color: l.card,
        shape: Border(top: BorderSide(color: l.line)),
        child: SafeArea(
          top: false,
          child: Row(
            children: [
              item(0, Icons.people_outline, Icons.people, 'Contacts', _radio.contacts.fold(0, (n, c) => n + unreadIn(person: c))),
              item(1, Icons.forum_outlined, Icons.forum, 'Channels', _radio.channels.fold(0, (n, c) => n + unreadIn(group: c))),
              item(2, Icons.mic_none, Icons.mic, 'Talk', _link.recordings.where((r) => !r.mine && r.state != 3 && r.complete).length),
              item(3, Icons.map_outlined, Icons.map, 'Map', 0),
              item(4, Icons.settings_outlined, Icons.settings, 'Settings', 0),
            ],
          ),
        ),
      );
    },
  );
}

/// The title of a tab, with the signal on the right.
class TabTop extends StatelessWidget {
  final String title;
  const TabTop(this.title, {super.key});
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(20, 10, 16, 14),
    child: Row(children: [Expanded(child: FittedBox(fit: BoxFit.scaleDown, alignment: Alignment.centerLeft, child: Text(title, maxLines: 1, style: bigTitle(context)))), const SignalPill()]),
  );
}
