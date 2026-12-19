import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

/// Streams UTF-8 lines incrementally from an [http.ByteStream] with a hard total
/// deadline. Cancels the underlying subscription and timer cleanly upon completion,
/// error, or timeout so no open sockets or pending timers leak.
Future<void> readStreamLines({
  required http.ByteStream byteStream,
  required Duration timeout,
  required void Function(String line) onLine,
}) {
  final completer = Completer<void>();
  late final StreamSubscription<String> sub;
  final timer = Timer(timeout, () {
    if (!completer.isCompleted) {
      sub.cancel();
      completer.completeError(
        TimeoutException('Akış zaman aşımına uğradı.', timeout),
      );
    }
  });

  sub = byteStream
      .transform(const Utf8Decoder(allowMalformed: true))
      .transform(const LineSplitter())
      .listen(
        (line) {
          if (!completer.isCompleted) {
            onLine(line);
          }
        },
        onError: (Object error, StackTrace stackTrace) {
          timer.cancel();
          if (!completer.isCompleted) {
            completer.completeError(error, stackTrace);
          }
        },
        onDone: () {
          timer.cancel();
          if (!completer.isCompleted) {
            completer.complete();
          }
        },
        cancelOnError: true,
      );

  return completer.future;
}

/// Collects all bytes of an [http.StreamedResponse] within [timeout].
Future<List<int>> collectStreamBytes(
  http.StreamedResponse response, {
  required Duration timeout,
}) {
  return response.stream.toBytes().timeout(timeout);
}
