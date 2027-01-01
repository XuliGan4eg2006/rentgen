import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../state/app_controller.dart';
import '../../theme/tokens.dart';
import '../home/home_screen.dart';
import '../logs/logs_screen.dart';
import '../servers/servers_screen.dart';
import '../settings/settings_screen.dart';
import '../widgets/app_icon.dart';
import '../widgets/glass.dart';
import 'sidebar.dart';

/// Responsive root shell: desktop sidebar (`>= 720 px`) or mobile bottom
/// navigation bar (`< 720 px`, e.g. Android phones).
class AppShell extends StatefulWidget {
  const AppShell({super.key, required this.app});
  final AppController app;

  @override
  State<AppShell> createState() => _AppShellState();
}

class _AppShellState extends State<AppShell> with WidgetsBindingObserver {
  static const _compactWidthBreakpoint = 720.0;
  static const _compactHeightBreakpoint = 520.0;
  AppSection _section = AppSection.home;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      widget.app.syncFromAndroidWidget();
    }
  }

  Widget _page({required bool compact}) => ClipRect(
    child: AnimatedSwitcher(
      duration: const Duration(milliseconds: 200),
      child: KeyedSubtree(
        key: ValueKey(_section),
        child: switch (_section) {
          AppSection.home => HomeScreen(
            app: widget.app,
            showMobileStatus: compact,
            onOpenSettings: () => setState(() => _section = AppSection.settings),
          ),
          AppSection.servers => ServersScreen(app: widget.app),
          AppSection.logs => LogsScreen(app: widget.app),
          AppSection.settings => SettingsScreen(app: widget.app),
        },
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.app.settings,
      builder: (context, _) => CallbackShortcuts(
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
          child: LayoutBuilder(
            builder: (context, constraints) {
              final compact =
                  constraints.maxWidth < _compactWidthBreakpoint ||
                  constraints.maxHeight < _compactHeightBreakpoint;
              if (!compact) {
                return Scaffold(
                  body: SafeArea(
                    child: Row(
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
                        Expanded(child: _page(compact: false)),
                      ],
                    ),
                  ),
                );
              }
              return Scaffold(
                body: SafeArea(bottom: false, child: _page(compact: true)),
                bottomNavigationBar: _MobileNavBar(
                  key: const Key('mobile-nav'),
                  section: _section,
                  dense: constraints.maxHeight < 480,
                  onSelect: (s) => setState(() => _section = s),
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}

class _MobileNavBar extends StatelessWidget {
  const _MobileNavBar({
    super.key,
    required this.section,
    required this.onSelect,
    this.dense = false,
  });

  final AppSection section;
  final ValueChanged<AppSection> onSelect;
  final bool dense;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: AppColors.sidebar,
        border: Border(top: BorderSide(color: AppColors.sidebarBorder)),
      ),
      child: SafeArea(
        top: false,
        child: SizedBox(
          height: dense ? 52 : 64,
          child: Row(
            children: [
              for (final s in AppSection.values)
                Expanded(
                  child: Hoverable(
                    onTap: () => onSelect(s),
                    builder: (context, _, _) => Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        AnimatedContainer(
                          duration: const Duration(milliseconds: 160),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 16,
                            vertical: 4,
                          ),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(14),
                            color: s == section
                                ? AppColors2.segmentSelected
                                : Colors.transparent,
                          ),
                          child: AppIcon(
                            s.icon,
                            size: 20,
                            color: s == section
                                ? AppColors2.onSegmentSelected
                                : AppColors.onSurfaceVariant,
                          ),
                        ),
                        const SizedBox(height: 3),
                        Text(
                          s.label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: s == section
                                ? FontWeight.w600
                                : FontWeight.w500,
                            color: s == section
                                ? AppColors.onPrimaryContainer
                                : AppColors.label,
                          ),
                        ),
                      ],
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
