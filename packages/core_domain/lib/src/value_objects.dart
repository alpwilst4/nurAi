/// Immutable identifier for a canonical passage across updates.
final class PassageId {
  PassageId(this.value) {
    if (value.trim().isEmpty) {
      throw ArgumentError.value(value, 'value', 'PassageId cannot be empty');
    }
  }

  final String value;

  @override
  bool operator ==(Object other) =>
      identical(this, other) || (other is PassageId && other.value == value);

  @override
  int get hashCode => value.hashCode;

  @override
  String toString() => value;
}

/// Validated lowercase 64-char hex SHA-256 digest.
final class Sha256Hex {
  Sha256Hex(String raw) : value = raw.toLowerCase().trim() {
    if (!RegExp(r'^[a-f0-9]{64}$').hasMatch(value)) {
      throw ArgumentError.value(raw, 'raw', 'Invalid SHA-256 hex digest');
    }
  }

  final String value;

  @override
  bool operator ==(Object other) =>
      identical(this, other) || (other is Sha256Hex && other.value == value);

  @override
  int get hashCode => value.hashCode;

  @override
  String toString() => value;
}
