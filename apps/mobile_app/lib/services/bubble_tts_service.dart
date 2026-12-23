import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:audio_domain/audio_domain.dart';
import 'package:corpus_domain/corpus_domain.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:just_audio/just_audio.dart';

import 'ai_provider_config.dart';
import 'app_endpoints_config.dart';

/// Text normalizer and pure-Dart WAV helper for Gemini TTS synthesis.
/// Always operates on a temporary synthesis copy — never mutates rendered UI text.
final class BubbleTtsTextNormalizer {
  const BubbleTtsTextNormalizer._();

  static const int maxSpeechChars = 2000;

  static final RegExp _citationIdTagRegex =
      RegExp(r'[ \t]*\[(?:TR|AR|EN|SYN)-[A-Z0-9-]+\]');
  static final RegExp _headingRegex =
      RegExp(r'^[ \t]*#{1,6}[ \t]+', multiLine: true);
  static final RegExp _listBulletRegex =
      RegExp(r'^[ \t]*[-*•][ \t]+', multiLine: true);
  static final RegExp _boldStarRegex = RegExp(r'\*\*([^*]+)\*\*');
  static final RegExp _boldUnderRegex = RegExp(r'__([^_]+)__');
  static final RegExp _italicStarRegex = RegExp(r'\*([^*]+)\*');
  static final RegExp _inlineCodeRegex = RegExp(r'`([^`]+)`');
  static final RegExp _paragraphBreakRegex = RegExp(r'\n\s*\n+');
  static final RegExp _singleNewlineRegex = RegExp(r'\n+');
  static final RegExp _multiSpaceRegex = RegExp(r'[ \t]{2,}');
  static final RegExp _dupPauseRegex =
      RegExp(r'(?:\s*<short pause>\s*)+');
  static final RegExp _sampleRateRegex =
      RegExp(r'rate=(\d+)', caseSensitive: false);

  static String prepareForSpeech(
    String rawText, {
    int maxChars = maxSpeechChars,
  }) {
    var text = rawText.replaceAll('\r\n', '\n');
    if (text.trim().isEmpty) return '';

    text = text.replaceAll(_citationIdTagRegex, '');
    text = text
        .replaceAll(_headingRegex, '')
        .replaceAll(_listBulletRegex, '')
        .replaceAllMapped(_boldStarRegex, (m) => m.group(1) ?? '')
        .replaceAllMapped(_boldUnderRegex, (m) => m.group(1) ?? '')
        .replaceAllMapped(_italicStarRegex, (m) => m.group(1) ?? '')
        .replaceAllMapped(_inlineCodeRegex, (m) => m.group(1) ?? '')
        .replaceAll('**', '')
        .replaceAll('__', '');

    text = _applyOttomanAliases(text);

    text = text
        .replaceAll(_paragraphBreakRegex, ' <short pause> ')
        .replaceAll(_singleNewlineRegex, ' ')
        .replaceAll(_multiSpaceRegex, ' ')
        .replaceAll(_dupPauseRegex, ' <short pause> ')
        .trim();

    if (text.startsWith('<short pause>')) {
      text = text.substring('<short pause>'.length).trim();
    }
    if (text.endsWith('<short pause>')) {
      text = text.substring(0, text.length - '<short pause>'.length).trim();
    }

    if (text.length > maxChars) {
      final slice = text.substring(0, maxChars);
      final lastBoundary = <int>[
        slice.lastIndexOf('. '),
        slice.lastIndexOf('! '),
        slice.lastIndexOf('? '),
      ].reduce((a, b) => a > b ? a : b);
      if (lastBoundary > maxChars ~/ 2) {
        text = slice.substring(0, lastBoundary + 1).trim();
      } else {
        final lastSpace = slice.lastIndexOf(' ');
        text = (lastSpace > maxChars ~/ 2 ? slice.substring(0, lastSpace) : slice)
            .trim();
      }
    }
    return text;
  }

  static String _applyOttomanAliases(String input) {
    var text = input;
    text = text.replaceAll(RegExp(r"ye['’]s", caseSensitive: false), 'yeis');
    text = text.replaceAll('Şuâlar', 'Şualar').replaceAll('şuâlar', 'şualar');
    text = text.replaceAll('Lâhika', 'Lahika').replaceAll('lâhika', 'lahika');
    text = text.replaceAll('İhlâs', 'İhlas').replaceAll('ihlâs', 'ihlas');
    text = text.replaceAllMapped(
      RegExp(r'kâinat', caseSensitive: false),
      (m) => (m.group(0)?.startsWith('K') ?? false) ? 'Kainat' : 'kainat',
    );
    text = text.replaceAllMapped(
      RegExp(r'hakîkat', caseSensitive: false),
      (m) => (m.group(0)?.startsWith('H') ?? false) ? 'Hakikat' : 'hakikat',
    );
    text = text.replaceAllMapped(
      RegExp(r'âlem', caseSensitive: false),
      (m) => (m.group(0)?.startsWith('Â') ?? false) ? 'Alem' : 'alem',
    );
    text = text.replaceAllMapped(
      RegExp(r'duâ', caseSensitive: false),
      (m) => (m.group(0)?.startsWith('D') ?? false) ? 'Dua' : 'dua',
    );
    return text;
  }

  static bool isRiffWav(Uint8List bytes) {
    return bytes.length >= 12 &&
        bytes[0] == 0x52 && // R
        bytes[1] == 0x49 && // I
        bytes[2] == 0x46 && // F
        bytes[3] == 0x46 && // F
        bytes[8] == 0x57 && // W
        bytes[9] == 0x41 && // A
        bytes[10] == 0x56 && // V
        bytes[11] == 0x45; // E
  }

  static int parseSampleRateFromMime(String mimeType, {int fallback = 24000}) {
    final match = _sampleRateRegex.firstMatch(mimeType);
    if (match == null) return fallback;
    final parsed = int.tryParse(match.group(1) ?? '');
    if (parsed == null || parsed < 8000 || parsed > 96000) return fallback;
    return parsed;
  }

  /// Wraps raw signed 16-bit little-endian PCM bytes in a standard 44-byte RIFF/WAVE header.
  static Uint8List wrapPcm16AsWav(
    Uint8List pcmBytes, {
    int sampleRate = 24000,
    int channels = 1,
  }) {
    final dataLength = pcmBytes.length;
    final byteRate = sampleRate * channels * 2;
    final blockAlign = channels * 2;
    final out = Uint8List(44 + dataLength);
    final bd = ByteData.sublistView(out);

    // "RIFF"
    out[0] = 0x52;
    out[1] = 0x49;
    out[2] = 0x46;
    out[3] = 0x46;
    bd.setUint32(4, 36 + dataLength, Endian.little);
    // "WAVE"
    out[8] = 0x57;
    out[9] = 0x41;
    out[10] = 0x56;
    out[11] = 0x45;
    // "fmt "
    out[12] = 0x66;
    out[13] = 0x6D;
    out[14] = 0x74;
    out[15] = 0x20;
    bd.setUint32(16, 16, Endian.little); // PCM chunk size
    bd.setUint16(20, 1, Endian.little); // AudioFormat = PCM
    bd.setUint16(22, channels, Endian.little);
    bd.setUint32(24, sampleRate, Endian.little);
    bd.setUint32(28, byteRate, Endian.little);
    bd.setUint16(32, blockAlign, Endian.little);
    bd.setUint16(34, 16, Endian.little); // BitsPerSample
    // "data"
    out[36] = 0x64;
    out[37] = 0x61;
    out[38] = 0x74;
    out[39] = 0x61;
    bd.setUint32(40, dataLength, Endian.little);

    out.setRange(44, 44 + dataLength, pcmBytes);
    return out;
  }
}

/// On-device atomic LRU disk cache for synthesized chat-bubble audio files (~50 MB default).
final class BubbleTtsAudioCache {
  BubbleTtsAudioCache({
    required this.directory,
    this.maxBytes = defaultMaxBytes,
  });

  static const int defaultMaxBytes = 50 * 1024 * 1024;
  static const CitationIntegrityVerifier _hasher = CitationIntegrityVerifier();

  final Directory directory;
  final int maxBytes;

  String computeCacheKey({
    required String voiceName,
    required String model,
    required String normalizedText,
  }) {
    final canonical = jsonEncode(<String, String>{
      'voice': voiceName.trim(),
      'model': model.trim(),
      'text': normalizedText.trim(),
    });
    return _hasher.computeUtf8Sha256(canonical).value;
  }

  Future<File?> lookup(String key) async {
    for (final ext in const <String>['mp3', 'wav']) {
      final candidate = File(
        '${directory.path}${Platform.pathSeparator}$key.$ext',
      );
      if (candidate.existsSync()) {
        final len = await candidate.length();
        if (len > 0) {
          try {
            await candidate.setLastModified(DateTime.now());
          } catch (_) {
            // Best-effort LRU touch only.
          }
          return candidate;
        }
      }
    }
    return null;
  }

  Future<File> store(
    String key,
    Uint8List bytes, {
    required String extension,
  }) async {
    await directory.create(recursive: true);
    final cleanExt = extension.startsWith('.') ? extension.substring(1) : extension;
    final dest = File(
      '${directory.path}${Platform.pathSeparator}$key.$cleanExt',
    );
    final temp = File('${dest.path}.part');
    await temp.writeAsBytes(bytes, flush: true);
    if (dest.existsSync()) {
      await dest.delete();
    }
    await temp.rename(dest.path);
    await _evictIfNeeded(protectedPath: dest.path);
    return dest;
  }

  Future<void> _evictIfNeeded({String? protectedPath}) async {
    if (!directory.existsSync()) return;
    final entries = <({File file, int size, DateTime modified})>[];
    var totalBytes = 0;

    await for (final entity in directory.list(followLinks: false)) {
      if (entity is! File) continue;
      if (entity.path.endsWith('.part')) continue;
      try {
        final stat = await entity.stat();
        entries.add((
          file: entity,
          size: stat.size,
          modified: stat.modified,
        ));
        totalBytes += stat.size;
      } catch (_) {
        // Ignore transient FS errors.
      }
    }

    if (totalBytes <= maxBytes) return;

    entries.sort((a, b) => a.modified.compareTo(b.modified));
    for (final entry in entries) {
      if (totalBytes <= maxBytes) break;
      if (entry.file.path == protectedPath) continue;
      try {
        await entry.file.delete();
        totalBytes -= entry.size;
      } catch (_) {
        // Ignore deletion race.
      }
    }
  }
}

/// Local loopback HTTP bridge (`127.0.0.1:0`) that streams live chunked `audio/mpeg`
/// into `just_audio` (compatible with both iOS AVPlayer and Android Media3 via
/// `Accept-Ranges: none`) while teeing the complete MP3 into the local disk cache.
///
/// Replays from an in-memory chunk list so iOS AVPlayer probe/reconnect requests
/// never trigger a second upstream API call.
@visibleForTesting
final class LocalTtsLoopbackStream {
  LocalTtsLoopbackStream._({
    required HttpServer server,
    required String token,
    required Stream<List<int>> upstream,
    required Future<File> Function(Uint8List bytes) onCompleteBytes,
    Future<void> Function()? onCancelUpstream,
  })  : _server = server,
        streamUri = Uri.parse(
          'http://127.0.0.1:${server.port}/tts/$token.mp3',
        ),
        _onCompleteBytes = onCompleteBytes,
        _onCancelUpstream = onCancelUpstream {
    _server.listen(_handleRequest, onError: (_) {});
    _upstreamSub = upstream.listen(
      (chunk) {
        if (_cancelled || chunk.isEmpty) return;
        final copy = chunk is Uint8List ? chunk : Uint8List.fromList(chunk);
        _chunks.add(copy);
        _totalBytes += copy.length;
        _notifyListeners();
      },
      onError: (_) {
        _upstreamError = true;
        _notifyListeners();
        _completeCache(null);
        unawaited(
          Future<void>.sync(() => _onCancelUpstream?.call()).catchError((_) {}),
        );
      },
      onDone: () {
        _upstreamDone = true;
        _notifyListeners();
        if (_cancelled || _upstreamError || _totalBytes == 0) {
          _completeCache(null);
          unawaited(
            Future<void>.sync(() => _onCancelUpstream?.call())
                .catchError((_) {}),
          );
          return;
        }
        final builder = BytesBuilder(copy: false);
        for (final c in _chunks) {
          builder.add(c);
        }
        final fullBytes = builder.takeBytes();
        unawaited(
          _onCompleteBytes(fullBytes)
              .then((file) => _completeCache(file))
              .catchError((_) => _completeCache(null)),
        );
      },
      cancelOnError: true,
    );
  }

  static int _nextTokenId = 0;

  static Future<LocalTtsLoopbackStream> start({
    required Stream<List<int>> upstream,
    required Future<File> Function(Uint8List bytes) onCompleteBytes,
    Future<void> Function()? onCancelUpstream,
  }) async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final token =
        '${DateTime.now().microsecondsSinceEpoch}_${++_nextTokenId}';
    return LocalTtsLoopbackStream._(
      server: server,
      token: token,
      upstream: upstream,
      onCompleteBytes: onCompleteBytes,
      onCancelUpstream: onCancelUpstream,
    );
  }

  final HttpServer _server;
  final Uri streamUri;
  final Future<File> Function(Uint8List bytes) _onCompleteBytes;
  final Future<void> Function()? _onCancelUpstream;

  final List<Uint8List> _chunks = <Uint8List>[];
  final StreamController<void> _updateController =
      StreamController<void>.broadcast();
  final Completer<File?> _cacheCompleter = Completer<File?>();

  StreamSubscription<List<int>>? _upstreamSub;
  int _totalBytes = 0;
  bool _upstreamDone = false;
  bool _upstreamError = false;
  bool _cancelled = false;
  bool _closed = false;

  Future<File?> get cacheCompleted => _cacheCompleter.future;

  void _notifyListeners() {
    if (!_updateController.isClosed) {
      _updateController.add(null);
    }
  }

  void _completeCache(File? file) {
    if (!_cacheCompleter.isCompleted) {
      _cacheCompleter.complete(file);
    }
  }

  Future<void> _handleRequest(HttpRequest request) async {
    final response = request.response;
    if (request.uri.path != streamUri.path) {
      response.statusCode = HttpStatus.notFound;
      try {
        await response.close();
      } catch (_) {}
      return;
    }
    response.headers.contentType = ContentType('audio', 'mpeg');
    response.headers.set('Accept-Ranges', 'none');
    response.headers.set('Cache-Control', 'no-store');
    response.bufferOutput = false;

    if (request.method == 'HEAD') {
      response.statusCode = HttpStatus.ok;
      try {
        await response.close();
      } catch (_) {}
      return;
    }

    response.statusCode = HttpStatus.ok;
    var index = 0;
    try {
      while (true) {
        while (index < _chunks.length) {
          response.add(_chunks[index]);
          index++;
          await response.flush();
        }
        if (_upstreamDone || _upstreamError || _cancelled) {
          break;
        }
        if (_updateController.isClosed) break;
        await _updateController.stream.first;
      }
    } catch (_) {
      // Player probe or client disconnect — keep upstream alive unless cancelled.
    } finally {
      try {
        await response.close();
      } catch (_) {}
    }
  }

  /// Cancels upstream synthesis immediately (triggering server-side abort) and
  /// tears down the local loopback HTTP server.
  Future<void> cancel() async {
    if (_closed) return;
    _closed = true;
    _cancelled = true;
    _notifyListeners();
    try {
      await _upstreamSub?.cancel();
    } catch (_) {}
    try {
      await _onCancelUpstream?.call();
    } catch (_) {}
    _completeCache(null);
    _chunks.clear();
    try {
      await _server.close(force: true);
    } catch (_) {}
    if (!_updateController.isClosed) {
      await _updateController.close();
    }
  }

  /// Closes the loopback HTTP server after playback finishes without aborting
  /// an already-completed upstream cache write.
  Future<void> closeServerAfterPlayback() async {
    if (_closed) return;
    if (!_upstreamDone) {
      await cancel();
      return;
    }
    _closed = true;
    _chunks.clear();
    try {
      await _server.close(force: true);
    } catch (_) {}
    if (!_updateController.isClosed) {
      await _updateController.close();
    }
  }
}

/// Typed outcome returned by [BubbleTtsSynthesizerPort].
sealed class BubbleTtsSynthesisOutcome {
  const BubbleTtsSynthesisOutcome();
}

final class BubbleTtsSynthesisSuccess extends BubbleTtsSynthesisOutcome {
  const BubbleTtsSynthesisSuccess({
    required this.file,
    required this.fromCache,
  });

  final File file;
  final bool fromCache;
}

final class BubbleTtsSynthesisStream extends BubbleTtsSynthesisOutcome {
  const BubbleTtsSynthesisStream({
    required this.streamUri,
    required this.cancelUpstream,
    required this.closeAfterPlayback,
    required this.cacheCompleted,
  });

  final Uri streamUri;
  final Future<void> Function() cancelUpstream;
  final Future<void> Function() closeAfterPlayback;
  final Future<File?> cacheCompleted;
}

final class BubbleTtsSynthesisFailure extends BubbleTtsSynthesisOutcome {
  const BubbleTtsSynthesisFailure({
    required this.message,
    this.suggestSettings = false,
  });

  final String message;
  final bool suggestSettings;
}

abstract interface class BubbleTtsSynthesizerPort {
  Future<BubbleTtsSynthesisOutcome> synthesize({
    required String rawText,
  });
}

/// Gemini 3.8 Flash TTS synthesizer using the selected #06 signature "NurAI Hoca" voice:
/// 1. Check 50 MB local LRU cache (100% offline hit).
/// 2. If user supplied a personal Gemini BYOK API key, call Gemini API v1beta directly.
/// 3. Else if Cloud Proxy is configured, stream live via `POST /v1/tts/stream` (40 kbps mono MP3)
///    with automatic fallback to unary `POST /v1/tts` on HTTP 404.
/// 4. Never falls back to robotic on-device TTS.
final class GeminiBubbleTtsSynthesizer implements BubbleTtsSynthesizerPort {
  GeminiBubbleTtsSynthesizer({
    required BubbleTtsAudioCache cache,
    required AppEndpointsConfig endpoints,
    required AiProviderController providerController,
    this.model = defaultModel,
    this.voiceName = defaultVoiceName,
    this.style = defaultStyle,
    this.timeout = const Duration(seconds: 45),
    this.streamHeaderTimeout = const Duration(seconds: 25),
    http.Client? client,
    http.Client Function()? streamClientFactory,
  })  : _cache = cache,
        _endpoints = endpoints,
        _providerController = providerController,
        _client = client ?? http.Client(),
        _hasInjectedClient = client != null,
        _streamClientFactory = streamClientFactory;

  static const String defaultModel = 'gemini-3.8-flash-tts';
  static const String defaultVoiceName = 'tr-tr-storyteller-1';
  static const String defaultStyle =
      'Dignified, solemn, deeply moving Turkish religious scholar and preacher (müderris / vaiz) delivering heartfelt spiritual counsel. Slow, measured cadence, rich low baritone gravitas, gentle emotional sincerity, and respectful stillness at pauses.';

  static const String _offlineMessage =
      'Seslendirme için internet bağlantısı gerekiyor. Daha önce dinlediğin cevapları çevrimdışı dinleyebilirsin.';
  static const String _quotaMessage =
      "Günlük ücretsiz seslendirme kotası doldu. Ayarlar'dan kendi Gemini API anahtarını bağlayarak devam edebilirsin.";
  static const String _unconfiguredMessage =
      "Seslendirme için bulut bağlantısı veya Ayarlar'dan Gemini API anahtarı gerekiyor.";

  final BubbleTtsAudioCache _cache;
  final AppEndpointsConfig _endpoints;
  final AiProviderController _providerController;
  final String model;
  final String voiceName;
  final String style;
  final Duration timeout;
  final Duration streamHeaderTimeout;
  final http.Client _client;
  final bool _hasInjectedClient;
  final http.Client Function()? _streamClientFactory;

  String? _resolveByokGeminiKey() {
    final settings = _providerController.value;
    final key = settings.byokApiKey.trim();
    if (key.isEmpty || settings.byokVendor != ByokVendor.gemini) return null;
    if (settings.mode == AiProviderMode.byokApiKey) return key;
    if (_endpoints.cloudProxyBaseUri == null) return key;
    return null;
  }

  @override
  Future<BubbleTtsSynthesisOutcome> synthesize({
    required String rawText,
  }) async {
    final normalized = BubbleTtsTextNormalizer.prepareForSpeech(rawText);
    if (normalized.isEmpty) {
      return const BubbleTtsSynthesisFailure(
        message: 'Bu mesajda seslendirilecek metin bulunamadı.',
      );
    }

    final cacheKey = _cache.computeCacheKey(
      voiceName: voiceName,
      model: model,
      normalizedText: normalized,
    );

    final cached = await _cache.lookup(cacheKey);
    if (cached != null) {
      return BubbleTtsSynthesisSuccess(file: cached, fromCache: true);
    }

    final byokGeminiKey = _resolveByokGeminiKey();
    if (byokGeminiKey != null) {
      return _synthesizeViaGeminiByok(
        apiKey: byokGeminiKey,
        cacheKey: cacheKey,
        normalizedText: normalized,
      );
    }

    final proxyBase = _endpoints.cloudProxyBaseUri;
    if (proxyBase != null) {
      return _synthesizeViaProxy(
        proxyBase: proxyBase,
        cacheKey: cacheKey,
        normalizedText: normalized,
      );
    }

    return const BubbleTtsSynthesisFailure(
      message: _unconfiguredMessage,
      suggestSettings: true,
    );
  }

  Future<BubbleTtsSynthesisOutcome> _synthesizeViaGeminiByok({
    required String apiKey,
    required String cacheKey,
    required String normalizedText,
  }) async {
    final uri = Uri.parse(
      'https://generativelanguage.googleapis.com/v1beta/models/${Uri.encodeComponent(model)}:generateContent',
    );
    final payload = <String, Object?>{
      'contents': <Map<String, Object?>>[
        <String, Object?>{
          'role': 'user',
          'parts': <Map<String, Object?>>[
            <String, Object?>{
              'text': normalizedText,
              'speechMetadata': <String, String>{'style': style},
            },
          ],
        },
      ],
      'generationConfig': <String, Object?>{
        'responseModalities': <String>['AUDIO'],
        'speechConfig': <String, Object?>{
          'voiceConfig': <String, Object?>{
            'prebuiltVoiceConfig': <String, String>{
              'voiceName': voiceName,
            },
          },
        },
      },
    };

    try {
      final resp = await _client
          .post(
            uri,
            headers: <String, String>{
              'x-goog-api-key': apiKey,
              'content-type': 'application/json',
              'accept': 'application/json',
            },
            body: jsonEncode(payload),
          )
          .timeout(timeout);

      if (resp.statusCode == 429) {
        return const BubbleTtsSynthesisFailure(
          message:
              'Gemini API seslendirme kotası aşıldı. Lütfen biraz bekleyip tekrar dene.',
          suggestSettings: true,
        );
      }
      if (resp.statusCode != 200) {
        final detail = _extractErrorMessage(resp.bodyBytes);
        return BubbleTtsSynthesisFailure(
          message: detail.isNotEmpty
              ? 'Seslendirme üretilemedi: $detail'
              : 'Seslendirme üretilemedi (HTTP ${resp.statusCode}).',
          suggestSettings: resp.statusCode == 401 || resp.statusCode == 403,
        );
      }

      final decoded = jsonDecode(utf8.decode(resp.bodyBytes));
      final inline = _extractInlineAudio(decoded);
      if (inline == null) {
        return const BubbleTtsSynthesisFailure(
          message: 'Seslendirme yanıtında ses verisi bulunamadı.',
        );
      }

      final rawBytes = base64Decode(inline.data);
      if (rawBytes.isEmpty) {
        return const BubbleTtsSynthesisFailure(
          message: 'Seslendirme verisi boş döndü.',
        );
      }

      final wavBytes = BubbleTtsTextNormalizer.isRiffWav(rawBytes)
          ? rawBytes
          : BubbleTtsTextNormalizer.wrapPcm16AsWav(
              rawBytes,
              sampleRate: BubbleTtsTextNormalizer.parseSampleRateFromMime(
                inline.mimeType,
              ),
            );
      final file = await _cache.store(cacheKey, wavBytes, extension: 'wav');
      return BubbleTtsSynthesisSuccess(file: file, fromCache: false);
    } on SocketException {
      return const BubbleTtsSynthesisFailure(message: _offlineMessage);
    } on TimeoutException {
      return const BubbleTtsSynthesisFailure(
        message: 'Seslendirme isteği zaman aşımına uğradı. Lütfen tekrar dene.',
      );
    } on http.ClientException {
      return const BubbleTtsSynthesisFailure(message: _offlineMessage);
    } catch (_) {
      return const BubbleTtsSynthesisFailure(
        message: 'Seslendirme sırasında beklenmeyen bir hata oluştu.',
      );
    }
  }

  Future<BubbleTtsSynthesisOutcome> _synthesizeViaProxy({
    required Uri proxyBase,
    required String cacheKey,
    required String normalizedText,
  }) async {
    final streamUri = proxyBase.resolve('/v1/tts/stream');
    final dedicatedClient = _streamClientFactory != null
        ? _streamClientFactory()
        : (_hasInjectedClient ? null : http.Client());
    final activeClient = dedicatedClient ?? _client;
    var ownershipTransferred = false;

    try {
      final deviceId = (await _providerController.ensureExtAgentHostId()).trim();
      final appToken = _endpoints.cloudProxyAppToken.trim();
      final req = http.Request('POST', streamUri)
        ..headers.addAll(<String, String>{
          'content-type': 'application/json',
          'accept': 'audio/mpeg, audio/wav, application/json',
          if (appToken.isNotEmpty) 'x-nurai-app-token': appToken,
          if (deviceId.isNotEmpty) 'x-nurai-device-id': deviceId,
        })
        ..body = jsonEncode(<String, Object?>{'text': normalizedText});

      final resp = await activeClient.send(req).timeout(streamHeaderTimeout);

      // Graceful downgrade when talking to an older proxy without /v1/tts/stream.
      if (resp.statusCode == 404) {
        await resp.stream.drain<void>().catchError((_) {});
        dedicatedClient?.close();
        return await _synthesizeViaProxyUnary(
          proxyBase: proxyBase,
          cacheKey: cacheKey,
          normalizedText: normalizedText,
        );
      }

      if (resp.statusCode == 429) {
        final errBytes = await resp.stream.toBytes().timeout(timeout);
        final serverMsg = _extractErrorMessage(errBytes);
        return BubbleTtsSynthesisFailure(
          message: serverMsg.isNotEmpty ? serverMsg : _quotaMessage,
          suggestSettings: true,
        );
      }

      if (resp.statusCode != 200) {
        final errBytes = await resp.stream.toBytes().timeout(timeout);
        final serverMsg = _extractErrorMessage(errBytes);
        return BubbleTtsSynthesisFailure(
          message: serverMsg.isNotEmpty
              ? serverMsg
              : 'Seslendirme üretilemedi (HTTP ${resp.statusCode}).',
          suggestSettings: resp.statusCode == 503,
        );
      }

      final contentType = (resp.headers['content-type'] ?? '').toLowerCase();
      final extension =
          contentType.contains('mpeg') || contentType.contains('mp3')
              ? 'mp3'
              : 'wav';
      final isServerRamHit =
          (resp.headers['x-nurai-tts-cache'] ?? '').toLowerCase() == 'hit';

      // Server RAM cache HIT or non-MP3 response: download rapidly to disk for full seek support.
      if (isServerRamHit || extension != 'mp3') {
        final audioBytes = await resp.stream.toBytes().timeout(timeout);
        if (audioBytes.isEmpty) {
          return const BubbleTtsSynthesisFailure(
            message: 'Seslendirme servisi boş ses döndürdü.',
          );
        }
        final file = await _cache.store(
          cacheKey,
          audioBytes,
          extension: extension,
        );
        return BubbleTtsSynthesisSuccess(file: file, fromCache: false);
      }

      // Live chunked audio/mpeg stream: spin up local loopback bridge so playback
      // starts in ~1.5-2s while teeing completed bytes into the 50 MB local cache.
      final bridge = await LocalTtsLoopbackStream.start(
        upstream: resp.stream,
        onCompleteBytes: (bytes) async {
          try {
            return await _cache.store(cacheKey, bytes, extension: 'mp3');
          } finally {
            dedicatedClient?.close();
          }
        },
        onCancelUpstream: () async {
          dedicatedClient?.close();
        },
      );
      ownershipTransferred = true;
      return BubbleTtsSynthesisStream(
        streamUri: bridge.streamUri,
        cancelUpstream: bridge.cancel,
        closeAfterPlayback: bridge.closeServerAfterPlayback,
        cacheCompleted: bridge.cacheCompleted,
      );
    } on SocketException {
      return const BubbleTtsSynthesisFailure(message: _offlineMessage);
    } on TimeoutException {
      return const BubbleTtsSynthesisFailure(
        message: 'Seslendirme isteği zaman aşımına uğradı. Lütfen tekrar dene.',
      );
    } on http.ClientException {
      return const BubbleTtsSynthesisFailure(message: _offlineMessage);
    } catch (_) {
      return const BubbleTtsSynthesisFailure(
        message: 'Seslendirme sırasında beklenmeyen bir hata oluştu.',
      );
    } finally {
      if (!ownershipTransferred) {
        dedicatedClient?.close();
      }
    }
  }

  Future<BubbleTtsSynthesisOutcome> _synthesizeViaProxyUnary({
    required Uri proxyBase,
    required String cacheKey,
    required String normalizedText,
  }) async {
    final uri = proxyBase.resolve('/v1/tts');
    try {
      final deviceId = (await _providerController.ensureExtAgentHostId()).trim();
      final appToken = _endpoints.cloudProxyAppToken.trim();
      final resp = await _client
          .post(
            uri,
            headers: <String, String>{
              'content-type': 'application/json',
              'accept': 'audio/mpeg, audio/wav, application/json',
              if (appToken.isNotEmpty) 'x-nurai-app-token': appToken,
              if (deviceId.isNotEmpty) 'x-nurai-device-id': deviceId,
            },
            body: jsonEncode(<String, Object?>{'text': normalizedText}),
          )
          .timeout(timeout);

      if (resp.statusCode == 429) {
        final serverMsg = _extractErrorMessage(resp.bodyBytes);
        return BubbleTtsSynthesisFailure(
          message: serverMsg.isNotEmpty ? serverMsg : _quotaMessage,
          suggestSettings: true,
        );
      }

      if (resp.statusCode != 200) {
        final serverMsg = _extractErrorMessage(resp.bodyBytes);
        return BubbleTtsSynthesisFailure(
          message: serverMsg.isNotEmpty
              ? serverMsg
              : 'Seslendirme üretilemedi (HTTP ${resp.statusCode}).',
          suggestSettings: resp.statusCode == 503,
        );
      }

      final audioBytes = resp.bodyBytes;
      if (audioBytes.isEmpty) {
        return const BubbleTtsSynthesisFailure(
          message: 'Seslendirme servisi boş ses döndürdü.',
        );
      }

      final contentType = (resp.headers['content-type'] ?? '').toLowerCase();
      final extension = contentType.contains('mpeg') || contentType.contains('mp3')
          ? 'mp3'
          : 'wav';
      final file = await _cache.store(
        cacheKey,
        audioBytes,
        extension: extension,
      );
      return BubbleTtsSynthesisSuccess(file: file, fromCache: false);
    } on SocketException {
      return const BubbleTtsSynthesisFailure(message: _offlineMessage);
    } on TimeoutException {
      return const BubbleTtsSynthesisFailure(
        message: 'Seslendirme isteği zaman aşımına uğradı. Lütfen tekrar dene.',
      );
    } on http.ClientException {
      return const BubbleTtsSynthesisFailure(message: _offlineMessage);
    } catch (_) {
      return const BubbleTtsSynthesisFailure(
        message: 'Seslendirme sırasında beklenmeyen bir hata oluştu.',
      );
    }
  }

  static ({String data, String mimeType})? _extractInlineAudio(Object? decoded) {
    if (decoded is! Map<String, Object?>) return null;
    final candidates = decoded['candidates'];
    if (candidates is! List<Object?> || candidates.isEmpty) return null;
    final first = candidates.first;
    if (first is! Map<String, Object?>) return null;
    final content = first['content'];
    if (content is! Map<String, Object?>) return null;
    final parts = content['parts'];
    if (parts is! List<Object?>) return null;
    for (final part in parts) {
      if (part is! Map<String, Object?>) continue;
      final inline = part['inlineData'] ?? part['inline_data'];
      if (inline is Map<String, Object?>) {
        final data = inline['data'];
        if (data is String && data.isNotEmpty) {
          final mime = (inline['mimeType'] ?? inline['mime_type'] ?? 'audio/L16;rate=24000')
              .toString();
          return (data: data, mimeType: mime);
        }
      }
    }
    return null;
  }

  static String _extractErrorMessage(List<int> bodyBytes) {
    try {
      final raw = utf8.decode(bodyBytes, allowMalformed: true).trim();
      if (raw.isEmpty) return '';
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, Object?>) {
        final top = decoded['message'];
        if (top is String && top.trim().isNotEmpty) return top.trim();
        final err = decoded['error'];
        if (err is Map<String, Object?>) {
          final msg = err['message'];
          if (msg is String && msg.trim().isNotEmpty) return msg.trim();
        }
      }
    } catch (_) {
      // Non-JSON error response body.
    }
    return '';
  }
}

/// Abstract playback engine so widget/unit tests run cleanly without platform plugins.
abstract interface class BubbleTtsAudioEnginePort {
  Stream<Duration> get positionStream;
  Stream<Duration> get durationStream;
  Stream<bool> get playingStream;
  Stream<void> get completedStream;

  Future<void> loadFile(String filePath);
  Future<void> loadUrl(Uri uri);
  Future<void> play();
  Future<void> pause();
  Future<void> stop();
  Future<void> seek(Duration position);
  Future<void> setSpeed(double speed);
  Future<void> dispose();
}

/// Production engine backed by a dedicated `just_audio` [AudioPlayer].
final class JustAudioBubbleTtsEngine implements BubbleTtsAudioEnginePort {
  JustAudioBubbleTtsEngine({AudioPlayer? player})
      : _player = player ?? AudioPlayer() {
    _playerStateSub = _player.playerStateStream.listen((state) {
      if (state.processingState == ProcessingState.completed &&
          !_completedController.isClosed) {
        _completedController.add(null);
      }
    });
  }

  final AudioPlayer _player;
  final StreamController<void> _completedController =
      StreamController<void>.broadcast();
  StreamSubscription<PlayerState>? _playerStateSub;

  @override
  Stream<Duration> get positionStream => _player.positionStream;

  @override
  Stream<Duration> get durationStream =>
      _player.durationStream.where((d) => d != null).cast<Duration>();

  @override
  Stream<bool> get playingStream => _player.playingStream;

  @override
  Stream<void> get completedStream => _completedController.stream;

  @override
  Future<void> loadFile(String filePath) async {
    await _player.setFilePath(filePath);
  }

  @override
  Future<void> loadUrl(Uri uri) async {
    await _player.setUrl(uri.toString());
  }

  @override
  Future<void> play() => _player.play();

  @override
  Future<void> pause() => _player.pause();

  @override
  Future<void> stop() => _player.stop();

  @override
  Future<void> seek(Duration position) => _player.seek(position);

  @override
  Future<void> setSpeed(double speed) =>
      _player.setSpeed(speed.clamp(0.5, 2.0));

  @override
  Future<void> dispose() async {
    await _playerStateSub?.cancel();
    await _completedController.close();
    await _player.dispose();
  }
}

/// Headless simulated engine for unit/widget tests.
final class SimulatedBubbleTtsEngine implements BubbleTtsAudioEnginePort {
  final StreamController<Duration> _positionController =
      StreamController<Duration>.broadcast();
  final StreamController<Duration> _durationController =
      StreamController<Duration>.broadcast();
  final StreamController<bool> _playingController =
      StreamController<bool>.broadcast();
  final StreamController<void> _completedController =
      StreamController<void>.broadcast();

  String? lastLoadedPath;
  Uri? lastLoadedUri;
  double lastSpeed = 1.0;
  Duration lastPosition = Duration.zero;
  bool isPlaying = false;
  bool disposed = false;

  @override
  Stream<Duration> get positionStream => _positionController.stream;

  @override
  Stream<Duration> get durationStream => _durationController.stream;

  @override
  Stream<bool> get playingStream => _playingController.stream;

  @override
  Stream<void> get completedStream => _completedController.stream;

  @override
  Future<void> loadFile(String filePath) async {
    lastLoadedPath = filePath;
    lastLoadedUri = null;
    lastPosition = Duration.zero;
    _durationController.add(const Duration(seconds: 28));
    _positionController.add(Duration.zero);
  }

  @override
  Future<void> loadUrl(Uri uri) async {
    lastLoadedUri = uri;
    lastLoadedPath = null;
    lastPosition = Duration.zero;
    _durationController.add(Duration.zero);
    _positionController.add(Duration.zero);
  }

  @override
  Future<void> play() async {
    isPlaying = true;
    _playingController.add(true);
  }

  @override
  Future<void> pause() async {
    isPlaying = false;
    _playingController.add(false);
  }

  @override
  Future<void> stop() async {
    isPlaying = false;
    lastPosition = Duration.zero;
    _playingController.add(false);
    _positionController.add(Duration.zero);
  }

  @override
  Future<void> seek(Duration position) async {
    lastPosition = position;
    _positionController.add(position);
  }

  @override
  Future<void> setSpeed(double speed) async {
    lastSpeed = speed.clamp(0.5, 2.0);
  }

  void simulateComplete() {
    isPlaying = false;
    _completedController.add(null);
  }

  @override
  Future<void> dispose() async {
    disposed = true;
    await _positionController.close();
    await _durationController.close();
    await _playingController.close();
    await _completedController.close();
  }
}

enum BubbleTtsPhase {
  idle,
  loading,
  playing,
  paused,
  error,
}

final class BubbleTtsPlaybackState {
  const BubbleTtsPlaybackState({
    this.phase = BubbleTtsPhase.idle,
    this.activeBubbleId,
    this.position = Duration.zero,
    this.duration = Duration.zero,
    this.speed = 1.0,
    this.isStreamingLive = false,
    this.errorBubbleId,
    this.errorMessage,
    this.suggestSettings = false,
  });

  final BubbleTtsPhase phase;
  final String? activeBubbleId;
  final Duration position;
  final Duration duration;
  final double speed;
  final bool isStreamingLive;
  final String? errorBubbleId;
  final String? errorMessage;
  final bool suggestSettings;

  bool isActiveFor(String bubbleId) =>
      activeBubbleId == bubbleId &&
      (phase == BubbleTtsPhase.loading ||
          phase == BubbleTtsPhase.playing ||
          phase == BubbleTtsPhase.paused);

  BubbleTtsPlaybackState copyWith({
    BubbleTtsPhase? phase,
    String? activeBubbleId,
    bool clearActiveBubble = false,
    Duration? position,
    Duration? duration,
    double? speed,
    bool? isStreamingLive,
    String? errorBubbleId,
    String? errorMessage,
    bool? suggestSettings,
    bool clearError = false,
  }) {
    return BubbleTtsPlaybackState(
      phase: phase ?? this.phase,
      activeBubbleId:
          clearActiveBubble ? null : (activeBubbleId ?? this.activeBubbleId),
      position: position ?? this.position,
      duration: duration ?? this.duration,
      speed: speed ?? this.speed,
      isStreamingLive: isStreamingLive ?? this.isStreamingLive,
      errorBubbleId: clearError ? null : (errorBubbleId ?? this.errorBubbleId),
      errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
      suggestSettings:
          clearError ? false : (suggestSettings ?? this.suggestSettings),
    );
  }
}

/// Manages single-active bubble TTS synthesis, playback speed, and mutual exclusion
/// with Külliyat book audio playback.
final class BubbleTtsController extends ValueNotifier<BubbleTtsPlaybackState> {
  BubbleTtsController({
    required BubbleTtsSynthesizerPort synthesizer,
    required BubbleTtsAudioEnginePort engine,
    AudioPlaybackPort? kulliyatAudioPort,
  })  : _synthesizer = synthesizer,
        _engine = engine,
        _kulliyatAudioPort = kulliyatAudioPort,
        super(const BubbleTtsPlaybackState()) {
    _positionSub = _engine.positionStream.listen((pos) {
      if (_disposed) return;
      if (value.phase == BubbleTtsPhase.playing ||
          value.phase == BubbleTtsPhase.paused) {
        value = value.copyWith(position: pos);
      }
    });
    _durationSub = _engine.durationStream.listen((dur) {
      if (_disposed) return;
      if (value.activeBubbleId != null) {
        value = value.copyWith(duration: dur);
      }
    });
    _completedSub = _engine.completedStream.listen((_) {
      if (_disposed) return;
      if (value.activeBubbleId != null) {
        final closeServer = _activeStreamCloser;
        _activeStreamCloser = null;
        _activeStreamCanceller = null;
        if (closeServer != null) {
          unawaited(closeServer());
        }
        value = BubbleTtsPlaybackState(speed: value.speed);
      }
    });
    _kulliyatSub = _kulliyatAudioPort?.stateStream.listen((audioState) {
      if (_disposed) return;
      if (audioState.isPlaying && value.phase == BubbleTtsPhase.playing) {
        unawaited(pause());
      }
    });
  }

  static const List<double> speedSteps = <double>[0.85, 1.0, 1.25];

  final BubbleTtsSynthesizerPort _synthesizer;
  final BubbleTtsAudioEnginePort _engine;
  final AudioPlaybackPort? _kulliyatAudioPort;

  StreamSubscription<Duration>? _positionSub;
  StreamSubscription<Duration>? _durationSub;
  StreamSubscription<void>? _completedSub;
  StreamSubscription<AudioPlaybackState>? _kulliyatSub;

  int _requestSeq = 0;
  bool _disposed = false;
  Future<void> Function()? _activeStreamCanceller;
  Future<void> Function()? _activeStreamCloser;

  Future<void> _cancelActiveStream() async {
    final cancel = _activeStreamCanceller;
    _activeStreamCanceller = null;
    _activeStreamCloser = null;
    if (cancel != null) {
      await cancel();
    }
  }

  Future<void> toggleBubble({
    required String bubbleId,
    required String rawText,
  }) async {
    if (_disposed) return;

    if (value.activeBubbleId == bubbleId) {
      if (value.phase == BubbleTtsPhase.playing) {
        await pause();
        return;
      }
      if (value.phase == BubbleTtsPhase.paused) {
        await _pauseKulliyatIfPlaying();
        await _engine.play();
        if (!_disposed && value.activeBubbleId == bubbleId) {
          value = value.copyWith(phase: BubbleTtsPhase.playing);
        }
        return;
      }
      if (value.phase == BubbleTtsPhase.loading) {
        await stop();
        return;
      }
    }

    final seq = ++_requestSeq;
    await _cancelActiveStream();
    await _pauseKulliyatIfPlaying();
    await _engine.stop();
    if (_disposed || seq != _requestSeq) return;

    value = BubbleTtsPlaybackState(
      phase: BubbleTtsPhase.loading,
      activeBubbleId: bubbleId,
      speed: value.speed,
    );

    final outcome = await _synthesizer.synthesize(rawText: rawText);
    if (_disposed || seq != _requestSeq) {
      if (outcome is BubbleTtsSynthesisStream) {
        unawaited(outcome.cancelUpstream());
      }
      return;
    }

    switch (outcome) {
      case BubbleTtsSynthesisSuccess(:final file):
        try {
          await _pauseKulliyatIfPlaying();
          await _engine.loadFile(file.path);
          await _engine.setSpeed(value.speed);
          if (_disposed || seq != _requestSeq) return;
          value = value.copyWith(
            phase: BubbleTtsPhase.playing,
            activeBubbleId: bubbleId,
            position: Duration.zero,
            isStreamingLive: false,
            clearError: true,
          );
          await _engine.play();
        } catch (_) {
          if (_disposed || seq != _requestSeq) return;
          value = BubbleTtsPlaybackState(
            phase: BubbleTtsPhase.error,
            speed: value.speed,
            errorBubbleId: bubbleId,
            errorMessage: 'Ses dosyası oynatılamadı. Lütfen tekrar dene.',
          );
        }
      case BubbleTtsSynthesisStream(
          :final streamUri,
          :final cancelUpstream,
          :final closeAfterPlayback,
        ):
        _activeStreamCanceller = cancelUpstream;
        _activeStreamCloser = closeAfterPlayback;
        try {
          await _pauseKulliyatIfPlaying();
          await _engine.loadUrl(streamUri);
          await _engine.setSpeed(value.speed);
          if (_disposed || seq != _requestSeq) {
            await _cancelActiveStream();
            return;
          }
          value = value.copyWith(
            phase: BubbleTtsPhase.playing,
            activeBubbleId: bubbleId,
            position: Duration.zero,
            duration: Duration.zero,
            isStreamingLive: true,
            clearError: true,
          );
          await _engine.play();
        } catch (_) {
          await _cancelActiveStream();
          if (_disposed || seq != _requestSeq) return;
          value = BubbleTtsPlaybackState(
            phase: BubbleTtsPhase.error,
            speed: value.speed,
            errorBubbleId: bubbleId,
            errorMessage: 'Canlı ses akışı başlatılamadı. Lütfen tekrar dene.',
          );
        }
      case BubbleTtsSynthesisFailure(:final message, :final suggestSettings):
        value = BubbleTtsPlaybackState(
          phase: BubbleTtsPhase.error,
          speed: value.speed,
          errorBubbleId: bubbleId,
          errorMessage: message,
          suggestSettings: suggestSettings,
        );
    }
  }

  Future<void> pause() async {
    if (_disposed) return;
    if (value.phase != BubbleTtsPhase.playing) return;
    await _engine.pause();
    if (!_disposed && value.phase == BubbleTtsPhase.playing) {
      value = value.copyWith(phase: BubbleTtsPhase.paused);
    }
  }

  Future<void> stop() async {
    if (_disposed) return;
    _requestSeq++;
    await _cancelActiveStream();
    await _engine.stop();
    if (!_disposed) {
      value = BubbleTtsPlaybackState(speed: value.speed);
    }
  }

  Future<void> seek(Duration position) async {
    if (_disposed) return;
    if (value.phase != BubbleTtsPhase.playing &&
        value.phase != BubbleTtsPhase.paused) {
      return;
    }
    final maxDur = value.duration;
    final clamped = maxDur > Duration.zero && position > maxDur
        ? maxDur
        : (position < Duration.zero ? Duration.zero : position);
    await _engine.seek(clamped);
    if (!_disposed) {
      value = value.copyWith(position: clamped);
    }
  }

  Future<void> cycleSpeed() async {
    final idx = speedSteps.indexWhere((s) => (s - value.speed).abs() < 0.02);
    final next = speedSteps[(idx + 1) % speedSteps.length];
    await setSpeed(next);
  }

  Future<void> setSpeed(double speed) async {
    if (_disposed) return;
    final clamped = speed.clamp(0.5, 2.0);
    await _engine.setSpeed(clamped);
    if (!_disposed) {
      value = value.copyWith(speed: clamped);
    }
  }

  void clearError() {
    if (_disposed || value.phase != BubbleTtsPhase.error) return;
    value = BubbleTtsPlaybackState(speed: value.speed);
  }

  Future<void> _pauseKulliyatIfPlaying() async {
    final kulliyat = _kulliyatAudioPort;
    if (kulliyat != null && kulliyat.currentState.isPlaying) {
      await kulliyat.pause();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _requestSeq++;
    unawaited(_cancelActiveStream());
    _positionSub?.cancel();
    _durationSub?.cancel();
    _completedSub?.cancel();
    _kulliyatSub?.cancel();
    unawaited(_engine.dispose());
    super.dispose();
  }
}
