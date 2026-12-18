import 'dart:io';

import 'package:http/http.dart' as http;

import 'chunked_pack_downloader.dart';

/// Production HTTP adapter for resumable `Range` + `If-Match` chunk downloads
/// from Cloudflare R2 Custom Domain CDN.
final class HttpRangeChunkClient implements RangeHttpClientPort {
  HttpRangeChunkClient({
    http.Client? client,
    this.requestTimeout = const Duration(seconds: 45),
  }) : _client = client ?? http.Client();

  final http.Client _client;
  final Duration requestTimeout;

  @override
  Future<RangeDownloadResponse> fetchChunk({
    required Uri url,
    required int startByte,
    String? ifMatchEtag,
  }) async {
    final headers = <String, String>{
      HttpHeaders.acceptEncodingHeader: 'identity',
    };
    if (startByte > 0) {
      headers[HttpHeaders.rangeHeader] = 'bytes=$startByte-';
    }
    if (ifMatchEtag != null && ifMatchEtag.trim().isNotEmpty) {
      headers[HttpHeaders.ifMatchHeader] = ifMatchEtag.trim();
    }

    final response = await _client
        .get(url, headers: headers)
        .timeout(requestTimeout);

    return RangeDownloadResponse(
      statusCode: response.statusCode,
      bytes: response.bodyBytes,
      etag: response.headers['etag'],
    );
  }

  void close() => _client.close();
}
