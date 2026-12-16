import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:omi/brand/brand.dart';
import 'package:omi/integrations/texzel/texzel_access.dart';
import 'package:omi/pages/chats/chats_page.dart';
import 'package:omi/pages/home/home_page.dart';
import 'package:omi/pages/more/more_page.dart';
import 'package:omi/pages/recordings/recordings_controller.dart';
import 'package:omi/pages/recordings/recordings_page.dart';
import 'package:omi/pages/tasks/tasks_page.dart';
import 'package:omi/pages/texzel/texzel_ui.dart';
import 'package:provider/provider.dart';

/// The places of the bottom bar, in the order of the web app.
enum ShellTab {
  home('Home', Icons.home_outlined, Icons.home),
  recordings('Recordings', Icons.mic_none, Icons.mic),
  chats('Chats', Icons.chat_bubble_outline, Icons.chat_bubble),
  tasks('Tasks', Icons.check_circle_outline, Icons.check_circle),
  more('More', Icons.menu, Icons.menu);

  const ShellTab(this.label, this.icon, this.selectedIcon);
  final String label;
  final IconData icon;
  final IconData selectedIcon;
}

/// Gives the pages inside a tab a way to change tab and to ask the shell to read the connection again.
class ShellScope extends InheritedWidget {
  const ShellScope({super.key, required this.shell, required super.child});
  final AppShellState shell;

  static AppShellState? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<ShellScope>()?.shell;
  static AppShellState of(BuildContext context) => maybeOf(context)!;

  @override
  bool updateShouldNotify(ShellScope oldWidget) => shell != oldWidget.shell;
}

/// The frame of the app: a bottom bar (a side rail from 600 dp), and one page stack for each tab.
///
/// The bar shows Home, Recordings, Chats, Tasks and More once a server was set up, and Home, Recordings and More before.
/// It depends on "a server was set up" and never on "the server answers now".
///
/// A tab is built the first time it is opened and is then kept, so its stack, its scroll and its state stay where they were.
/// Back goes up inside the tab, then to Home, then leaves the app by moving it to the back (the Bluetooth service goes on).
class AppShell extends StatefulWidget {
  const AppShell({super.key, this.controller, this.pageFor, this.leaveApp});

  /// The list of the phone's recordings. The shell makes one when none is given, and owns it then.
  final RecordingsController? controller;

  /// Replaces the first page of a tab (tests).
  final Widget Function(ShellTab tab)? pageFor;

  /// Replaces moving the app to the back (tests).
  final VoidCallback? leaveApp;

  /// The tabs for a state of the server. Chats and Tasks come with a server.
  static List<ShellTab> tabsFor({required bool hasServer}) =>
      hasServer ? ShellTab.values : const [ShellTab.home, ShellTab.recordings, ShellTab.more];

  /// The width from which the bar becomes a side rail.
  static const railFrom = 600.0;

  @override
  State<AppShell> createState() => AppShellState();
}

class AppShellState extends State<AppShell> with WidgetsBindingObserver {
  // Back on the first page of Home minimizes the app (moves the task to back) rather than finishing MainActivity:
  // finishing would tear down the Bluetooth foreground service and drop its persistent notification.
  static const _systemChannel = MethodChannel('com.texzel.app/system');

  late final RecordingsController _controller = widget.controller ?? (RecordingsController()..init());
  final _navigators = {for (final t in ShellTab.values) t: GlobalKey<NavigatorState>()};
  final _built = <ShellTab>{ShellTab.home};
  ShellTab _tab = ShellTab.home;
  late bool _hasServer = TexzelAccess.isSetUp();

  ShellTab get tab => _tab;
  bool get hasServer => _hasServer;
  RecordingsController get recordings => _controller;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    TexzelAccess.changes.addListener(refresh);
  }

  @override
  void dispose() {
    TexzelAccess.changes.removeListener(refresh);
    WidgetsBinding.instance.removeObserver(this);
    if (widget.controller == null) _controller.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) refresh();
  }

  /// Reads what is saved about the server again. The bar changes when a server was set up or taken away.
  void refresh() {
    final now = TexzelAccess.isSetUp();
    if (!mounted || now == _hasServer) return;
    setState(() {
      _hasServer = now;
      if (!AppShell.tabsFor(hasServer: now).contains(_tab)) _tab = ShellTab.home;
    });
  }

  void goTo(ShellTab tab) {
    if (!AppShell.tabsFor(hasServer: _hasServer).contains(tab)) return;
    setState(() {
      _tab = tab;
      _built.add(tab);
    });
  }

  void _select(ShellTab tab) {
    if (tab == _tab) {
      // The tab that is open: go back to its first page.
      _navigators[tab]!.currentState?.popUntil((r) => r.isFirst);
      return;
    }
    goTo(tab);
  }

  Future<void> _back() async {
    final nav = _navigators[_tab]!.currentState;
    // maybePop is true when a page went away or asked to keep the back press (a list in selection mode), false on the first page.
    if (nav != null && await nav.maybePop()) return;
    if (!mounted) return;
    if (_tab != ShellTab.home) {
      setState(() => _tab = ShellTab.home);
      return;
    }
    _leave();
  }

  void _leave() {
    if (widget.leaveApp != null) {
      widget.leaveApp!();
    } else if (Platform.isAndroid) {
      unawaited(_systemChannel.invokeMethod('moveTaskToBack'));
    }
  }

  Widget _firstPage(ShellTab tab) {
    if (widget.pageFor != null) return widget.pageFor!(tab);
    return switch (tab) {
      ShellTab.home => const HomePage(),
      ShellTab.recordings => RecordingsPage(controller: _controller),
      ShellTab.chats => const ChatsPage(),
      ShellTab.tasks => const TasksPage(),
      ShellTab.more => const MorePage(),
    };
  }

  // A tab's own Navigator tells the system "nothing to pop" on its first page, which would turn the system back handling off.
  // The shell always handles Back (see [_back]), so it says so itself and keeps those notices from reaching the system.
  Widget _stack(ShellTab tab) => HeroControllerScope.none(
        child: NotificationListener<NavigationNotification>(
          onNotification: (_) {
            const NavigationNotification(canHandlePop: true).dispatch(context);
            return true;
          },
          child: Navigator(
            key: _navigators[tab],
            onGenerateRoute: (settings) => MaterialPageRoute<void>(settings: settings, builder: (_) => _firstPage(tab)),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final tabs = AppShell.tabsFor(hasServer: _hasServer);
    final index = tabs.indexOf(_tab).clamp(0, tabs.length - 1);
    final wide = MediaQuery.sizeOf(context).width >= AppShell.railFrom;
    final keyboard = MediaQuery.viewInsetsOf(context).bottom > 0;
    final body = IndexedStack(
      index: index,
      children: [
        for (final t in tabs)
          KeyedSubtree(key: ValueKey(t), child: _built.contains(t) ? _stack(t) : const SizedBox.shrink())
      ],
    );
    return ShellScope(
      shell: this,
      child: ChangeNotifierProvider<RecordingsController>.value(
        value: _controller,
        child: PopScope(
          canPop: false,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop) unawaited(_back());
          },
          child: Theme(
            data: Theme.of(context).copyWith(
              navigationBarTheme: _barTheme(),
              navigationRailTheme: _railTheme(),
            ),
            child: Scaffold(
              backgroundColor: MC.main,
              body: wide
                  ? Row(children: [
                      SafeArea(
                        right: false,
                        child: NavigationRail(
                          selectedIndex: index,
                          onDestinationSelected: (i) => _select(tabs[i]),
                          labelType: NavigationRailLabelType.all,
                          destinations: [
                            for (final t in tabs)
                              NavigationRailDestination(
                                  icon: Icon(t.icon), selectedIcon: Icon(t.selectedIcon), label: Text(t.label))
                          ],
                        ),
                      ),
                      const VerticalDivider(width: 1, thickness: 1, color: MC.border),
                      Expanded(child: body),
                    ])
                  : body,
              // The bar goes while the keyboard is open, so a tap meant for a text box cannot hit a tab.
              bottomNavigationBar: wide || keyboard
                  ? null
                  : DecoratedBox(
                      decoration: const BoxDecoration(border: Border(top: BorderSide(color: MC.border))),
                      // The bar keeps its labels on one line: labels are not scaled, as text above 100 percent would wrap a label in the middle of a word.
                      child: MediaQuery.withClampedTextScaling(
                        maxScaleFactor: 1.0,
                        child: NavigationBar(
                        selectedIndex: index,
                        onDestinationSelected: (i) => _select(tabs[i]),
                        labelBehavior: NavigationDestinationLabelBehavior.alwaysShow,
                        destinations: [
                          for (final t in tabs)
                            NavigationDestination(
                                icon: Icon(t.icon), selectedIcon: Icon(t.selectedIcon), label: t.label, tooltip: '')
                        ],
                      ),
                      ),
                    ),
            ),
          ),
        ),
      ),
    );
  }

  NavigationBarThemeData _barTheme() => NavigationBarThemeData(
        height: 64,
        backgroundColor: MC.app,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        indicatorColor: MC.pill,
        indicatorShape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
        iconTheme: WidgetStateProperty.resolveWith(
            (s) => IconThemeData(size: 24, color: s.contains(WidgetState.selected) ? MC.text : MC.text3)),
        labelTextStyle: WidgetStateProperty.resolveWith((s) => TextStyle(
              fontFamily: BrandFonts.ui,
              fontFamilyFallback: BrandFonts.fallback,
              fontSize: 12,
              height: 16 / 12,
              fontWeight: s.contains(WidgetState.selected) ? FontWeight.w600 : FontWeight.w500,
              color: s.contains(WidgetState.selected) ? MC.text : MC.text3,
            )),
      );

  NavigationRailThemeData _railTheme() => NavigationRailThemeData(
        backgroundColor: MC.app,
        indicatorColor: MC.pill,
        indicatorShape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
        minWidth: 72,
        selectedIconTheme: const IconThemeData(size: 24, color: MC.text),
        unselectedIconTheme: const IconThemeData(size: 24, color: MC.text3),
        selectedLabelTextStyle:
            const TextStyle(fontFamily: BrandFonts.ui, fontFamilyFallback: BrandFonts.fallback, fontSize: 12, height: 16 / 12, fontWeight: FontWeight.w600, color: MC.text),
        unselectedLabelTextStyle:
            const TextStyle(fontFamily: BrandFonts.ui, fontFamilyFallback: BrandFonts.fallback, fontSize: 12, height: 16 / 12, fontWeight: FontWeight.w500, color: MC.text3),
      );
}
