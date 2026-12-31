import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';
import 'package:crypto/crypto.dart';

class PasswordHelper {
  /// Jumlah iterasi PBKDF2-HMAC-SHA256. Cukup berat untuk memperlambat
  /// tebakan dari file database yang tercuri, tetap cepat di HP (< 0,2 dtk).
  static const int iterations = 20000;
  static const String _scheme = 'pbkdf2';

  static final Random _random = Random.secure();

  /// Generate a random salt (hex, 16 byte)
  static String generateSalt() {
    final bytes = List<int>.generate(16, (_) => _random.nextInt(256));
    return bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  }

  /// Hash password.
  /// Returns: "pbkdf2$iterasi$salt$hash"
  static String hashPassword(String password) {
    final salt = generateSalt();
    final hash = _pbkdf2(password, salt, iterations);
    return '$_scheme\$$iterations\$$salt\$$hash';
  }

  /// Verify password against stored hash.
  /// Mendukung format baru (pbkdf2) dan format lama "salt:sha256(salt+password)".
  static bool verifyPassword(String password, String storedHash) {
    try {
      if (storedHash.startsWith('$_scheme\$')) {
        final parts = storedHash.split('\$');
        if (parts.length != 4) return false;
        final iter = int.parse(parts[1]);
        final computed = _pbkdf2(password, parts[2], iter);
        return _constantTimeEquals(computed, parts[3]);
      }

      // Format lama (versi kelas): "salt:hash" dengan satu kali SHA-256.
      final parts = storedHash.split(':');
      if (parts.length != 2) return false;

      final salt = parts[0];
      final hash = parts[1];

      final saltedPassword = '$salt$password';
      final computedHash = sha256.convert(utf8.encode(saltedPassword)).toString();

      return _constantTimeEquals(computedHash, hash);
    } catch (e) {
      return false;
    }
  }

  /// True bila hash memakai format lama/iterasi lebih rendah dan perlu
  /// di-hash ulang setelah login berhasil.
  static bool needsRehash(String storedHash) {
    if (!storedHash.startsWith('$_scheme\$')) return true;
    final parts = storedHash.split('\$');
    return parts.length != 4 || (int.tryParse(parts[1]) ?? 0) < iterations;
  }

  static String _pbkdf2(String password, String salt, int iter) {
    final hmac = Hmac(sha256, utf8.encode(password));
    final saltBytes = utf8.encode(salt);
    // Satu blok (32 byte) cukup untuk SHA-256.
    final block = Uint8List.fromList([...saltBytes, 0, 0, 0, 1]);
    var u = hmac.convert(block).bytes;
    final result = Uint8List.fromList(u);
    for (var i = 1; i < iter; i++) {
      u = hmac.convert(u).bytes;
      for (var j = 0; j < result.length; j++) {
        result[j] ^= u[j];
      }
    }
    return result.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  }

  static bool _constantTimeEquals(String a, String b) {
    if (a.length != b.length) return false;
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      diff |= a.codeUnitAt(i) ^ b.codeUnitAt(i);
    }
    return diff == 0;
  }

  /// Validate password strength
  /// Returns null if valid, error message if invalid
  static String? validatePassword(String password) {
    if (password.isEmpty) {
      return 'Password tidak boleh kosong';
    }
    if (password.length < 6) {
      return 'Password minimal 6 karakter';
    }
    if (password.length > 128) {
      return 'Password maksimal 128 karakter';
    }
    return null;
  }

  /// Validate username
  /// Returns null if valid, error message if invalid
  static String? validateUsername(String username) {
    if (username.isEmpty) {
      return 'Username tidak boleh kosong';
    }
    if (username.length < 3) {
      return 'Username minimal 3 karakter';
    }
    if (username.length > 20) {
      return 'Username maksimal 20 karakter';
    }
    if (!RegExp(r'^[a-zA-Z0-9_]+$').hasMatch(username)) {
      return 'Username hanya boleh huruf, angka, dan underscore';
    }
    return null;
  }
}
