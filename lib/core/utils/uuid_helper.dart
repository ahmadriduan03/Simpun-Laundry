import 'dart:math';

/// Helper generator UUID v4 & tracking token acak tanpa dependensi eksternal.
class UuidHelper {
  UuidHelper._();

  static final Random _random = Random.secure();

  /// Menghasilkan UUID v4 standar (contoh: 550e8400-e29b-41d4-a716-446655440000).
  static String generateUuid() {
    final bytes = List<int>.generate(16, (_) => _random.nextInt(256));
    bytes[6] = (bytes[6] & 0x0f) | 0x40; // version 4
    bytes[8] = (bytes[8] & 0x3f) | 0x80; // variant 10

    String hex(int b) => b.toRadixString(16).padLeft(2, '0');
    final buffer = StringBuffer();
    for (var i = 0; i < 16; i++) {
      buffer.write(hex(bytes[i]));
      if (i == 3 || i == 5 || i == 7 || i == 9) buffer.write('-');
    }
    return buffer.toString();
  }

  /// Menghasilkan token tracking publik acak 20 karakter hex (aman untuk URL).
  static String generateTrackingToken() {
    final bytes = List<int>.generate(10, (_) => _random.nextInt(256));
    return bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  }
}
