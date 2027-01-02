import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'core/paths.dart';
import 'l10n/app_strings.dart';
import 'state/app_controller.dart';
import 'theme/tokens.dart';
import 'ui/shell/app_shell.dart';
import 'ui/shell/window_chrome.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final paths = await AppPaths.get();
  final app = AppController(paths: paths);
  runApp(RentgenApp(app: app));
  unawaited(app.init(onShowWindow: WindowChrome.show));
}

class RentgenApp extends StatelessWidget {
  const RentgenApp({super.key, required this.app});
  final AppController app;

  static const supportedLocales = [
    Locale('en'),
    Locale('ru'),
    Locale('zh'),
  ];

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([app.settings, app]),
      builder: (context, _) {
        AppColors.applyDynamic(app.settings.dynamicColor);
        L10n.setLanguage(app.settings.language);
        return MaterialApp(
          title: 'Rentgen',
          debugShowCheckedModeBanner: false,
          locale: Locale(app.settings.language.code),
          supportedLocales: supportedLocales,
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          theme: buildTheme(),
          themeMode: ThemeMode.dark,
          home: AppShell(app: app),
        );
      },
    );
  }
}
