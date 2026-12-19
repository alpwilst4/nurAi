import 'dart:async';

import 'package:speech_to_text/speech_recognition_error.dart';
import 'package:speech_to_text/speech_to_text.dart';

/// Deterministic lifecycle phase of an on-device voice dictation session.
enum VoiceInputPhase {
  idle,
  starting,
  listening,
  completed,
  error,
}

/// DIP port for strictly on-device speech-to-text dictation on GuidancePage.
/// Personal narratives MUST NEVER be streamed to cloud speech servers.
abstract interface class OnDeviceSpeechInputPort {
  bool get isListening;

  Future<bool> initialize();

  Future<String?> startTurkishOnDeviceListening({
    required void Function(String recognizedText) onTranscript,
    required void Function(String statusMessage) onStatus,
    void Function(VoiceInputPhase phase, String message)? onPhaseChanged,
    void Function(double normalizedLevel)? onSoundLevel,
  });

  Future<void> stopListening();
}

/// Real Flutter `speech_to_text` adapter enforcing `onDevice: true` and `tr_TR` locale.
final class SpeechToTextOnDeviceService implements OnDeviceSpeechInputPort {
  SpeechToTextOnDeviceService({SpeechToText? engine})
      : _engine = engine ?? SpeechToText();

  final SpeechToText _engine;
  bool _initialized = false;
  int _sessionId = 0;
  bool _sessionActive = false;
  bool _sessionRecognizedAny = false;
  void Function(String recognizedText)? _activeOnTranscript;
  void Function(String statusMessage)? _activeOnStatus;
  void Function(VoiceInputPhase phase, String message)? _activeOnPhaseChanged;
  void Function(double normalizedLevel)? _activeOnSoundLevel;

  /// Authoritative active session flag. Intentionally decoupled from delayed
  /// native `SpeechToText.isListening` transitions so finalResult / error
  /// callbacks immediately release UI listening state without sticking red.
  @override
  bool get isListening => _sessionActive;

  /// Normalizes platform-specific microphone RMS / dB levels into `0.0..1.0`.
  /// Handles iOS/macOS negative decibels (~ -50..0 dB), Android RMS (~ 0..10),
  /// and non-finite silence values (`-Infinity` / `NaN`).
  static double normalizeSoundLevel(double raw) {
    if (!raw.isFinite) return 0.0;
    if (raw <= 0.0) {
      return ((raw + 50.0) / 46.0).clamp(0.0, 1.0);
    }
    return (raw / 10.0).clamp(0.0, 1.0);
  }

  @override
  Future<bool> initialize() async {
    if (_initialized) {
      _engine.statusListener = _handleEngineStatus;
      _engine.errorListener = _handleEngineError;
      return true;
    }
    try {
      _initialized = await _engine.initialize(
        onStatus: _handleEngineStatus,
        onError: _handleEngineError,
      );
      if (_initialized) {
        _engine.statusListener = _handleEngineStatus;
        _engine.errorListener = _handleEngineError;
      }
      return _initialized;
    } catch (_) {
      return false;
    }
  }

  void _clearActiveCallbacks() {
    _sessionActive = false;
    _activeOnTranscript = null;
    _activeOnStatus = null;
    _activeOnPhaseChanged = null;
    _activeOnSoundLevel = null;
  }

  void _handleEngineStatus(String status) {
    if (status == SpeechToText.listeningStatus) {
      if (!_sessionActive ||
          (_activeOnStatus == null && _activeOnPhaseChanged == null)) {
        // Late native listening event arrived after session already ended or errored
        // (e.g. speech_to_text-7.5.0 iOS missing return on onDeviceError) — tear down immediately.
        unawaited(_forceTearDownEngine());
        return;
      }
      const msg = 'Dinleniyor (yalnızca cihaz içi · buluta ses gitmez)...';
      _activeOnPhaseChanged?.call(VoiceInputPhase.listening, msg);
      _activeOnStatus?.call(msg);
      return;
    }

    if (status == SpeechToText.notListeningStatus ||
        status == SpeechToText.doneStatus) {
      final wasActive = _sessionActive;
      final recognizedAny = _sessionRecognizedAny;
      final onPhase = _activeOnPhaseChanged;
      final onStatus = _activeOnStatus;
      _clearActiveCallbacks();
      if (wasActive) {
        if (recognizedAny) {
          const msg = 'Sesli aktarım tamamlandı (yalnızca cihaz içi).';
          onPhase?.call(VoiceInputPhase.completed, msg);
          onStatus?.call(msg);
        } else {
          const msg = 'Sesli dinleme kapatıldı.';
          onPhase?.call(VoiceInputPhase.idle, msg);
          onStatus?.call(msg);
        }
      }
    }
  }

  void _handleEngineError(SpeechRecognitionError error) {
    final onPhase = _activeOnPhaseChanged;
    final onStatus = _activeOnStatus;
    _sessionId++;
    _clearActiveCallbacks();
    unawaited(_forceTearDownEngine());

    final msg = error.errorMsg.toLowerCase();
    String friendly;
    if (msg.contains('no_match') || msg.contains('speech_timeout')) {
      friendly = 'Ses algılanmadı, sesli yazma kapatıldı.';
    } else if (msg.contains('permission') || msg.contains('denied')) {
      friendly = 'Mikrofon veya konuşma tanıma izni verilmedi.';
    } else if (msg.contains('ondevice') ||
        msg.contains('on_device') ||
        msg.contains('not_supported') ||
        msg.contains('assets_not_installed')) {
      friendly =
          'Cihaz içi çevrimdışı Türkçe ses paketi bulunamadı; gizlilik gereği buluta ses gönderilmedi.';
    } else {
      friendly = 'Sesli yazma durduruldu.';
    }
    onPhase?.call(VoiceInputPhase.error, friendly);
    onStatus?.call(friendly);
  }

  Future<void> _forceTearDownEngine() async {
    if (!_initialized) return;
    if (_engine.isListening) {
      try {
        await _engine.stop().timeout(const Duration(milliseconds: 800));
      } catch (_) {}
    }
    try {
      await _engine.cancel().timeout(const Duration(milliseconds: 800));
    } catch (_) {}
  }

  @override
  Future<String?> startTurkishOnDeviceListening({
    required void Function(String recognizedText) onTranscript,
    required void Function(String statusMessage) onStatus,
    void Function(VoiceInputPhase phase, String message)? onPhaseChanged,
    void Function(double normalizedLevel)? onSoundLevel,
  }) async {
    if (_sessionActive || _engine.isListening) {
      await stopListening();
    }

    final mySession = ++_sessionId;
    _sessionActive = true;
    _sessionRecognizedAny = false;
    _activeOnTranscript = onTranscript;
    _activeOnStatus = onStatus;
    _activeOnPhaseChanged = onPhaseChanged;
    _activeOnSoundLevel = onSoundLevel;

    final ok = await initialize();
    if (mySession != _sessionId) {
      await _forceTearDownEngine();
      return null;
    }
    if (!ok) {
      _clearActiveCallbacks();
      const err =
          'Bu cihazda çevrimdışı sesle yazma başlatılamadı veya mikrofon izni verilmedi.';
      onPhaseChanged?.call(VoiceInputPhase.error, err);
      return err;
    }

    var localeId = 'tr_TR';
    try {
      final locales = await _engine.locales();
      for (final loc in locales) {
        if (loc.localeId.toLowerCase().startsWith('tr')) {
          localeId = loc.localeId;
          break;
        }
      }
    } catch (_) {
      localeId = 'tr_TR';
    }

    if (mySession != _sessionId) {
      await _forceTearDownEngine();
      return null;
    }

    try {
      await _engine.listen(
        listenOptions: SpeechListenOptions(
          onDevice: true,
          listenMode: ListenMode.dictation,
          partialResults: true,
          cancelOnError: true,
          localeId: localeId,
          listenFor: const Duration(seconds: 60),
          pauseFor: const Duration(seconds: 8),
        ),
        onSoundLevelChange: (level) {
          if (mySession != _sessionId || !_sessionActive) return;
          _activeOnSoundLevel?.call(normalizeSoundLevel(level));
        },
        onResult: (result) {
          if (mySession != _sessionId) return;
          final words = result.recognizedWords.trim();
          if (words.isNotEmpty) {
            _sessionRecognizedAny = true;
            _activeOnTranscript?.call(words);
          }
          if (result.finalResult) {
            final onPhase = _activeOnPhaseChanged;
            final statusCb = _activeOnStatus;
            _clearActiveCallbacks();
            const msg = 'Sesli aktarım tamamlandı (yalnızca cihaz içi).';
            onPhase?.call(VoiceInputPhase.completed, msg);
            statusCb?.call(msg);
          }
        },
      );
      if (mySession != _sessionId) {
        await _forceTearDownEngine();
        return null;
      }
      if (_sessionActive) {
        const msg = 'Dinleniyor (yalnızca cihaz içi · buluta ses gitmez)...';
        _activeOnPhaseChanged?.call(VoiceInputPhase.listening, msg);
        _activeOnStatus?.call(msg);
      }
      return null;
    } catch (_) {
      _clearActiveCallbacks();
      // Work around speech_to_text-7.5.0 iOS Swift plugin missing `return` on onDeviceError
      // by briefly waiting and forcing cancel() to release AVAudioEngine / mic indicator.
      await Future<void>.delayed(const Duration(milliseconds: 120));
      await _forceTearDownEngine();
      const err =
          'Cihaz içi çevrimdışı Türkçe ses paketi bulunamadı; gizlilik gereği buluta ses gönderilmedi.';
      onPhaseChanged?.call(VoiceInputPhase.error, err);
      return err;
    }
  }

  @override
  Future<void> stopListening() async {
    _sessionId++;
    _clearActiveCallbacks();
    await _forceTearDownEngine();
  }
}
