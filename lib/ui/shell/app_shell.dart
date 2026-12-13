import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../state/app_controller.dart';
import '../home/home_screen.dart';
import '../logs/logs_screen.dart';
import '../servers/servers_screen.dart';
import '../settings/settings_screen.dart';
import 'sidebar.dart';

/// Desktop layout: sidebar + content area.
class AppShell extends StatefulWidget {
  const AppShell({super.key, required this.app});
  final AppController app;

  @override
  State<AppShell> createState() => _AppShellState();
}

class _AppShellState extends State<AppShell> {
  AppSection _section = AppSection.home;

  @override
  Widget build(BuildContext context) {
    return CallbackShortcuts(
      bindings: {
        for (final (i, sec) in AppSection.values.indexed)
          SingleActivator(
            LogicalKeyboardKey(LogicalKeyboardKey.digit1.keyId + i),
            meta: true,
          ): () =>
              setState(() => _section = sec),
      },
      child: Focus(
        autofocus: true,
        child: Scaffold(
          body: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ListenableBuilder(
                listenable: widget.app,
                builder: (context, _) => Sidebar(
                  section: _section,
                  app: widget.app,
                  onSelect: (s) => setState(() => _section = s),
                ),
              ),
              Expanded(
                child: ClipRect(
                  child: AnimatedSwitcher(
                    duration: const Duration(milliseconds: 200),
                    child: KeyedSubtree(
                      key: ValueKey(_section),
                      child: switch (_section) {
                        AppSection.home => HomeScreen(
                          app: widget.app,
                          onOpenSettings: () =>
                              setState(() => _section = AppSection.settings),
                        ),
                        AppSection.servers => ServersScreen(app: widget.app),
                        AppSection.logs => LogsScreen(app: widget.app),
                        AppSection.settings => SettingsScreen(app: widget.app),
                      },
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
