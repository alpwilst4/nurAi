import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:audio_data/audio_data.dart';
import 'package:core_domain/core_domain.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guidance_data/guidance_data.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:nurai_mobile/bootstrap.dart';
import 'package:nurai_mobile/main.dart';
import 'package:nurai_mobile/services/app_endpoints_config.dart';
import 'package:nurai_mobile/services/edge_worker_http_clients.dart';
import 'package:nurai_mobile/services/native_device_runtime_bridge.dart';
import 'package:nurai_mobile/services/on_device_speech_service.dart';
import 'package:nurai_mobile/services/pack_and_model_manager.dart';
import 'package:updater_data/updater_data.dart';
import 'package:updater_domain/updater_domain.dart';
import 'package:vault_domain/vault_domain.dart';

final class _FakeOnDeviceSpeech implements OnDeviceSpeechInputPort {
  bool _listening = false;

  @override
  bool get isListening => _listening;

  @override
  Future<bool> initialize() async => true;

  @override
  Future<String?> startTurkishOnDeviceListening({
    required void Function(String recognizedText) onTranscript,
    required void Function(String statusMessage) onStatus,
    void Function(VoiceInputPhase phase, String message)? onPhaseChanged,
    void Function(double normalizedLevel)? onSoundLevel,
  }) async {
    _listening = true;
    onTranscript('İşimi kaybettim, geçim korkusu ve umutsuzluk içindeyim.');
    _listening = false;
    const msg = 'Sesli aktarım tamamlandı (yalnızca cihaz içi).';
    onPhaseChanged?.call(VoiceInputPhase.completed, msg);
    onStatus(msg);
    return null;
  }

  @override
  Future<void> stopListening() async => _listening = false;
}

final class _PersistentFakeSpeech implements OnDeviceSpeechInputPort {
  _PersistentFakeSpeech({this.startupCompleter});

  final Completer<void>? startupCompleter;
  bool _listening = false;
  int stopCalls = 0;
  void Function(String recognizedText)? lastOnTranscript;
  void Function(String statusMessage)? lastOnStatus;
  void Function(VoiceInputPhase phase, String message)? lastOnPhaseChanged;
  void Function(double normalizedLevel)? lastOnSoundLevel;

  @override
  bool get isListening => _listening;

  @override
  Future<bool> initialize() async => true;

  @override
  Future<String?> startTurkishOnDeviceListening({
    required void Function(String recognizedText) onTranscript,
    required void Function(String statusMessage) onStatus,
    void Function(VoiceInputPhase phase, String message)? onPhaseChanged,
    void Function(double normalizedLevel)? onSoundLevel,
  }) async {
    lastOnTranscript = onTranscript;
    lastOnStatus = onStatus;
    lastOnPhaseChanged = onPhaseChanged;
    lastOnSoundLevel = onSoundLevel;
    _listening = true;
    if (startupCompleter != null) {
      await startupCompleter!.future;
      if (!_listening) return null;
    }
    const msg = 'Dinleniyor (yalnızca cihaz içi · buluta ses gitmez)...';
    onPhaseChanged?.call(VoiceInputPhase.listening, msg);
    onStatus(msg);
    return null;
  }

  @override
  Future<void> stopListening() async {
    stopCalls++;
    _listening = false;
  }
}

final class _FakeTelemetry implements DeviceTelemetryPort {
  const _FakeTelemetry(this.snapshot);

  final DeviceTelemetrySnapshot snapshot;

  @override
  Future<DeviceTelemetrySnapshot> readTelemetry() async => snapshot;
}

final class _FakeLlamaRunner implements LlamaNativeRunnerPort {
  String? capturedModelPath;

  @override
  Future<bool> isModelLoaded() async => true;

  @override
  Future<String> runCompletionWithGbnf({
    required String modelPath,
    required String prompt,
    required String gbnfGrammar,
    required int maxTokens,
    required int contextTokens,
    required double temperature,
  }) async {
    capturedModelPath = modelPath;
    return '{"status":"ok"}';
  }

  @override
  Future<void> cancelActiveRun() async {}
}

void main() {
  testWidgets(
    'GuidancePage on-device STT dictates narrative and retrieves verified citations',
    (tester) async {
      final locator = MobileBootstrap.createLocator(
        speechInputOverride: _FakeOnDeviceSpeech(),
        telemetryOverride: const _FakeTelemetry(
          DeviceTelemetrySnapshot(
            totalRamMb: 8192,
            availableRamMb: 3500,
            isMemoryUnderPressure: false,
            isThermallyThrottled: false,
            batteryPercent: 85,
            isLowBattery: false,
            platform: 'android',
          ),
        ),
      );

      await tester.pumpWidget(RisaleNurAiApp(locator: locator));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Sor'));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('guidance_voice_input_button')));
      await tester.pumpAndSettle();

      expect(
        find.text('Sesli aktarım tamamlandı (yalnızca cihaz içi).'),
        findsOneWidget,
      );

      await tester.tap(find.byKey(const Key('guidance_submit_button')));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('companion_bubble_0')), findsOneWidget);
      await tester.tap(find.byKey(const Key('toggle_sources_0')));
      await tester.pumpAndSettle();
      expect(find.text('Anlaşılır Türkçe Açıklama'), findsWidgets);
    },
  );

  testWidgets(
    'PackAndModelManagerPage displays real RAM tier, active pack, and manages installed GGUF model',
    (tester) async {
      final tempDir = Directory.systemTemp.createTempSync('nurai_pack_ui_');
      try {
        final modelsDir = Directory('${tempDir.path}/models')..createSync();
        final fakeGguf = File('${modelsDir.path}/qwen35_2b_q4.gguf')
          ..writeAsBytesSync(List<int>.filled(4096, 7));

        const telemetry = _FakeTelemetry(
          DeviceTelemetrySnapshot(
            totalRamMb: 8192,
            availableRamMb: 4096,
            isMemoryUnderPressure: false,
            isThermallyThrottled: false,
            batteryPercent: 90,
            isLowBattery: false,
            platform: 'ios',
          ),
        );

        final manager = PackAndModelManager(
          endpoints: const AppEndpointsConfig(),
          telemetryPort: telemetry,
          modelsDirectory: modelsDir,
          stagingDirectory: Directory('${tempDir.path}/staging'),
          activeCorpusPath: 'assets/packs/starter_corpus_pack.db',
          activePackSummary: const InstalledPackSummary(
            packId: 'synthetic-tr-test-v1',
            manifestVersion: 1,
            langCode: 'tr',
            embeddingRevisions: {'hashed-trigram-int8-v1'},
            sqlitePath: 'assets/packs/starter_corpus_pack.db',
            fileSizeBytes: 196608,
          ),
        );

        final locator = MobileBootstrap.createLocator(
          telemetryOverride: telemetry,
          packManagerOverride: manager,
        );

        await tester.pumpWidget(RisaleNurAiApp(locator: locator));
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('home_settings_button')));
        await tester.pumpAndSettle();

        final packBtn = find.byKey(const Key('home_pack_manager_button'));
        await tester.scrollUntilVisible(
          packBtn,
          200,
          scrollable: find.byType(Scrollable).last,
        );
        await tester.pumpAndSettle();
        await tester.tap(packBtn);
        await tester.pumpAndSettle();

        expect(find.textContaining('synthetic-tr-test-v1'), findsOneWidget);
        expect(find.textContaining('8.0 GB'), findsOneWidget);
        expect(find.text('qwen35_2b_q4.gguf'), findsOneWidget);

        await tester.tap(find.byKey(const Key('check_pack_update_button')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('pack_manager_status_text')),
          findsOneWidget,
        );

        final deleteBtn = find.byTooltip('Modeli Kaldır');
        await tester.ensureVisible(deleteBtn);
        await tester.pumpAndSettle();
        await tester.tap(deleteBtn);
        await tester.pumpAndSettle();
        expect(fakeGguf.existsSync(), isFalse);

        final modelUpdateBtn = find.byKey(const Key('check_model_update_button'));
        await tester.ensureVisible(modelUpdateBtn);
        await tester.pumpAndSettle();
        await tester.tap(modelUpdateBtn);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('model_manager_status_text')),
          findsOneWidget,
        );
      } finally {
        tempDir.deleteSync(recursive: true);
      }
    },
  );

  testWidgets(
    'SavedPage uploads blind E2EE vault to Worker and restores bookmarks using recovery code',
    (tester) async {
      final storedVaults = <String, Map<String, Object?>>{};
      final mockHttp = MockClient((request) async {
        final segments = request.url.pathSegments;
        final vaultId = segments.last;
        if (request.method == 'PUT') {
          final body = jsonDecode(request.body) as Map<String, Object?>;
          // Verify zero plaintext leakage on wire
          expect(body.containsKey('bookmarks'), isFalse);
          expect(body.containsKey('notes'), isFalse);
          storedVaults[vaultId] = <String, Object?>{
            ...body,
            'revision': 1,
          };
          return http.Response(
            jsonEncode({'saved': true, 'revision': 1}),
            200,
            headers: {'etag': '"v1"'},
          );
        }
        if (request.method == 'GET' && storedVaults.containsKey(vaultId)) {
          return http.Response(jsonEncode(storedVaults[vaultId]), 200);
        }
        return http.Response('not found', 404);
      });

      final locator = MobileBootstrap.createLocator(
        e2eeSyncClientOverride: HttpE2eeSyncClient(
          syncBaseUri: Uri.parse('https://sync.nurai.app'),
          client: mockHttp,
        ),
      );

      // Seed one bookmark into local vault
      final vault = locator<PersonalVaultPort>();
      await vault.saveBookmark(
        UserBookmark(
          bookmarkId: 'BM-RESTORE-1',
          passageId: PassageId('SYN-TR-YEIS-001'),
          editionId: 'ED-SYN-TR-01',
          createdAtUtc: DateTime.utc(2026, 12, 13),
          label: 'Ümit Pasajı',
        ),
      );

      await tester.pumpWidget(RisaleNurAiApp(locator: locator));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Kaydedilenler'));
      await tester.pumpAndSettle();
      expect(find.text('Ümit Pasajı'), findsOneWidget);

      // Create encrypted backup & upload blind blob to mock Worker
      await tester.tap(find.byKey(const Key('saved_e2ee_backup_button')));
      await tester.pumpAndSettle();

      final codeWidget = tester.widget<SelectableText>(
        find.byKey(const Key('e2ee_recovery_code_text')),
      );
      final recoveryCode = codeWidget.data!;
      expect(recoveryCode, startsWith('NURAI-'));
      expect(storedVaults.length, equals(1));
      final uploadedVaultId = storedVaults.keys.first;

      await tester.tap(find.text('Tamam'));
      await tester.pumpAndSettle();

      // Delete local bookmark, then restore from cloud using recovery code + vaultId
      await vault.deleteBookmark('BM-RESTORE-1');
      await tester.tap(find.byTooltip('Yenile'));
      await tester.pumpAndSettle();
      expect(find.text('Ümit Pasajı'), findsNothing);

      await tester.tap(find.byKey(const Key('saved_e2ee_restore_button')));
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const Key('restore_recovery_code_input')),
        recoveryCode,
      );
      await tester.enterText(
        find.byKey(const Key('restore_envelope_input')),
        uploadedVaultId,
      );
      await tester.tap(find.byKey(const Key('restore_confirm_button')));
      await tester.pumpAndSettle();

      expect(find.text('Ümit Pasajı'), findsOneWidget);
    },
  );

  test(
    'AutoSelectingLocalInferenceEngine discovers installed GGUF and openDeviceFiles boots real bundled SQLite pack',
    () async {
      final tempDir = await Directory.systemTemp.createTemp('nurai_boot_');
      try {
        final modelsDir = Directory('${tempDir.path}/models')..createSync();
        final gguf = File('${modelsDir.path}/qwen35_2b_q4.gguf')
          ..writeAsBytesSync(const <int>[1, 2, 3, 4]);

        final fakeLlama = _FakeLlamaRunner();
        final engine = AutoSelectingLocalInferenceEngine(
          modelsDirectory: modelsDir,
          llamaFactory: (_) => fakeLlama,
        );
        final res = await engine.generateConstrainedJson(
          systemInstruction: 'sys',
          promptPayload: 'user',
          jsonGrammarSchema: 'root ::= "{}"',
          maxOutputTokens: 32,
        );
        expect(res.isSuccess, isTrue);
        expect(fakeLlama.capturedModelPath, equals(gguf.path));

        // Boot real bundled SQLite pack via MobileBootstrap.openDeviceFiles
        final starterAsset = File('assets/packs/starter_corpus_pack.db');
        expect(starterAsset.existsSync(), isTrue);

        final locator = await MobileBootstrap.openDeviceFiles(
          corpusSqlitePath: starterAsset.path,
          vaultSqlitePath: '${tempDir.path}/user_vault.db',
          modelsDir: modelsDir,
          audioDriverOverride: SimulatedPlatformAudioDriver(),
        );
        final manager = locator<PackAndModelManager>();
        expect(manager.activePackSummary.packId, equals('synthetic-tr-test-v1'));
        expect(manager.listInstalledModels().length, equals(1));
      } finally {
        await tempDir.delete(recursive: true);
      }
    },
  );

  testWidgets(
    'Voice input stops cleanly via mic button, banner close button, ignores late transcripts, handles mid-startup cancel, and auto-stops on send',
    (tester) async {
      // 1. Active listening: manual stop via mic button + ignore late transcript + close via banner X
      final activeSpeech = _PersistentFakeSpeech();
      final locator = MobileBootstrap.createLocator(
        speechInputOverride: activeSpeech,
        telemetryOverride: const _FakeTelemetry(
          DeviceTelemetrySnapshot(
            totalRamMb: 8192,
            availableRamMb: 3500,
            isMemoryUnderPressure: false,
            isThermallyThrottled: false,
            batteryPercent: 85,
            isLowBattery: false,
            platform: 'ios',
          ),
        ),
      );

      await tester.pumpWidget(RisaleNurAiApp(locator: locator));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Sor'));
      await tester.pumpAndSettle();

      // Start listening -> stop icon + banner + close button visible
      await tester.tap(find.byKey(const Key('guidance_voice_input_button')));
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.stop_circle_rounded), findsOneWidget);
      expect(find.byKey(const Key('guidance_voice_close_button')), findsOneWidget);

      // Stop via mic button -> mic icon restored, banner removed, late transcript ignored
      await tester.tap(find.byKey(const Key('guidance_voice_input_button')));
      await tester.pumpAndSettle();
      expect(activeSpeech.stopCalls, equals(1));
      expect(find.byIcon(Icons.mic_none_rounded), findsOneWidget);
      expect(find.byKey(const Key('guidance_voice_status_text')), findsNothing);

      activeSpeech.lastOnTranscript?.call('gecikmiş metin');
      await tester.pumpAndSettle();
      final inputField = tester.widget<TextField>(
        find.byKey(const Key('guidance_narrative_input')),
      );
      expect(inputField.controller?.text, isEmpty);

      // Start again and stop via banner X button
      await tester.tap(find.byKey(const Key('guidance_voice_input_button')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('guidance_voice_close_button')), findsOneWidget);
      await tester.tap(find.byKey(const Key('guidance_voice_close_button')));
      await tester.pumpAndSettle();
      expect(activeSpeech.stopCalls, equals(2));
      expect(find.byKey(const Key('guidance_voice_status_text')), findsNothing);

      // Start again, dictate text, tap Send -> auto-stops listening & clears banner
      await tester.tap(find.byKey(const Key('guidance_voice_input_button')));
      await tester.pumpAndSettle();
      activeSpeech.lastOnTranscript?.call('tevekkül nedir');
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('guidance_submit_button')));
      await tester.pumpAndSettle();
      expect(activeSpeech.stopCalls, equals(3));
      expect(find.byKey(const Key('guidance_voice_status_text')), findsNothing);
      expect(find.byIcon(Icons.mic_none_rounded), findsOneWidget);

      // 2. Stop mid-startup race: completing startup after cancel never re-opens voice mode
      final startupGate = Completer<void>();
      final racingSpeech = _PersistentFakeSpeech(startupCompleter: startupGate);
      final raceLocator = MobileBootstrap.createLocator(
        speechInputOverride: racingSpeech,
        telemetryOverride: const _FakeTelemetry(
          DeviceTelemetrySnapshot(
            totalRamMb: 8192,
            availableRamMb: 3500,
            isMemoryUnderPressure: false,
            isThermallyThrottled: false,
            batteryPercent: 85,
            isLowBattery: false,
            platform: 'ios',
          ),
        ),
      );

      await tester.pumpWidget(RisaleNurAiApp(locator: raceLocator));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Sor'));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('guidance_voice_input_button')));
      await tester.pump();
      expect(find.byIcon(Icons.stop_circle_rounded), findsOneWidget);

      // User taps Stop while startup is still awaiting
      await tester.tap(find.byKey(const Key('guidance_voice_close_button')));
      await tester.pump();
      expect(racingSpeech.stopCalls, greaterThanOrEqualTo(1));
      expect(find.byIcon(Icons.mic_none_rounded), findsOneWidget);

      // Startup finishes late -> must stay stopped
      startupGate.complete();
      await tester.pumpAndSettle();
      expect(racingSpeech.stopCalls, greaterThanOrEqualTo(2));
      expect(find.byKey(const Key('guidance_voice_status_text')), findsNothing);
      expect(find.byIcon(Icons.mic_none_rounded), findsOneWidget);
    },
  );

  test(
    'SpeechToTextOnDeviceService.normalizeSoundLevel clamps iOS dB, Android RMS, and silence safely',
    () {
      expect(SpeechToTextOnDeviceService.normalizeSoundLevel(double.negativeInfinity), 0.0);
      expect(SpeechToTextOnDeviceService.normalizeSoundLevel(double.nan), 0.0);
      expect(SpeechToTextOnDeviceService.normalizeSoundLevel(-60.0), 0.0);
      expect(SpeechToTextOnDeviceService.normalizeSoundLevel(-27.0), closeTo(0.5, 0.05));
      expect(SpeechToTextOnDeviceService.normalizeSoundLevel(-2.0), 1.0);
      expect(SpeechToTextOnDeviceService.normalizeSoundLevel(5.0), closeTo(0.5, 0.01));
      expect(SpeechToTextOnDeviceService.normalizeSoundLevel(15.0), 1.0);
    },
  );

  testWidgets(
    'Voice UI appends to existing text, distinguishes Cancel vs Done, exits red state on finalResult/error, and stops on keyboard focus or tab switch',
    (tester) async {
      final speech = _PersistentFakeSpeech();
      final locator = MobileBootstrap.createLocator(
        speechInputOverride: speech,
        telemetryOverride: const _FakeTelemetry(
          DeviceTelemetrySnapshot(
            totalRamMb: 8192,
            availableRamMb: 3500,
            isMemoryUnderPressure: false,
            isThermallyThrottled: false,
            batteryPercent: 85,
            isLowBattery: false,
            platform: 'ios',
          ),
        ),
      );

      await tester.pumpWidget(RisaleNurAiApp(locator: locator));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Sor'));
      await tester.pumpAndSettle();

      // 1. Pre-typed text is preserved (appended, never overwritten) & Cancel reverts dictation
      await tester.enterText(
        find.byKey(const Key('guidance_narrative_input')),
        'Sabır hakkında',
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('guidance_voice_input_button')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('guidance_voice_active_panel')), findsOneWidget);
      expect(find.byKey(const Key('guidance_voice_level_bars')), findsOneWidget);

      speech.lastOnSoundLevel?.call(0.75);
      speech.lastOnTranscript?.call('bir soru soracağım');
      await tester.pumpAndSettle();
      var input = tester.widget<TextField>(
        find.byKey(const Key('guidance_narrative_input')),
      );
      expect(input.controller?.text, equals('Sabır hakkında bir soru soracağım'));

      // Cancel (X) stops listening AND reverts session dictation back to base prefix
      await tester.tap(find.byKey(const Key('guidance_voice_close_button')));
      await tester.pumpAndSettle();
      input = tester.widget<TextField>(
        find.byKey(const Key('guidance_narrative_input')),
      );
      expect(input.controller?.text, equals('Sabır hakkında'));
      expect(find.byKey(const Key('guidance_voice_active_panel')), findsNothing);

      // 2. Done ("Bitir") stops listening AND preserves appended dictation
      await tester.tap(find.byKey(const Key('guidance_voice_input_button')));
      await tester.pumpAndSettle();
      speech.lastOnTranscript?.call('detay verir misin');
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('guidance_voice_done_button')));
      await tester.pumpAndSettle();
      input = tester.widget<TextField>(
        find.byKey(const Key('guidance_narrative_input')),
      );
      expect(input.controller?.text, equals('Sabır hakkında detay verir misin'));
      expect(find.byIcon(Icons.mic_none_rounded), findsOneWidget);

      // 3. Typed completion phase immediately exits red recording UI even before native isListening clears
      await tester.tap(find.byKey(const Key('guidance_voice_input_button')));
      await tester.pumpAndSettle();
      speech.lastOnPhaseChanged?.call(
        VoiceInputPhase.completed,
        'Sesli aktarım tamamlandı (yalnızca cihaz içi).',
      );
      await tester.pump();
      expect(find.byKey(const Key('guidance_voice_active_panel')), findsNothing);
      expect(find.byIcon(Icons.mic_none_rounded), findsOneWidget);
      expect(
        find.text('Sesli aktarım tamamlandı (yalnızca cihaz içi).'),
        findsOneWidget,
      );

      // Auto-dismisses completion banner after 2.8s
      await tester.pump(const Duration(seconds: 3));
      expect(find.byKey(const Key('guidance_voice_status_text')), findsNothing);

      // 4. Typed error phase immediately exits red recording UI and shows full unwrapped error message
      await tester.tap(find.byKey(const Key('guidance_voice_input_button')));
      await tester.pumpAndSettle();
      const longErr =
          'Cihaz içi çevrimdışı Türkçe ses paketi bulunamadı; gizlilik gereği buluta ses gönderilmedi.';
      speech.lastOnPhaseChanged?.call(VoiceInputPhase.error, longErr);
      await tester.pump();
      expect(find.byKey(const Key('guidance_voice_active_panel')), findsNothing);
      expect(find.byIcon(Icons.mic_none_rounded), findsOneWidget);
      expect(find.text(longErr), findsOneWidget);

      // Dismiss error bar
      await tester.tap(find.byKey(const Key('guidance_voice_close_button')));
      await tester.pumpAndSettle();
      expect(find.text(longErr), findsNothing);

      // 5. Focusing TextField while listening stops voice gracefully while keeping text
      await tester.tap(find.byKey(const Key('guidance_voice_input_button')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('guidance_voice_active_panel')), findsOneWidget);
      await tester.tap(find.byKey(const Key('guidance_narrative_input')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('guidance_voice_active_panel')), findsNothing);
      expect(find.byIcon(Icons.mic_none_rounded), findsOneWidget);

      // 6. Switching away from Sor tab in IndexedStack stops active voice listening cleanly
      await tester.tap(find.byKey(const Key('guidance_voice_input_button')));
      await tester.pumpAndSettle();
      final stopsBeforeSwitch = speech.stopCalls;
      await tester.tap(find.text('Kitaplar'));
      await tester.pumpAndSettle();
      expect(speech.stopCalls, greaterThan(stopsBeforeSwitch));
      await tester.tap(find.text('Sor'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('guidance_voice_active_panel')), findsNothing);
      expect(find.byIcon(Icons.mic_none_rounded), findsOneWidget);
    },
  );

  test(
    'PackAndModelManager treats HTTP 404 as up-to-date only when full corpus pack is embedded',
    () async {
      final api404 = ManifestApiClient(
        manifestBaseUri: Uri.parse('https://example.com'),
        updateGuard: ManifestUpdateGuard(
          signatureVerifier: Ed25519SignatureVerifier(),
        ),
        client: MockClient((_) async => http.Response('not found', 404)),
      );
      final endpoints = AppEndpointsConfig(
        manifestBaseUri: Uri.parse('https://example.com'),
        cdnBaseUri: Uri.parse('https://cdn.example.com'),
        embeddedManifestPublicKeyPem: 'DUMMY-PEM',
      );
      final downloader = ChunkedPackDownloader(
        httpClient: const _NoopRangeClient(),
        atomicSwapper: const _NoopAtomicSwapper(),
      );

      final fullManager = PackAndModelManager(
        endpoints: endpoints,
        telemetryPort: const _FakeTelemetry(
          DeviceTelemetrySnapshot(
            totalRamMb: 6144,
            availableRamMb: 2048,
            isMemoryUnderPressure: false,
            isThermallyThrottled: false,
            batteryPercent: 80,
            isLowBattery: false,
            platform: 'android',
          ),
        ),
        modelsDirectory: Directory.systemTemp,
        stagingDirectory: Directory.systemTemp,
        activeCorpusPath: 'embedded',
        activePackSummary: const InstalledPackSummary(
          packId: 'dev-tr-ar-en-neural-v3',
          manifestVersion: 3,
          langCode: 'tr',
          embeddingRevisions: {'multilingual-e5-small-int8-256'},
          sqlitePath: 'embedded',
          fileSizeBytes: 174 * 1024 * 1024,
        ),
        manifestApiClient: api404,
        packDownloader: downloader,
      );

      final fullRes = await fullManager.checkAndDownloadCorpusUpdate();
      expect(fullRes.isSuccess, isTrue);
      expect(
        (fullRes as Success<String, DomainFailure>).value,
        contains('gömülüdür'),
      );

      final starterManager = PackAndModelManager(
        endpoints: endpoints,
        telemetryPort: fullManager.telemetryPort,
        modelsDirectory: Directory.systemTemp,
        stagingDirectory: Directory.systemTemp,
        activeCorpusPath: 'starter',
        activePackSummary: const InstalledPackSummary(
          packId: 'starter-v1',
          manifestVersion: 1,
          langCode: 'tr',
          embeddingRevisions: {},
          sqlitePath: 'starter',
          fileSizeBytes: 256 * 1024,
        ),
        manifestApiClient: api404,
        packDownloader: downloader,
      );

      final starterRes = await starterManager.checkAndDownloadCorpusUpdate();
      expect(starterRes.isSuccess, isFalse);
    },
  );
}

final class _NoopRangeClient implements RangeHttpClientPort {
  const _NoopRangeClient();

  @override
  Future<RangeDownloadResponse> fetchChunk({
    required Uri url,
    required int startByte,
    String? ifMatchEtag,
  }) async {
    throw UnimplementedError('Unexpected download call in 404 test');
  }
}

final class _NoopAtomicSwapper implements AtomicPackSwapPort {
  const _NoopAtomicSwapper();

  @override
  Future<Result<void, DomainFailure>> validateAndPromoteStagedPack({
    required String stagedSqlitePath,
    required Sha256Hex expectedSha256,
  }) async {
    return const Success<void, DomainFailure>(null);
  }
}
