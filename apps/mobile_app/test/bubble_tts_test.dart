import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:audio_data/audio_data.dart';
import 'package:audio_domain/audio_domain.dart';
import 'package:core_domain/core_domain.dart';
import 'package:corpus_data/corpus_data.dart';
import 'package:corpus_domain/corpus_domain.dart';
import 'package:feature_guidance/feature_guidance.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:nurai_mobile/bootstrap.dart';
import 'package:nurai_mobile/features/guidance/guidance_page.dart';
import 'package:nurai_mobile/services/ai_provider_config.dart';
import 'package:nurai_mobile/services/app_endpoints_config.dart';
import 'package:nurai_mobile/services/bubble_tts_service.dart';
import 'package:nurai_mobile/theme/app_theme.dart';
import 'package:nurai_mobile/theme/responsive_layout.dart';
import 'package:vault_data/vault_data.dart';
import 'package:vault_domain/vault_domain.dart';

final class _FakeKulliyatAudioPort implements AudioPlaybackPort {
  final StreamController<AudioPlaybackState> _controller =
      StreamController<AudioPlaybackState>.broadcast();
  AudioPlaybackState _state = const AudioPlaybackState();
  int pauseCalls = 0;

  @override
  AudioPlaybackState get currentState => _state;

  @override
  Stream<AudioPlaybackState> get stateStream => _controller.stream;

  void setPlaying(bool playing) {
    _state = _state.copyWith(isPlaying: playing);
    _controller.add(_state);
  }

  @override
  Future<Result<void, DomainFailure>> pause() async {
    pauseCalls++;
    setPlaying(false);
    return const Success<void, DomainFailure>(null);
  }

  @override
  Future<Result<void, DomainFailure>> playFromPassage(PassageId passageId) async =>
      const Success<void, DomainFailure>(null);

  @override
  Future<Result<void, DomainFailure>> rewind15Seconds() async =>
      const Success<void, DomainFailure>(null);

  @override
  Future<Result<void, DomainFailure>> seekToPositionMs(int positionMs) async =>
      const Success<void, DomainFailure>(null);

  @override
  Future<Result<void, DomainFailure>> setPlaybackSpeed(double speed) async =>
      const Success<void, DomainFailure>(null);

  @override
  Future<Result<void, DomainFailure>> setSleepTimer(
    SleepTimerOption option,
  ) async =>
      const Success<void, DomainFailure>(null);

  @override
  Future<Result<void, DomainFailure>> stop() async {
    setPlaying(false);
    return const Success<void, DomainFailure>(null);
  }

  @override
  Future<Result<void, DomainFailure>> togglePlayPause() async {
    setPlaying(!_state.isPlaying);
    return const Success<void, DomainFailure>(null);
  }

  Future<void> dispose() => _controller.close();
}

final class _DirectLoopbackHttpOverrides extends HttpOverrides {}

final class _FakeSynthesizer implements BubbleTtsSynthesizerPort {
  _FakeSynthesizer(this.handler);

  final Future<BubbleTtsSynthesisOutcome> Function(String rawText) handler;
  final List<String> seenTexts = <String>[];

  @override
  Future<BubbleTtsSynthesisOutcome> synthesize({required String rawText}) {
    seenTexts.add(rawText);
    return handler(rawText);
  }
}

void main() {
  group('BubbleTtsTextNormalizer', () {
    test('strips citation tags/markdown, applies Ottoman aliases, keeps paragraph pause', () {
      const input =
          "## **Kardeşim** [TR-SOZ-001-P001], ye's içinde kalma!\n\n"
          '- *Şuâlar*, *Lâhika* ve **İhlâs** risaleleri kâinat hakîkatini anlatır [SYN-01].\n\n';
      final normalized = BubbleTtsTextNormalizer.prepareForSpeech(input);
      expect(normalized, isNot(contains('TR-SOZ-001-P001')));
      expect(normalized, isNot(contains('SYN-01')));
      expect(normalized, isNot(contains('**')));
      expect(normalized, isNot(contains('##')));
      expect(normalized, contains('yeis'));
      expect(normalized, contains('Şualar'));
      expect(normalized, contains('Lahika'));
      expect(normalized, contains('İhlas'));
      expect(normalized, contains('kainat'));
      expect(normalized, contains('hakikatini'));
      expect(normalized, contains('<short pause>'));
      expect(normalized.endsWith('<short pause>'), isFalse);
    });

    test('wraps PCM16 bytes in a valid 44-byte RIFF/WAVE header', () {
      final pcm = Uint8List.fromList(List<int>.filled(480, 0));
      final wav = BubbleTtsTextNormalizer.wrapPcm16AsWav(pcm, sampleRate: 24000);
      expect(wav.length, 44 + pcm.length);
      expect(BubbleTtsTextNormalizer.isRiffWav(wav), isTrue);
      final bd = ByteData.sublistView(wav);
      expect(bd.getUint32(4, Endian.little), 36 + pcm.length);
      expect(bd.getUint32(24, Endian.little), 24000);
      expect(bd.getUint16(22, Endian.little), 1);
      expect(bd.getUint16(34, Endian.little), 16);
      expect(bd.getUint32(40, Endian.little), pcm.length);
    });
  });

  group('BubbleTtsAudioCache', () {
    test('stores, hits offline, touches LRU, and evicts oldest files above maxBytes', () async {
      final tmp = await Directory.systemTemp.createTemp('nurai_tts_cache_test_');
      addTearDown(() => tmp.delete(recursive: true));

      final cache = BubbleTtsAudioCache(directory: tmp, maxBytes: 12);
      final f1 = await cache.store('k1', Uint8List.fromList(<int>[1, 2, 3, 4, 5]), extension: 'mp3');
      await Future<void>.delayed(const Duration(milliseconds: 20));
      final f2 = await cache.store('k2', Uint8List.fromList(<int>[6, 7, 8, 9, 10]), extension: 'mp3');
      expect(await cache.lookup('k1'), isNotNull);
      await Future<void>.delayed(const Duration(milliseconds: 20));

      // Storing 5 more bytes (total 15 > 12) should evict the least-recently-used file (k2).
      await cache.store('k3', Uint8List.fromList(<int>[11, 12, 13, 14, 15]), extension: 'mp3');
      expect(f1.existsSync(), isTrue);
      expect(f2.existsSync(), isFalse);
      expect(await cache.lookup('k3'), isNotNull);
    });
  });

  group('GeminiBubbleTtsSynthesizer', () {
    test('cache hit skips HTTP entirely for offline playback', () async {
      final tmp = await Directory.systemTemp.createTemp('nurai_tts_synth_hit_');
      addTearDown(() => tmp.delete(recursive: true));

      final cache = BubbleTtsAudioCache(directory: tmp);
      final norm = BubbleTtsTextNormalizer.prepareForSpeech('Merhaba kardeşim.');
      final key = cache.computeCacheKey(
        voiceName: GeminiBubbleTtsSynthesizer.defaultVoiceName,
        model: GeminiBubbleTtsSynthesizer.defaultModel,
        normalizedText: norm,
      );
      await cache.store(key, Uint8List.fromList(<int>[1, 2, 3, 4]), extension: 'mp3');

      var httpCalls = 0;
      final synth = GeminiBubbleTtsSynthesizer(
        cache: cache,
        endpoints: const AppEndpointsConfig(),
        providerController: AiProviderController(),
        client: MockClient((_) async {
          httpCalls++;
          throw const SocketException('offline');
        }),
      );

      final res = await synth.synthesize(rawText: 'Merhaba kardeşim.');
      expect(res, isA<BubbleTtsSynthesisSuccess>());
      expect((res as BubbleTtsSynthesisSuccess).fromCache, isTrue);
      expect(httpCalls, 0);
    });

    test('streams via /v1/tts/stream loopback with Accept-Ranges: none, supports iOS multi-probe, and tees to 50MB disk cache', () async {
      final tmp = await Directory.systemTemp.createTemp('nurai_tts_stream_');
      addTearDown(() => tmp.delete(recursive: true));

      final seenRequests = <http.Request>[];
      final expectedBytes = Uint8List.fromList(<int>[0x49, 0x44, 0x33, 0x03, 0xAA, 0xBB, 0xCC]);
      final synth = GeminiBubbleTtsSynthesizer(
        cache: BubbleTtsAudioCache(directory: tmp),
        endpoints: AppEndpointsConfig(
          cloudProxyBaseUri: Uri.parse('https://proxy.example.com'),
          cloudProxyAppToken: 'app-tok-123',
        ),
        providerController: AiProviderController(),
        client: MockClient.streaming((req, _) async {
          seenRequests.add(req as http.Request);
          return http.StreamedResponse(
            Stream<List<int>>.fromIterable(<List<int>>[
              expectedBytes.sublist(0, 4),
              expectedBytes.sublist(4),
            ]),
            200,
            headers: const <String, String>{
              'content-type': 'audio/mpeg',
              'x-nurai-tts-cache': 'miss',
            },
          );
        }),
      );

      final res = await synth.synthesize(rawText: "Ye's içinde kalma kardeşim.");
      expect(res, isA<BubbleTtsSynthesisStream>());
      final streamOutcome = res as BubbleTtsSynthesisStream;
      addTearDown(streamOutcome.cancelUpstream);

      expect(seenRequests.length, 1);
      expect(seenRequests.first.url.toString(), 'https://proxy.example.com/v1/tts/stream');
      expect(seenRequests.first.headers['x-nurai-app-token'], 'app-tok-123');
      expect(seenRequests.first.headers['x-nurai-device-id'], isNotEmpty);
      final body = jsonDecode(seenRequests.first.body) as Map<String, Object?>;
      expect(body['text'], 'yeis içinde kalma kardeşim.');
      expect(streamOutcome.streamUri.host, '127.0.0.1');
      expect(streamOutcome.streamUri.path.endsWith('.mp3'), isTrue);

      // Verify loopback HTTP headers (Accept-Ranges: none, audio/mpeg) and multi-probe replay.
      // Bypass flutter_test's TestWidgetsFlutterBinding HttpOverrides (which returns 400 for HttpClient).
      await HttpOverrides.runWithHttpOverrides(() async {
        final probeClient = HttpClient();
        try {
          final r1 = await (await probeClient.getUrl(streamOutcome.streamUri)).close();
          expect(r1.statusCode, 200);
          expect(r1.headers.contentType?.mimeType, 'audio/mpeg');
          expect(r1.headers.value('accept-ranges'), 'none');
          final probe1Bytes = await r1.expand((b) => b).toList();
          expect(probe1Bytes, expectedBytes);

          // Unknown path on localhost must return 404 (token path isolation).
          final r404 = await (await probeClient.getUrl(
            streamOutcome.streamUri.replace(path: '/tts/wrong.mp3'),
          )).close();
          expect(r404.statusCode, 404);
          await r404.drain<void>();

          // Second probe connection (as iOS AVPlayer does) replays from byte 0 without a 2nd upstream call.
          final r2 = await (await probeClient.getUrl(streamOutcome.streamUri)).close();
          expect(r2.statusCode, 200);
          final probe2Bytes = await r2.expand((b) => b).toList();
          expect(probe2Bytes, expectedBytes);
          expect(seenRequests.length, 1);
        } finally {
          probeClient.close(force: true);
        }
      }, _DirectLoopbackHttpOverrides());

      // Tee-to-cache completes and subsequent call hits disk cache offline (0 HTTP).
      final cachedFile = await streamOutcome.cacheCompleted;
      expect(cachedFile, isNotNull);
      expect(cachedFile!.path.endsWith('.mp3'), isTrue);
      expect(await cachedFile.readAsBytes(), expectedBytes);
      await streamOutcome.closeAfterPlayback();

      final replay = await synth.synthesize(rawText: "Ye's içinde kalma kardeşim.");
      expect(replay, isA<BubbleTtsSynthesisSuccess>());
      expect((replay as BubbleTtsSynthesisSuccess).fromCache, isTrue);
      expect(seenRequests.length, 1);
    });

    test('server RAM cache hit returns BubbleTtsSynthesisSuccess directly and 404 falls back to unary /v1/tts', () async {
      final tmp = await Directory.systemTemp.createTemp('nurai_tts_fallback_');
      addTearDown(() => tmp.delete(recursive: true));

      final paths = <String>[];
      var mode = 'ram_hit';
      final synth = GeminiBubbleTtsSynthesizer(
        cache: BubbleTtsAudioCache(directory: tmp),
        endpoints: AppEndpointsConfig(
          cloudProxyBaseUri: Uri.parse('https://proxy.example.com'),
          cloudProxyAppToken: 'app-tok-123',
        ),
        providerController: AiProviderController(),
        client: MockClient((req) async {
          paths.add(req.url.path);
          if (mode == 'ram_hit') {
            return http.Response.bytes(
              Uint8List.fromList(<int>[0x49, 0x44, 0x33, 0x03]),
              200,
              headers: const <String, String>{
                'content-type': 'audio/mpeg',
                'x-nurai-tts-cache': 'hit',
              },
            );
          }
          if (req.url.path == '/v1/tts/stream') {
            return http.Response('{"error":"not_found"}', 404);
          }
          return http.Response.bytes(
            Uint8List.fromList(<int>[0x49, 0x44, 0x33, 0x04]),
            200,
            headers: const <String, String>{'content-type': 'audio/mpeg'},
          );
        }),
      );

      final hitRes = await synth.synthesize(rawText: 'Popüler cevap metni.');
      expect(hitRes, isA<BubbleTtsSynthesisSuccess>());
      expect(paths, <String>['/v1/tts/stream']);

      mode = 'legacy_404';
      paths.clear();
      final fallbackRes = await synth.synthesize(rawText: 'Eski sunucu metni.');
      expect(fallbackRes, isA<BubbleTtsSynthesisSuccess>());
      expect(paths, <String>['/v1/tts/stream', '/v1/tts']);
    });

    test('uses BYOK Gemini v1beta directly with #06 voice/style and wraps PCM16 to WAV', () async {
      final tmp = await Directory.systemTemp.createTemp('nurai_tts_byok_');
      addTearDown(() => tmp.delete(recursive: true));

      http.Request? captured;
      final pcmBytes = Uint8List.fromList(List<int>.filled(240, 1));
      final synth = GeminiBubbleTtsSynthesizer(
        cache: BubbleTtsAudioCache(directory: tmp),
        endpoints: AppEndpointsConfig(
          cloudProxyBaseUri: Uri.parse('https://proxy.example.com'),
        ),
        providerController: AiProviderController(
          initial: const AiProviderSettings(
            mode: AiProviderMode.byokApiKey,
            byokVendor: ByokVendor.gemini,
            byokApiKey: 'AIza-user-key',
          ),
        ),
        client: MockClient((req) async {
          captured = req;
          return http.Response(
            jsonEncode(<String, Object?>{
              'candidates': <Map<String, Object?>>[
                <String, Object?>{
                  'content': <String, Object?>{
                    'parts': <Map<String, Object?>>[
                      <String, Object?>{
                        'inlineData': <String, Object?>{
                          'mimeType': 'audio/L16;rate=24000',
                          'data': base64Encode(pcmBytes),
                        },
                      },
                    ],
                  },
                },
              ],
            }),
            200,
            headers: const <String, String>{'content-type': 'application/json'},
          );
        }),
      );

      final res = await synth.synthesize(rawText: 'Huzurla dinle.');
      expect(res, isA<BubbleTtsSynthesisSuccess>());
      final ok = res as BubbleTtsSynthesisSuccess;
      expect(ok.file.path.endsWith('.wav'), isTrue);
      final saved = await ok.file.readAsBytes();
      expect(BubbleTtsTextNormalizer.isRiffWav(saved), isTrue);
      expect(saved.length, 44 + pcmBytes.length);

      expect(
        captured?.url.toString(),
        'https://generativelanguage.googleapis.com/v1beta/models/gemini-3.8-flash-tts:generateContent',
      );
      expect(captured?.headers['x-goog-api-key'], 'AIza-user-key');
      final body = jsonDecode(captured!.body) as Map<String, Object?>;
      final part = ((body['contents'] as List).first as Map)['parts'][0] as Map;
      expect((part['speechMetadata'] as Map)['style'], GeminiBubbleTtsSynthesizer.defaultStyle);
      final voiceName = ((((body['generationConfig'] as Map)['speechConfig'] as Map)['voiceConfig']
          as Map)['prebuiltVoiceConfig'] as Map)['voiceName'];
      expect(voiceName, 'tr-tr-storyteller-1');
    });

    test('returns clear Turkish errors for HTTP 429 and SocketException without robotic fallback', () async {
      final tmp = await Directory.systemTemp.createTemp('nurai_tts_err_');
      addTearDown(() => tmp.delete(recursive: true));

      var throwOffline = false;
      final synth = GeminiBubbleTtsSynthesizer(
        cache: BubbleTtsAudioCache(directory: tmp),
        endpoints: AppEndpointsConfig(
          cloudProxyBaseUri: Uri.parse('https://proxy.example.com'),
        ),
        providerController: AiProviderController(),
        client: MockClient((_) async {
          if (throwOffline) throw const SocketException('no network');
          return http.Response.bytes(
            utf8.encode(
              jsonEncode(<String, String>{
                'message': 'Günlük ücretsiz seslendirme kotası doldu.',
              }),
            ),
            429,
            headers: const <String, String>{
              'content-type': 'application/json; charset=utf-8',
            },
          );
        }),
      );

      final quotaRes = await synth.synthesize(rawText: 'Deneme 1');
      expect(quotaRes, isA<BubbleTtsSynthesisFailure>());
      expect((quotaRes as BubbleTtsSynthesisFailure).suggestSettings, isTrue);
      expect(quotaRes.message, contains('kotası doldu'));

      throwOffline = true;
      final offlineRes = await synth.synthesize(rawText: 'Deneme 2');
      expect(offlineRes, isA<BubbleTtsSynthesisFailure>());
      expect((offlineRes as BubbleTtsSynthesisFailure).message, contains('internet'));
    });
  });

  group('BubbleTtsController', () {
    test('toggles play/pause/resume/stop, cycles speed, handles mutual exclusion and stale requests', () async {
      final tmp = await Directory.systemTemp.createTemp('nurai_tts_ctrl_');
      addTearDown(() => tmp.delete(recursive: true));
      final fakeAudioFile = File('${tmp.path}/sample.mp3')..writeAsBytesSync(<int>[1, 2, 3]);

      final kulliyat = _FakeKulliyatAudioPort();
      kulliyat.setPlaying(true);
      final engine = SimulatedBubbleTtsEngine();
      Completer<BubbleTtsSynthesisOutcome>? pendingFirst;
      final synth = _FakeSynthesizer((text) {
        if (text == 'first') {
          pendingFirst = Completer<BubbleTtsSynthesisOutcome>();
          return pendingFirst!.future;
        }
        return Future<BubbleTtsSynthesisOutcome>.value(
          BubbleTtsSynthesisSuccess(file: fakeAudioFile, fromCache: true),
        );
      });

      final controller = BubbleTtsController(
        synthesizer: synth,
        engine: engine,
        kulliyatAudioPort: kulliyat,
      );
      addTearDown(() async {
        controller.dispose();
        await kulliyat.dispose();
      });

      // Start first (slow), cancel by starting second; stale completion must not hijack playback.
      final firstFuture = controller.toggleBubble(bubbleId: 'b1', rawText: 'first');
      await Future<void>.delayed(Duration.zero);
      expect(kulliyat.pauseCalls, greaterThanOrEqualTo(1));
      await controller.toggleBubble(bubbleId: 'b2', rawText: 'second');
      pendingFirst!.complete(
        BubbleTtsSynthesisSuccess(file: fakeAudioFile, fromCache: false),
      );
      await firstFuture;

      expect(controller.value.activeBubbleId, 'b2');
      expect(controller.value.phase, BubbleTtsPhase.playing);

      // Speed cycling: 1.0 -> 1.25 -> 0.85 -> 1.0
      await controller.cycleSpeed();
      expect(controller.value.speed, 1.25);
      await controller.cycleSpeed();
      expect(controller.value.speed, 0.85);
      await controller.cycleSpeed();
      expect(controller.value.speed, 1.0);

      // Külliyat starting playback auto-pauses bubble TTS.
      kulliyat.setPlaying(true);
      await Future<void>.delayed(Duration.zero);
      expect(controller.value.phase, BubbleTtsPhase.paused);

      // Resume & complete resets cleanly.
      await controller.toggleBubble(bubbleId: 'b2', rawText: 'second');
      expect(controller.value.phase, BubbleTtsPhase.playing);
      engine.simulateComplete();
      await Future<void>.delayed(Duration.zero);
      expect(controller.value.phase, BubbleTtsPhase.idle);
      expect(controller.value.activeBubbleId, isNull);
    });

    test('early stop cancels live upstream stream immediately and skips caching partial bytes', () async {
      final tmp = await Directory.systemTemp.createTemp('nurai_tts_cancel_');
      addTearDown(() => tmp.delete(recursive: true));
      final cache = BubbleTtsAudioCache(directory: tmp);
      final upstreamController = StreamController<List<int>>();
      var upstreamCancelled = false;

      final bridge = await LocalTtsLoopbackStream.start(
        upstream: upstreamController.stream,
        onCompleteBytes: (bytes) => cache.store('partial_key', bytes, extension: 'mp3'),
        onCancelUpstream: () async {
          upstreamCancelled = true;
          if (!upstreamController.isClosed) {
            await upstreamController.close();
          }
        },
      );
      upstreamController.add(<int>[0x49, 0x44, 0x33, 0x01]);

      final engine = SimulatedBubbleTtsEngine();
      final controller = BubbleTtsController(
        synthesizer: _FakeSynthesizer(
          (_) async => BubbleTtsSynthesisStream(
            streamUri: bridge.streamUri,
            cancelUpstream: bridge.cancel,
            closeAfterPlayback: bridge.closeServerAfterPlayback,
            cacheCompleted: bridge.cacheCompleted,
          ),
        ),
        engine: engine,
      );
      addTearDown(controller.dispose);

      await controller.toggleBubble(bubbleId: 'live_b1', rawText: 'Canlı metin');
      expect(controller.value.phase, BubbleTtsPhase.playing);
      expect(controller.value.isStreamingLive, isTrue);
      expect(engine.lastLoadedUri, bridge.streamUri);

      // Pause must NOT abort upstream (allows background cache completion).
      await controller.pause();
      expect(upstreamCancelled, isFalse);

      // Stop MUST immediately abort upstream and skip writing partial cache file.
      await controller.stop();
      expect(upstreamCancelled, isTrue);
      expect(await bridge.cacheCompleted, isNull);
      expect(await cache.lookup('partial_key'), isNull);
      expect(controller.value.phase, BubbleTtsPhase.idle);
    });
  });

  testWidgets('GuidancePage bubble Dinle button opens inline player, excludes citations, and shows error notice', (tester) async {
    final tmp = Directory.systemTemp.createTempSync('nurai_tts_widget_');
    addTearDown(() {
      if (tmp.existsSync()) tmp.deleteSync(recursive: true);
    });
    final fakeAudioFile = File('${tmp.path}/bubble.mp3')..writeAsBytesSync(<int>[1, 2, 3, 4]);

    final vault = SqlitePersonalVaultRepository.inMemory();
    addTearDown(vault.close);
    final corpus = SyntheticCorpusRepository();
    final works = ((await corpus.listWorks(langCode: 'tr'))
            as Success<List<WorkSummary>, DomainFailure>)
        .value;
    final passage = ((await corpus.listPassagesForWork(works.first.workId))
            as Success<List<Passage>, DomainFailure>)
        .value
        .first;

    final now = DateTime.now().toUtc();
    await vault.upsertChatSession(
      sessionId: 'sess-tts',
      title: 'TTS test sohbeti',
      createdAtUtc: now,
      updatedAtUtc: now,
    );
    await vault.saveChatTurn(
      StoredChatTurn(
        turnId: 'sess-tts-0',
        sessionId: 'sess-tts',
        turnIndex: 0,
        questionText: 'Sıkıntıda ne yapmalıyım?',
        replyText: 'Kardeşim, sabır ve tevekkül kalbe derin bir huzur verir.',
        answerKind: 'verified_bridge',
        citedPassageIds: <PassageId>[passage.id],
        anchorThemeCodes: const <String>['sabr'],
        anchorUserText: 'Sıkıntıda ne yapmalıyım?',
        shownPassageIds: <PassageId>[passage.id],
        shownCardIds: const <String>[],
        continuationPivotPassageId: passage.id,
        createdAtUtc: now,
      ),
    );

    var failNext = false;
    final synth = _FakeSynthesizer((_) async {
      if (failNext) {
        return const BubbleTtsSynthesisFailure(
          message: 'Günlük ücretsiz seslendirme kotası doldu.',
          suggestSettings: true,
        );
      }
      return BubbleTtsSynthesisSuccess(file: fakeAudioFile, fromCache: true);
    });
    final ttsController = BubbleTtsController(
      synthesizer: synth,
      engine: SimulatedBubbleTtsEngine(),
    );
    addTearDown(ttsController.dispose);

    final locator = MobileBootstrap.createLocator(
      corpusReadOverride: corpus,
      hybridSearchOverride: corpus,
      situationGraphOverride: corpus,
      lexiconOverride: corpus,
      alignmentOverride: corpus,
      personalVaultOverride: vault,
      chatHistoryOverride: vault,
      audioDriverOverride: SimulatedPlatformAudioDriver(),
      bubbleTtsControllerOverride: ttsController,
    );
    final bloc = locator<GuidanceBloc>();
    addTearDown(bloc.close);

    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    var openedSettings = false;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppThemeBuilder.build(const ReadingSettings()),
        home: KeyboardDismissScope(
          child: Scaffold(
            body: SafeArea(
              child: BlocProvider<GuidanceBloc>.value(
                value: bloc,
                child: GuidancePage(
                  onOpenReader: ({
                    required String workId,
                    PassageId? initialPassageId,
                    String? langCode,
                  }) {},
                  chatHistoryPort: locator<ChatHistoryPort>(),
                  corpusReadPort: locator<CorpusReadPort>(),
                  bubbleTtsController: ttsController,
                  onOpenSettings: () => openedSettings = true,
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Load the saved chat session.
    final recentTile = find.text('TTS test sohbeti');
    await tester.ensureVisible(recentTile);
    await tester.pumpAndSettle();
    await tester.tap(recentTile);
    await tester.pumpAndSettle();

    // Dinle button appears and opens compact inline player strip.
    expect(find.byKey(const Key('bubble_tts_button_0')), findsOneWidget);
    expect(find.byKey(const Key('bubble_tts_player_bar_0')), findsNothing);

    await tester.tap(find.byKey(const Key('bubble_tts_button_0')));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('bubble_tts_player_bar_0')), findsOneWidget);
    expect(synth.seenTexts.length, 1);
    expect(
      synth.seenTexts.first,
      'Kardeşim, sabır ve tevekkül kalbe derin bir huzur verir.',
    );
    expect(synth.seenTexts.first, isNot(contains(passage.originalText)));

    // Speed cycles 1.0x -> 1.25x -> 0.85x.
    expect(find.text('1.0x'), findsOneWidget);
    await tester.tap(find.byKey(const Key('bubble_tts_speed_0')));
    await tester.pump();
    expect(find.text('1.25x'), findsOneWidget);
    await tester.tap(find.byKey(const Key('bubble_tts_speed_0')));
    await tester.pump();
    expect(find.text('0.85x'), findsOneWidget);

    // Stop closes inline player bar.
    await tester.tap(find.byKey(const Key('bubble_tts_stop_0')));
    await tester.pump();
    expect(find.byKey(const Key('bubble_tts_player_bar_0')), findsNothing);

    // Live streaming state renders 'Canlı' indicator without overflow on 360dp.
    final activeText = 'Kardeşim, sabır ve tevekkül kalbe derin bir huzur verir.';
    final expectedBubbleId = 'sess-tts_turn_0_${activeText.hashCode}';
    ttsController.value = BubbleTtsPlaybackState(
      phase: BubbleTtsPhase.playing,
      activeBubbleId: expectedBubbleId,
      position: const Duration(seconds: 7),
      duration: Duration.zero,
      speed: 1.0,
      isStreamingLive: true,
    );
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.byKey(const Key('bubble_tts_live_bar_0')), findsOneWidget);
    expect(find.text('0:07 · Canlı'), findsOneWidget);
    await tester.tap(find.byKey(const Key('bubble_tts_stop_0')));
    await tester.pump();
    expect(find.byKey(const Key('bubble_tts_player_bar_0')), findsNothing);

    // Failure renders polite inline notice with Settings shortcut.
    failNext = true;
    await tester.tap(find.byKey(const Key('bubble_tts_button_0')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('bubble_tts_error_0')), findsOneWidget);
    await tester.tap(find.text('Ayarlar'));
    await tester.pump();
    expect(openedSettings, isTrue);
    expect(find.byKey(const Key('bubble_tts_error_0')), findsNothing);
  });
}
