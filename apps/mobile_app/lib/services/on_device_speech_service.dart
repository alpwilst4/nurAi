import 'dart:async';

import 'package:speech_to_text/speech_recognition_error.dart';
import 'package:speech_to_text/speech_to_text.dart';

/// DIP port for strictly on-device speech-to-text dictation on GuidancePage.
/// Personal narratives MUST NEVER be streamed to cloud speech servers.
abstract interface class OnDeviceSpeechInputPort {
  bool get isListening;

  Future<bool> initialize();

  Future<String?> startTurkishOnDeviceListening({
    required void Function(String recognizedText) onTranscript,
    required void Function(String statusMessage) onStatus,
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
  void Function(String recognizedText)? _activeOnTranscript;
  void Function(String statusMessage)? _activeOnStatus;

  @override
  bool get isListening => _sessionActive || _engine.isListening;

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

  void _handleEngineStatus(String status) {
    if (status == SpeechToText.listeningStatus) {
      if (_activeOnStatus != null) {
        _sessionActive = true;
        _activeOnStatus?.call(
          'Dinleniyor (yalnızca cihaz içi · buluta ses gitmez)...',
        );
      }
      return;
    }

    if (status == SpeechToText.notListeningStatus ||
        status == SpeechToText.doneStatus) {
      final wasActive = _sessionActive;
      final onStatus = _activeOnStatus;
      _sessionActive = false;
      _activeOnTranscript = null;
      _activeOnStatus = null;
      if (wasActive) {
        onStatus?.call('Sesli dinleme kapatıldı.');
      }
    }
  }

  void _handleEngineError(SpeechRecognitionError error) {
    final onStatus = _activeOnStatus;
    _sessionId++;
    _sessionActive = false;
    _activeOnTranscript = null;
    _activeOnStatus = null;
    unawaited(_forceTearDownEngine());

    final msg = error.errorMsg.toLowerCase();
    String friendly;
    if (msg.contains('no_match') || msg.contains('speech_timeout')) {
      friendly = 'Ses algılanmadı, sesli yazma kapatıldı.';
    } else if (msg.contains('permission') || msg.contains('denied')) {
      friendly = 'Mikrofon veya konuşma tanıma izni verilmedi.';
    } else if (msg.contains('ondevice') ||
        msg.contains('on_device') ||
        msg.contains('not_supported')) {
      friendly =
          'Cihaz içi çevrimdışı Türkçe ses paketi bulunamadı; gizlilik gereği buluta ses gönderilmedi.';
    } else {
      friendly = 'Sesli yazma durduruldu.';
    }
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
  }) async {
    if (_sessionActive || _engine.isListening) {
      await stopListening();
    }

    final mySession = ++_sessionId;
    _sessionActive = true;
    _activeOnTranscript = onTranscript;
    _activeOnStatus = onStatus;

    final ok = await initialize();
    if (mySession != _sessionId) {
      await _forceTearDownEngine();
      return null;
    }
    if (!ok) {
      _sessionActive = false;
      _activeOnTranscript = null;
      _activeOnStatus = null;
      return 'Bu cihazda çevrimdışı sesle yazma başlatılamadı veya mikrofon izni verilmedi.';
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
          pauseFor: const Duration(seconds: 4),
        ),
        onResult: (result) {
          if (mySession != _sessionId) return;
          final words = result.recognizedWords.trim();
          if (words.isNotEmpty) {
            _activeOnTranscript?.call(words);
          }
          if (result.finalResult) {
            final statusCb = _activeOnStatus;
            _sessionActive = false;
            _activeOnTranscript = null;
            _activeOnStatus = null;
            statusCb?.call('Sesli aktarım tamamlandı (yalnızca cihaz içi).');
          }
        },
      );
      if (mySession != _sessionId) {
        await _forceTearDownEngine();
        return null;
      }
      if (_sessionActive) {
        _activeOnStatus?.call(
          'Dinleniyor (yalnızca cihaz içi · buluta ses gitmez)...',
        );
      }
      return null;
    } catch (_) {
      _sessionActive = false;
      _activeOnTranscript = null;
      _activeOnStatus = null;
      // Work around speech_to_text-7.5.0 iOS Swift plugin missing `return` on onDeviceError
      // by briefly waiting and forcing cancel() to release AVAudioEngine / mic indicator.
      await Future<void>.delayed(const Duration(milliseconds: 120));
      await _forceTearDownEngine();
      return 'Cihaz içi çevrimdışı Türkçe ses paketi bulunamadı; gizlilik gereği buluta ses gönderilmedi.';
    }
  }

  @override
  Future<void> stopListening() async {
    _sessionId++;
    _sessionActive = false;
    _activeOnTranscript = null;
    _activeOnStatus = null;
    await _forceTearDownEngine();
  }
}
