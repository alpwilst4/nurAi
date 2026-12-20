// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:get_it/get_it.dart';

import 'bootstrap.dart';
import 'shell/app_shell.dart';
import 'theme/app_theme.dart';
import 'theme/responsive_layout.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const _StartupBootstrapApp());
}

/// Renders an immediate branded loading shell while first-run corpus extraction
/// and SQLite/notification bootstrap finish asynchronously so iOS never freezes
/// on LaunchScreen.
class _StartupBootstrapApp extends StatefulWidget {
  const _StartupBootstrapApp();

  @override
  State<_StartupBootstrapApp> createState() => _StartupBootstrapAppState();
}

class _StartupBootstrapAppState extends State<_StartupBootstrapApp> {
  final ValueNotifier<int> _openLearningTabNotifier = ValueNotifier<int>(0);
  GetIt? _locator;
  Object? _error;

  @override
  void initState() {
    super.initState();
    _bootstrap();
  }

  @override
  void dispose() {
    _openLearningTabNotifier.dispose();
    super.dispose();
  }

  Future<void> _bootstrap() async {
    setState(() => _error = null);
    try {
      final locator = await MobileBootstrap.initializeProduction(
        onOpenLearningTab: () => _openLearningTabNotifier.value++,
      );
      if (!mounted) return;
      setState(() => _locator = locator);
    } catch (err) {
      if (!mounted) return;
      setState(() => _error = err);
    }
  }

  @override
  Widget build(BuildContext context) {
    final locator = _locator;
    if (locator != null) {
      return RisaleNurAiApp(
        locator: locator,
        openLearningTabListenable: _openLearningTabNotifier,
      );
    }

    final error = _error;
    return MaterialApp(
      title: 'Risale-i Nur AI',
      debugShowCheckedModeBanner: false,
      theme: AppThemeBuilder.build(const ReadingSettings()),
      home: Scaffold(
        body: SafeArea(
          child: Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  const Icon(
                    Icons.auto_stories_rounded,
                    size: 52,
                    color: Color(0xFF0F5C52),
                  ),
                  const SizedBox(height: 16),
                  const Text(
                    'Risale-i Nur AI',
                    style: TextStyle(
                      fontSize: 22,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 8),
                  if (error == null) ...<Widget>[
                    const Text(
                      'Külliyat hazırlanıyor...',
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 20),
                    const CircularProgressIndicator(),
                  ] else ...<Widget>[
                    Text(
                      'Başlatma sırasında bir hata oluştu:\n$error',
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 16),
                    FilledButton(
                      onPressed: _bootstrap,
                      child: const Text('Tekrar Dene'),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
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
