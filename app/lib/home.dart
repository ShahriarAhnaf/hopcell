// The tabs: Contacts, Channels, Map, Tools and Settings.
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
import 'tools.dart';

final _link = HopCellLink.instance;
final _radio = _link.radio;

/// Changes when anything about the radio does.
Listenable everything() => Listenable.merge([_link, _radio]);

void goTo(BuildContext c, Widget w) => unawaited(Navigator.of(c).push(MaterialPageRoute<void>(builder: (_) => w)));

/// Every screen of the app opens in here, above the tabs.
final pages = GlobalKey<NavigatorState>();
final tabNow = ValueNotifier<int>(0);

/// Goes to a tab from anywhere, and closes whatever was open.
void showTab(int i) {
  FocusManager.instance.primaryFocus?.unfocus();
  tabNow.value = i;
  final nav = pages.currentState;
  if (nav == null) return;
  _HopShellState.there > 0 ? nav.popUntil((r) => r.isFirst) : HopShell.open(nav.context, i);
}

/// The tabs stay at the bottom of every screen.
class WithTabs extends StatelessWidget {
  final Widget screen;
  const WithTabs(this.screen, {super.key});
  @override
  Widget build(BuildContext context) => Scaffold(body: screen, bottomNavigationBar: const HopNav());
}

class HopShell extends StatefulWidget {
  const HopShell({super.key});

  static void open(BuildContext c, int tab) {
    tabNow.value = tab;
    final nav = pages.currentState ?? Navigator.of(c);
    unawaited(nav.pushAndRemoveUntil(PageRouteBuilder<void>(pageBuilder: (_, _, _) => const HopShell(), transitionDuration: Duration.zero), (_) => false));
  }

  @override
  State<HopShell> createState() => _HopShellState();
}

class _HopShellState extends State<HopShell> {
  static int there = 0;
  final Set<int> _made = {};

  @override
  void initState() {
    super.initState();
    there++;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(tellAboutUpdate(context));
    });
  }

  @override
  void dispose() {
    there--;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: tabNow,
    builder: (_, tab, _) {
      _made.add(tab);
      return PopScope(
        canPop: tab == 0,
        onPopInvokedWithResult: (left, _) {
          if (!left) showTab(0);
        },
        child: Scaffold(
          body: IndexedStack(
            index: tab,
            children: [
              for (var i = 0; i < 5; i++)
                !_made.contains(i)
                    ? const SizedBox.shrink()
                    : TickerMode(enabled: i == tab, child: switch (i) { 0 => const ContactsTab(), 1 => const ChannelsTab(), 2 => const MapTab(), 3 => const ToolsTab(), _ => const SettingsTab() }),
            ],
          ),
        ),
      );
    },
  );
}

class HopNav extends StatelessWidget {
  const HopNav({super.key});
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([everything(), tabNow]),
    builder: (context, _) {
      final l = Look.of(context);
      Widget item(int i, IconData icon, IconData full, String label, int count) {
        final on = i == tabNow.value;
        return Expanded(
          child: Semantics(
            selected: on,
            button: true,
            child: InkResponse(
              onTap: () => showTab(i),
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
              item(2, Icons.map_outlined, Icons.map, 'Map', 0),
              item(3, Icons.build_outlined, Icons.build, 'Tools', 0),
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
