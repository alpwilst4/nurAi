import 'package:flutter/foundation.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nurai_mobile/bootstrap.dart';
import 'package:nurai_mobile/features/settings/settings_page.dart';
import 'package:nurai_mobile/main.dart';
import 'package:nurai_mobile/services/native_device_runtime_bridge.dart';
import 'package:nurai_mobile/services/on_device_speech_service.dart';

final class _StaticTelemetryPort implements DeviceTelemetryPort {
  const _StaticTelemetryPort();

  @override
  Future<DeviceTelemetrySnapshot> readTelemetry() async {
    return const DeviceTelemetrySnapshot(
      totalRamMb: 4096,
      availableRamMb: 1800,
      isMemoryUnderPressure: false,
      isThermallyThrottled: false,
      batteryPercent: 85,
      isLowBattery: false,
      platform: 'ios',
    );
  }
}

bool _isTextInputFocused() {
  final primary = FocusManager.instance.primaryFocus;
  if (primary == null || primary is FocusScopeNode) return false;
  final ctx = primary.context;
  if (ctx == null) return false;
  return ctx.widget is EditableText ||
      ctx.findAncestorWidgetOfExactType<EditableText>() != null;
}

void main() {
  const viewports = <({String label, Size size, TargetPlatform platform})>[
    (
      label: 'iPhone SE / Compact 320x568',
      size: Size(320, 568),
      platform: TargetPlatform.iOS,
    ),
    (
      label: 'Android Compact 360x800',
      size: Size(360, 800),
      platform: TargetPlatform.android,
    ),
    (
      label: 'iPhone 13 390x844',
      size: Size(390, 844),
      platform: TargetPlatform.iOS,
    ),
    (
      label: 'Large Phone 430x932',
      size: Size(430, 932),
      platform: TargetPlatform.iOS,
    ),
    (
      label: 'Landscape Phone 844x390',
      size: Size(844, 390),
      platform: TargetPlatform.iOS,
    ),
    (
      label: 'Tablet / Desktop 1024x768',
      size: Size(1024, 768),
      platform: TargetPlatform.android,
    ),
  ];

  for (final vp in viewports) {
    testWidgets(
      'Responsive zero-overflow sweep across Home, Library, Guidance, Saved, Reader & Settings on ${vp.label}',
      (WidgetTester tester) async {
        debugDefaultTargetPlatformOverride = vp.platform;
        tester.view.physicalSize = vp.size;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          debugDefaultTargetPlatformOverride = null;
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final locator = MobileBootstrap.createLocator(
          telemetryOverride: const _StaticTelemetryPort(),
        );
        await tester.pumpWidget(RisaleNurAiApp(locator: locator));
        await tester.pumpAndSettle();
        expect(
          tester.takeException(),
          isNull,
          reason: 'Home overflow on ${vp.label}',
        );

        // Library tab
        await tester.tap(find.text('Kitaplar'));
        await tester.pumpAndSettle();
        expect(
          tester.takeException(),
          isNull,
          reason: 'Library overflow on ${vp.label}',
        );

        // Guidance (Sor) tab: unfocused startup + submit + zero overflow
        await tester.tap(find.text('Sor'));
        await tester.pumpAndSettle();
        expect(_isTextInputFocused(), isFalse);
        expect(tester.testTextInput.isVisible, isFalse);
        expect(
          tester.takeException(),
          isNull,
          reason: 'Guidance empty overflow on ${vp.label}',
        );

        final chatInput = find.byKey(const Key('guidance_narrative_input'));
        await tester.tap(chatInput);
        await tester.pump();
        expect(_isTextInputFocused(), isTrue);
        expect(tester.testTextInput.isVisible, isTrue);

        await tester.enterText(chatInput, 'Tevekkül nedir?');
        await tester.testTextInput.receiveAction(TextInputAction.send);
        await tester.pumpAndSettle();
        expect(_isTextInputFocused(), isFalse);
        expect(tester.testTextInput.isVisible, isFalse);
        expect(find.byKey(const Key('companion_bubble_0')), findsOneWidget);
        expect(
          tester.takeException(),
          isNull,
          reason: 'Guidance answer overflow on ${vp.label}',
        );

        // Saved tab
        await tester.tap(find.text('Kaydedilenler'));
        await tester.pumpAndSettle();
        expect(
          tester.takeException(),
          isNull,
          reason: 'Saved overflow on ${vp.label}',
        );

        // Home -> Reader -> verify zero overflow
        await tester.tap(find.text('Ana Sayfa'));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('home_read_now_button')));
        await tester.pumpAndSettle();
        expect(
          tester.takeException(),
          isNull,
          reason: 'Reader overflow on ${vp.label}',
        );

        // Pop Reader -> open Settings -> Pack Manager
        Navigator.of(tester.element(find.byKey(const Key('reader_toc_button'))))
            .pop();
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('home_settings_button')));
        await tester.pumpAndSettle();
        expect(
          tester.takeException(),
          isNull,
          reason: 'Settings overflow on ${vp.label}',
        );

        final settingsScrollable = find.descendant(
          of: find.byType(SettingsPage),
          matching: find.byType(Scrollable),
        ).first;
        final packBtn = find.byKey(const Key('home_pack_manager_button'));
        await tester.scrollUntilVisible(
          packBtn,
          200,
          scrollable: settingsScrollable,
        );
        await tester.ensureVisible(packBtn);
        await tester.pumpAndSettle();
        await tester.tap(packBtn);
        await tester.pumpAndSettle();
        expect(
          tester.takeException(),
          isNull,
          reason: 'Pack manager overflow on ${vp.label}',
        );
      },
    );
  }

  testWidgets(
    'Universal tap-outside dismisses keyboard on Home, Library, Guidance, Settings, and Reader sheets',
    (WidgetTester tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      tester.view.physicalSize = const Size(360, 780);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        debugDefaultTargetPlatformOverride = null;
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final locator = MobileBootstrap.createLocator(
        telemetryOverride: const _StaticTelemetryPort(),
      );
      await tester.pumpWidget(RisaleNurAiApp(locator: locator));
      await tester.pumpAndSettle();

      // 1. Home search field -> tap header title -> keyboard closes
      await tester.tap(find.byKey(const Key('home_quick_search_field')));
      await tester.pump();
      expect(_isTextInputFocused(), isTrue);
      expect(tester.testTextInput.isVisible, isTrue);

      await tester.tap(find.text('Risale-i Nur AI'));
      await tester.pump();
      expect(_isTextInputFocused(), isFalse);
      expect(tester.testTextInput.isVisible, isFalse);

      // 2. Library search field -> tap title -> keyboard closes
      await tester.tap(find.text('Kitaplar'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('library_search_input')));
      await tester.pump();
      expect(_isTextInputFocused(), isTrue);
      expect(tester.testTextInput.isVisible, isTrue);

      await tester.tap(find.text('Kitaplar').first);
      await tester.pump();
      expect(_isTextInputFocused(), isFalse);
      expect(tester.testTextInput.isVisible, isFalse);

      // 3. Settings BYOK key input -> tap Settings AppBar title -> keyboard closes
      await tester.tap(find.text('Ana Sayfa'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('home_settings_button')));
      await tester.pumpAndSettle();

      final settingsScrollable = find.descendant(
        of: find.byType(SettingsPage),
        matching: find.byType(Scrollable),
      ).first;
      final aiSelector = find.byKey(const Key('settings_ai_mode_selector'));
      await tester.scrollUntilVisible(
        aiSelector,
        200,
        scrollable: settingsScrollable,
      );
      await tester.ensureVisible(aiSelector);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Anahtarım'));
      await tester.pumpAndSettle();

      final byokField = find.byKey(const Key('settings_byok_key_input'));
      await tester.scrollUntilVisible(
        byokField,
        150,
        scrollable: settingsScrollable,
      );
      await tester.ensureVisible(byokField);
      await tester.pumpAndSettle();
      await tester.tap(byokField);
      await tester.pump();
      expect(_isTextInputFocused(), isTrue);
      expect(tester.testTextInput.isVisible, isTrue);

      await tester.tap(find.text('Ayarlar'));
      await tester.pump();
      expect(_isTextInputFocused(), isFalse);
      expect(tester.testTextInput.isVisible, isFalse);

      Navigator.of(tester.element(find.text('Ayarlar'))).pop();
      await tester.pumpAndSettle();

      // 4. Reader Notes bottom sheet -> tap sheet header -> keyboard closes
      await tester.tap(find.byKey(const Key('home_read_now_button')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('note_SYN-TR-YEIS-001')));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('reader_note_input')));
      await tester.pump();
      expect(_isTextInputFocused(), isTrue);
      expect(tester.testTextInput.isVisible, isTrue);

      await tester.tap(find.text('Kişisel Notlar'));
      await tester.pump();
      expect(_isTextInputFocused(), isFalse);
      expect(tester.testTextInput.isVisible, isFalse);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Easy View large font scale stays overflow-free on compact 320x568 phone',
    (WidgetTester tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      tester.view.physicalSize = const Size(320, 568);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        debugDefaultTargetPlatformOverride = null;
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final locator = MobileBootstrap.createLocator(
        telemetryOverride: const _StaticTelemetryPort(),
      );
      await tester.pumpWidget(RisaleNurAiApp(locator: locator));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('home_settings_button')));
      await tester.pumpAndSettle();
      final settingsScrollable = find.descendant(
        of: find.byType(SettingsPage),
        matching: find.byType(Scrollable),
      ).first;
      final easyToggle = find.byKey(const Key('easy_view_toggle'));
      await tester.scrollUntilVisible(
        easyToggle,
        150,
        scrollable: settingsScrollable,
      );
      await tester.ensureVisible(easyToggle);
      await tester.pumpAndSettle();
      await tester.tap(easyToggle);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      Navigator.of(tester.element(find.text('Ayarlar'))).pop();
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      await tester.tap(find.text('Sor'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Voice active recording panel and long error banner stay overflow-free on compact 320x568 phone',
    (WidgetTester tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      tester.view.physicalSize = const Size(320, 568);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        debugDefaultTargetPlatformOverride = null;
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final speech = _CompactVoiceFakeSpeech();
      final locator = MobileBootstrap.createLocator(
        speechInputOverride: speech,
        telemetryOverride: const _StaticTelemetryPort(),
      );
      await tester.pumpWidget(RisaleNurAiApp(locator: locator));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Sor'));
      await tester.pumpAndSettle();

      // Active voice panel with level bars + elapsed timer + Cancel + Done
      await tester.tap(find.byKey(const Key('guidance_voice_input_button')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('guidance_voice_active_panel')), findsOneWidget);
      expect(find.byKey(const Key('guidance_voice_done_button')), findsOneWidget);
      expect(tester.takeException(), isNull);

      // Long Turkish offline error message renders fully unwrapped with zero overflow
      const longErr =
          'Cihaz içi çevrimdışı Türkçe ses paketi bulunamadı; gizlilik gereği buluta ses gönderilmedi.';
      speech.onPhase?.call(VoiceInputPhase.error, longErr);
      await tester.pumpAndSettle();
      expect(find.text(longErr), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}

final class _CompactVoiceFakeSpeech implements OnDeviceSpeechInputPort {
  bool _active = false;
  void Function(VoiceInputPhase phase, String message)? onPhase;

  @override
  bool get isListening => _active;

  @override
  Future<bool> initialize() async => true;

  @override
  Future<String?> startTurkishOnDeviceListening({
    required void Function(String recognizedText) onTranscript,
    required void Function(String statusMessage) onStatus,
    void Function(VoiceInputPhase phase, String message)? onPhaseChanged,
    void Function(double normalizedLevel)? onSoundLevel,
  }) async {
    _active = true;
    onPhase = onPhaseChanged;
    const msg = 'Dinleniyor (yalnızca cihaz içi · buluta ses gitmez)...';
    onPhaseChanged?.call(VoiceInputPhase.listening, msg);
    onStatus(msg);
    onSoundLevel?.call(0.6);
    return null;
  }

  @override
  Future<void> stopListening() async => _active = false;
}
