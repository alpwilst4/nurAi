/// Incremental, escape-aware state machine that extracts the human-readable
/// `"reply"` string field from a streaming JSON response in real time.
///
/// Works regardless of JSON key ordering (whether `"reply"` appears first or after
/// `"detected_theme_codes"`), ignores optional markdown fences (````json`), decodes
/// JSON escapes (`\n`, `\"`, `\\`, `\uXXXX`, surrogate pairs) safely across arbitrary
/// chunk boundaries, and strips inline internal passage tags (e.g. `[TR-SOZLER-00001]`)
/// without flashing partial tag fragments on screen.
final class StreamingReplyExtractor {
  static final RegExp _completedCitationTag = RegExp(
    r'\s*\[(?:TR|AR|EN|SYN)-[A-Z0-9-]+\]',
  );
  static final RegExp _trailingIncompleteTag = RegExp(
    r'\s*\[[A-Z0-9-]{0,32}$',
  );
  static final RegExp _multiHorizontalSpace = RegExp(r'[ \t]{2,}');

  _ExtractPhase _phase = _ExtractPhase.seekingObjectStart;

  final StringBuffer _keyBuffer = StringBuffer();
  final StringBuffer _rawReplyBuffer = StringBuffer();
  final StringBuffer _unicodeHex = StringBuffer();

  bool _readingKeyEscaped = false;
  bool _replyEscaped = false;
  bool _readingUnicodeEscape = false;
  bool _unicodeForKey = false;
  int? _pendingHighSurrogate;

  // Nested value skipping state for non-"reply" top-level fields.
  bool _skipInString = false;
  bool _skipEscaped = false;
  int _skipNesting = 0;

  bool get isReplyStarted =>
      _phase == _ExtractPhase.readingReplyString ||
      _phase == _ExtractPhase.finishedReply;

  bool get isReplyFinished => _phase == _ExtractPhase.finishedReply;

  /// Feeds a newly arrived raw model token delta and returns the sanitized
  /// live preview string extracted so far (empty until `"reply"` content begins).
  String addChunk(String chunk) {
    if (chunk.isEmpty || _phase == _ExtractPhase.finishedReply) {
      return currentPreview;
    }

    for (var i = 0; i < chunk.length; i++) {
      final ch = chunk[i];
      if (_phase == _ExtractPhase.finishedReply) {
        break;
      }

      if (_readingUnicodeEscape) {
        _consumeUnicodeHexChar(ch);
        continue;
      }

      switch (_phase) {
        case _ExtractPhase.seekingObjectStart:
          if (ch == '{') {
            _phase = _ExtractPhase.expectKeyOrEnd;
          }
        case _ExtractPhase.expectKeyOrEnd:
          if (ch == '"') {
            _keyBuffer.clear();
            _readingKeyEscaped = false;
            _phase = _ExtractPhase.readingKey;
          } else if (ch == '}') {
            _phase = _ExtractPhase.finishedReply;
          }
        case _ExtractPhase.readingKey:
          _consumeKeyChar(ch);
        case _ExtractPhase.expectColon:
          if (ch == ':') {
            if (_keyBuffer.toString() == 'reply') {
              _phase = _ExtractPhase.expectReplyValue;
            } else {
              _skipInString = false;
              _skipEscaped = false;
              _skipNesting = 0;
              _phase = _ExtractPhase.skippingValue;
            }
          } else if (!_isWhitespace(ch)) {
            _phase = _ExtractPhase.expectKeyOrEnd;
          }
        case _ExtractPhase.expectReplyValue:
          if (_isWhitespace(ch)) {
            continue;
          }
          if (ch == '"') {
            _replyEscaped = false;
            _pendingHighSurrogate = null;
            _phase = _ExtractPhase.readingReplyString;
          } else {
            // Non-string value for "reply" (e.g. null); skip cleanly.
            _skipInString = false;
            _skipEscaped = false;
            _skipNesting = 0;
            _phase = _ExtractPhase.skippingValue;
            _consumeSkippedValueChar(ch);
          }
        case _ExtractPhase.readingReplyString:
          _consumeReplyChar(ch);
        case _ExtractPhase.skippingValue:
          _consumeSkippedValueChar(ch);
        case _ExtractPhase.finishedReply:
          break;
      }
    }

    return currentPreview;
  }

  /// Current sanitized human-readable reply text extracted so far.
  String get currentPreview {
    if (_rawReplyBuffer.isEmpty) return '';
    var text = _rawReplyBuffer.toString();
    text = text.replaceAll(_completedCitationTag, '');
    if (_phase != _ExtractPhase.finishedReply) {
      text = text.replaceFirst(_trailingIncompleteTag, '');
    }
    text = text.replaceAll(_multiHorizontalSpace, ' ');
    return text.trimLeft();
  }

  void _consumeKeyChar(String ch) {
    if (_readingKeyEscaped) {
      _readingKeyEscaped = false;
      if (ch == 'u') {
        _unicodeHex.clear();
        _readingUnicodeEscape = true;
        _unicodeForKey = true;
      } else {
        _keyBuffer.write(_decodeSimpleEscape(ch));
      }
      return;
    }
    if (ch == r'\') {
      _readingKeyEscaped = true;
    } else if (ch == '"') {
      _phase = _ExtractPhase.expectColon;
    } else {
      _keyBuffer.write(ch);
    }
  }

  void _consumeReplyChar(String ch) {
    if (_replyEscaped) {
      _replyEscaped = false;
      if (ch == 'u') {
        _unicodeHex.clear();
        _readingUnicodeEscape = true;
        _unicodeForKey = false;
      } else {
        _flushPendingHighSurrogate();
        _rawReplyBuffer.write(_decodeSimpleEscape(ch));
      }
      return;
    }
    if (ch == r'\') {
      _replyEscaped = true;
    } else if (ch == '"') {
      _flushPendingHighSurrogate();
      _phase = _ExtractPhase.finishedReply;
    } else {
      _flushPendingHighSurrogate();
      _rawReplyBuffer.write(ch);
    }
  }

  void _consumeUnicodeHexChar(String ch) {
    _unicodeHex.write(ch);
    if (_unicodeHex.length < 4) return;
    _readingUnicodeEscape = false;
    final codeUnit = int.tryParse(_unicodeHex.toString(), radix: 16);
    _unicodeHex.clear();
    if (codeUnit == null) return;

    if (_unicodeForKey) {
      _keyBuffer.writeCharCode(codeUnit);
      return;
    }

    // Handle UTF-16 surrogate pairs (e.g. emojis or supplementary characters).
    if (_pendingHighSurrogate != null) {
      final high = _pendingHighSurrogate!;
      _pendingHighSurrogate = null;
      if (codeUnit >= 0xDC00 && codeUnit <= 0xDFFF) {
        final rune = 0x10000 + ((high - 0xD800) << 10) + (codeUnit - 0xDC00);
        _rawReplyBuffer.write(String.fromCharCode(rune));
        return;
      }
      // Unpaired high surrogate followed by non-low unit: drop lone surrogate safely.
    }
    if (codeUnit >= 0xD800 && codeUnit <= 0xDBFF) {
      _pendingHighSurrogate = codeUnit;
      return;
    }
    _rawReplyBuffer.writeCharCode(codeUnit);
  }

  void _flushPendingHighSurrogate() {
    _pendingHighSurrogate = null;
  }

  void _consumeSkippedValueChar(String ch) {
    if (_skipInString) {
      if (_skipEscaped) {
        _skipEscaped = false;
      } else if (ch == r'\') {
        _skipEscaped = true;
      } else if (ch == '"') {
        _skipInString = false;
      }
      return;
    }
    if (ch == '"') {
      _skipInString = true;
    } else if (ch == '{' || ch == '[') {
      _skipNesting++;
    } else if (ch == '}' || ch == ']') {
      if (_skipNesting > 0) {
        _skipNesting--;
      } else if (ch == '}') {
        _phase = _ExtractPhase.finishedReply;
      }
    } else if (ch == ',' && _skipNesting == 0) {
      _phase = _ExtractPhase.expectKeyOrEnd;
    }
  }

  static String _decodeSimpleEscape(String ch) {
    return switch (ch) {
      'n' => '\n',
      'r' => '\r',
      't' => '\t',
      'b' => '\b',
      'f' => '\f',
      '"' => '"',
      r'\' => r'\',
      '/' => '/',
      _ => ch,
    };
  }

  static bool _isWhitespace(String ch) {
    return ch == ' ' || ch == '\n' || ch == '\r' || ch == '\t';
  }
}

enum _ExtractPhase {
  seekingObjectStart,
  expectKeyOrEnd,
  readingKey,
  expectColon,
  expectReplyValue,
  readingReplyString,
  skippingValue,
  finishedReply,
}
