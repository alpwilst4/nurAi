// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:get_it/get_it.dart';

import 'bootstrap.dart';
import 'shell/app_shell.dart';
import 'theme/app_theme.dart';
import 'theme/responsive_layout.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final openLearningTabNotifier = ValueNotifier<int>(0);
  final locator = await MobileBootstrap.initializeProduction(
    onOpenLearningTab: () => openLearningTabNotifier.value++,
  );
  runApp(
    RisaleNurAiApp(
      locator: locator,
      openLearningTabListenable: openLearningTabNotifier,
    ),
  );
}

class RisaleNurAiApp extends StatefulWidget {
  const RisaleNurAiApp({
    super.key,
    required this.locator,
    this.openLearningTabListenable,
  });

  final GetIt locator;
  final ValueNotifier<int>? openLearningTabListenable;

  @override
  State<RisaleNurAiApp> createState() => _RisaleNurAiAppState();
}

class _RisaleNurAiAppState extends State<RisaleNurAiApp> {
  final ReadingSettingsController _settingsController =
      ReadingSettingsController();

  @override
  void dispose() {
    _settingsController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<ReadingSettings>(
      valueListenable: _settingsController,
      builder: (context, settings, _) {
        return MaterialApp(
          title: 'Risale-i Nur AI',
          debugShowCheckedModeBanner: false,
          theme: AppThemeBuilder.build(settings),
          builder: (context, child) {
            final mq = MediaQuery.of(context);
            return MediaQuery(
              data: mq.copyWith(
                textScaler: TextScaler.linear(settings.effectiveFontScale),
              ),
              child: KeyboardDismissScope(
                child: child ?? const SizedBox.shrink(),
              ),
            );
          },
          home: AppShell(
            locator: widget.locator,
            settingsController: _settingsController,
            openLearningTabListenable: widget.openLearningTabListenable,
          ),
        );
      },
    );
  }
}
