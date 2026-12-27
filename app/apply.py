"""Turns a copy of MeshCore Open into the HopCell app: python apply.py <folder>

Every change to their files is here. Each must match exactly once, so a new version of theirs that
no longer fits stops the build instead of making a broken app."""
import pathlib
import shutil
import subprocess
import sys

here = pathlib.Path(__file__).resolve().parent
app = pathlib.Path(sys.argv[1])


def edit(name, *changes):
    path = app / name
    text = path.read_text(encoding="utf-8")
    for old, new in changes:
        assert text.count(old) == 1, f"{name}: found {text.count(old)} times: {old[:60]!r}"
        text = text.replace(old, new)
    path.write_text(text, encoding="utf-8", newline="\n")


shutil.copytree(here / "lib/hopcell", app / "lib/hopcell", dirs_exist_ok=True)
shutil.copytree(here / "test/hopcell", app / "test/hopcell", dirs_exist_ok=True)
(app / "android/app/src/main/hopcell").mkdir(exist_ok=True)
shutil.copy(here / "android/CMakeLists.txt", app / "android/app/src/main/hopcell/CMakeLists.txt")

WEIGHTS = (("Regular", 400), ("Medium", 500), ("SemiBold", 600), ("Bold", 700))
for f in (here / "fonts").glob("*.*"):
    shutil.copy(f, app / "assets/fonts" / f.name)
fonts = "".join(f"    - family: {family}\n      fonts:\n" + "".join(f"        - asset: assets/fonts/{file}-{name}.ttf\n          weight: {w}\n" for name, w in WEIGHTS)
                for family, file in (("Barlow", "Barlow"), ("Barlow Semi Condensed", "BarlowSemiCondensed")))
edit("pubspec.yaml",
     ("  chess_vectors_flutter: ^1.1.0\n", "  chess_vectors_flutter: ^1.1.0\n  record: ^7.2.0\n  flutter_pcm_sound: ^3.3.3\n"),
     ("  fonts:\n    - family: Inter\n", "  fonts:\n" + fonts + "    - family: Inter\n"))

# Our own screens come first: the first page, the page after connecting, chats and notifications.
edit("lib/main.dart",
     ("import 'games/chess/chess_link.dart';\n", "import 'games/chess/chess_link.dart';\nimport 'hopcell/connect.dart';\nimport 'hopcell/home.dart';\nimport 'hopcell/link.dart';\nimport 'hopcell/look.dart';\n"),
     ("import 'screens/channels_screen.dart';\n", ""),
     ("import 'screens/connect_screen.dart';\n", ""),
     ("? const ChannelsScreen()\n      : const ConnectScreen()", "? const HopShell()\n      : const FindRadioScreen()"),
     ("title: 'MeshCore Open'", "title: 'HopCell'"),
     ("  final networkMapUploadService = NetworkMapUploadService(\n", "  HopCellLink.instance.attach(connector);\n  addFontLicence();\n\n  final networkMapUploadService = NetworkMapUploadService(\n"))
edit("lib/utils/main_navigation.dart",
     ("import '../screens/channels_screen.dart';", "import '../hopcell/home.dart';"),
     ("const ChannelsScreen()", "const HopShell()"))
edit("lib/services/notification_navigator.dart",
     ("import '../screens/channel_chat_screen.dart';\n", "import '../hopcell/chat.dart';\n"),
     ("          builder: (_) =>\n              ChatScreen(contact: contact, initialUnreadCount: unread),", "          builder: (_) => contact.type == advTypeChat\n              ? ConversationScreen(person: contact)\n              : ChatScreen(contact: contact, initialUnreadCount: unread),"),
     ("      final unread = connector.getUnreadCountForChannelIndex(index);\n      connector.markChannelRead(index);\n", ""),
     ("          builder: (_) =>\n              ChannelChatScreen(channel: channel, initialUnreadCount: unread),", "          builder: (_) => ConversationScreen(group: channel),"))
edit("lib/widgets/node_info_sheet.dart",
     ("import '../l10n/app_localizations.dart';\n", "import '../hopcell/chat.dart';\nimport '../l10n/app_localizations.dart';\n"),
     ("              final unread = connector.getUnreadCountForContactKey(\n                contact.publicKeyHex,\n              );\n              Navigator.pop(sheetContext);\n", "              Navigator.pop(sheetContext);\n"),
     ("                  builder: (context) =>\n                      ChatScreen(contact: contact, initialUnreadCount: unread),", "                  builder: (context) => ConversationScreen(person: contact),"))
edit("lib/widgets/connect_sheet.dart",
     ("import '../l10n/l10n.dart';\n", "import '../hopcell/connect.dart';\nimport '../l10n/l10n.dart';\n"),
     ("import '../screens/connect_screen.dart';\n", ""),
     ("    final transport = switch (lastRadio?.transport) {\n      LastRadio.transportUsb => MeshCoreTransportType.usb,\n      LastRadio.transportTcp => MeshCoreTransportType.tcp,\n      _ => MeshCoreTransportType.bluetooth,\n    };\n", ""),
     ("        builder: (_) => ConnectScreen(initialTransport: transport),\n", "        builder: (_) => const FindRadioScreen(),\n"))
# Their less-used screens keep their layout, with our tabs and signal on them.
(app / "lib/widgets/quick_switch_bar.dart").write_text("""import 'package:flutter/material.dart';

import '../hopcell/home.dart';

/// HopCell's tabs, on the screens that came from MeshCore Open.
class QuickSwitchBar extends StatelessWidget {
  final int selectedIndex;
  final ValueChanged<int> onDestinationSelected;
  final int contactsUnreadCount;
  final int channelsUnreadCount;
  final bool highContrast;

  const QuickSwitchBar({
    super.key,
    required this.selectedIndex,
    required this.onDestinationSelected,
    this.contactsUnreadCount = 0,
    this.channelsUnreadCount = 0,
    this.highContrast = false,
  });

  @override
  Widget build(BuildContext context) => HopNav(
    tab: selectedIndex == 2 ? 2 : 0,
    onPick: (i) => HopShell.open(context, i),
  );
}
""", encoding="utf-8", newline="\n")
edit("lib/widgets/app_bar.dart",
     ("import '../l10n/l10n.dart';\n", "import '../hopcell/screens.dart';\nimport '../l10n/l10n.dart';\n"),
     ("                  if (showBattery) BatteryIndicator(connector: connector),\n                  if (showSnr) SNRIndicator(connector: connector),\n                  if (connector.supportsCompanionRadioStats)\n",
      "                  if (availableWidth >= 220) const SignalPill(dot: false),\n                  if (showBattery && (availableWidth < 220 || availableWidth >= 300))\n                    BatteryIndicator(connector: connector),\n                  if (showSnr && availableWidth < 220)\n                    SNRIndicator(connector: connector),\n                  if (connector.supportsCompanionRadioStats)\n"))
edit("lib/screens/connect_screen.dart",
     # No ads: theirs is a shop link, with its text looked up on the internet at every start.
     ("import '../widgets/get_node_banner.dart';\n", ""),
     ("      bottomNavigationBar: const GetNodeBanner(),\n", "      bottomNavigationBar: const SafeArea(top: false, child: SizedBox.shrink()),\n"))


def between(text, start, end, new):
    assert text.count(start) == 1, start
    a = text.index(start)
    return text[:a] + new + text[text.index(end, a):]


# Their dot blinked for 2 seconds after any airtime, which on a busy network is always.
path = app / "lib/widgets/radio_stats_entry.dart"
text = path.read_text(encoding="utf-8")
for old, new in (("AirActivityDot(\n              active: connector.radioStatsAirActivityPulse,\n            )", "DataDot(frames: connector.receivedFrames)"),
                 ("import 'dart:async';\n\n", ""), ("import 'mesh_ui.dart';\n", "import '../hopcell/data_dot.dart';\n")):
    assert text.count(old) == 1, old
    text = text.replace(old, new)
path.write_text(text[:text.index("class AirActivityDot extends")].rstrip() + "\n", encoding="utf-8", newline="\n")

# Colours, lettering and corners, for every screen.
path = app / "lib/theme/mesh_theme.dart"
text = path.read_text(encoding="utf-8")
for name in ("dark", "light"):
    look = {"dark": "night", "light": "day"}[name]
    text = between(text, f"    const scheme = ColorScheme.{name}(", "    return _build(", f"    final scheme = Look.{look}.scheme;\n")
stock = "      MeshBubbleTheme.standard,\n      MeshIconTheme.none,\n      MeshMapTheme.standard,\n"
assert text.count(stock) == 2
text = text.replace(stock, "      MeshBubbleTheme(me: scheme.primaryContainer, meBorder: scheme.primary, meInk: scheme.onSurface),\n      MeshIconTheme.none,\n      MeshMapTheme(accent: scheme.secondary, followsTheme: true),\n")
a = text.index("  static ThemeData _build(")
b = text.index("  /// Mono text style", a)
body = text[a:b]
assert body.count("MeshRadii.pill") == 6, body.count("MeshRadii.pill")
body = body.replace("MeshRadii.pill", "MeshRadii.md")
for old, new, n in (("fontWeight: FontWeight.w600,\n            fontSize: 14,", "fontWeight: FontWeight.w600,\n            fontSize: 16.5,", 2),
                    ("          fontFamily: MeshFonts.sans,\n          fontFamilyFallback: MeshFonts.sansFallback,\n          fontSize: 20,\n          fontWeight: FontWeight.w600,", "          fontFamily: 'Barlow Semi Condensed',\n          fontFamilyFallback: MeshFonts.sansFallback,\n          fontSize: 23,\n          fontWeight: FontWeight.w700,", 1),
                    ("          fontSize: 12.5,", "          fontSize: 15,", 1),
                    ("        fillColor: scheme.surfaceContainerHigh,", "        fillColor: scheme.surfaceContainerLow,", 1)):
    assert body.count(old) == n, (old, body.count(old))
    body = body.replace(old, new)
text = text[:a] + body + text[b:]
for old, new in (("static const sans = 'Inter';", "static const sans = 'Barlow';"), ("import '../models/custom_theme.dart';\n", "import '../hopcell/look.dart';\nimport '../models/custom_theme.dart';\n")):
    assert text.count(old) == 1, old
    text = text.replace(old, new)
path.write_text(text, encoding="utf-8", newline="\n")

for name in ("lib/widgets/get_node_banner.dart", "lib/services/node_banner_service.dart",
             "test/widgets/get_node_banner_test.dart", "test/services/node_banner_service_test.dart"):
    (app / name).unlink()
for path in (app / "lib").rglob("*.dart"):
    text = path.read_text(encoding="utf-8")
    assert not any(x in text for x in ("GetNodeBanner", "NodeBannerService", "_banner.meshcoreopen.org")), f"{path}: an ad"
edit("android/app/src/main/AndroidManifest.xml",
     ('android:label="MeshCore Open"', 'android:label="HopCell"'),
     ('    <uses-permission android:name="android.permission.CAMERA"/>\n', '    <uses-permission android:name="android.permission.CAMERA"/>\n    <uses-permission android:name="android.permission.RECORD_AUDIO"/>\n    <uses-permission android:name="android.permission.REQUEST_INSTALL_PACKAGES"/>\n'),
     ('        <!-- Monochrome small icon', '''        <!-- The app's own updates -->
        <provider
            android:name=".UpdateFiles"
            android:authorities="${applicationId}.update"
            android:exported="false"
            android:grantUriPermissions="true">
            <meta-data
                android:name="android.support.FILE_PROVIDER_PATHS"
                android:resource="@xml/hopcell_update" />
        </provider>
        <!-- Monochrome small icon'''))
main = app / "android/app/src/main"
shutil.copy(here / "android/UpdateInstaller.kt", main / "kotlin/com/meshcore/meshcore_open/UpdateInstaller.kt")
(main / "res/xml").mkdir(exist_ok=True)
(main / "res/xml/hopcell_update.xml").write_text('<paths>\n    <cache-path name="update" path="update/" />\n</paths>\n', encoding="utf-8", newline="\n")
edit("android/app/src/main/kotlin/com/meshcore/meshcore_open/MainActivity.kt",
     ("        engine.plugins.add(MeshcoreUsbFunctions())\n", "        engine.plugins.add(MeshcoreUsbFunctions())\n        engine.plugins.add(UpdateInstaller())\n"))
edit("android/app/build.gradle.kts",
     ('applicationId = "com.meshcore.meshcore_open"', 'applicationId = "io.github.bclml.hopcell"'),
     ("    signingConfigs {\n        create", '    externalNativeBuild {\n        cmake {\n            path = file("src/main/hopcell/CMakeLists.txt")\n        }\n    }\n\n    signingConfigs {\n        create'))
subprocess.run([sys.executable, here / "icon/make.py", app / "android/app/src/main/res"], check=True)
print("HopCell added")
