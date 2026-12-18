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

  @override
  bool get isListening => _engine.isListening;

  @override
  Future<bool> initialize() async {
    if (_initialized) return true;
    try {
      _initialized = await _engine.initialize();
      return _initialized;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<String?> startTurkishOnDeviceListening({
    required void Function(String recognizedText) onTranscript,
    required void Function(String statusMessage) onStatus,
  }) async {
    final ok = await initialize();
    if (!ok) {
      return 'Bu cihazda çevrimdışı sesle yazma başlatılamadı veya mikrofon izni verilmedi.';
    }

    final locales = await _engine.locales();
    var localeId = 'tr_TR';
    for (final loc in locales) {
      if (loc.localeId.toLowerCase().startsWith('tr')) {
        localeId = loc.localeId;
        break;
      }
    }

    try {
      await _engine.listen(
        listenOptions: SpeechListenOptions(
          onDevice: true,
          listenMode: ListenMode.dictation,
          partialResults: true,
          cancelOnError: true,
          localeId: localeId,
        ),
        onResult: (result) {
          if (result.recognizedWords.trim().isNotEmpty) {
            onTranscript(result.recognizedWords.trim());
          }
          if (result.finalResult) {
            onStatus('Sesli aktarım tamamlandı (yalnızca cihaz içi).');
          }
        },
      );
      onStatus('Dinleniyor (yalnızca cihaz içi · buluta ses gitmez)...');
      return null;
    } catch (_) {
      return 'Cihaz içi çevrimdışı Türkçe ses paketi bulunamadı; gizlilik gereği buluta ses gönderilmedi.';
    }
  }

  @override
  Future<void> stopListening() async {
    if (_engine.isListening) {
      await _engine.stop();
    }
  }
}
