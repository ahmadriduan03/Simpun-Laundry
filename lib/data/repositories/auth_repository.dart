import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter_laundry_offline_app/core/constants/app_constants.dart';
import 'package:flutter_laundry_offline_app/core/services/session_service.dart';
import 'package:flutter_laundry_offline_app/core/services/tracking_sync_service.dart';
import 'package:flutter_laundry_offline_app/core/utils/password_helper.dart';
import 'package:flutter_laundry_offline_app/data/database/database_helper.dart';
import 'package:flutter_laundry_offline_app/data/models/user.dart';

class AuthRepository {
  final DatabaseHelper _databaseHelper;
  SessionService? _sessionService;

  AuthRepository({DatabaseHelper? databaseHelper})
      : _databaseHelper = databaseHelper ?? DatabaseHelper.instance;

  Future<SessionService> get _session async {
    _sessionService ??= await SessionService.getInstance();
    return _sessionService!;
  }

  /// Batas salah password sebelum login dikunci sementara.
  static const int maxFailedAttempts = 5;
  static const Duration baseLockDuration = Duration(seconds: 30);
  static const Duration maxLockDuration = Duration(minutes: 15);
  static const String _keyFailPrefix = 'login_fail_';
  static const String _keyLockPrefix = 'login_lock_until_';

  /// Waktu sekarang (bisa diganti di test).
  static DateTime Function() clock = DateTime.now;

  /// Login with username and password
  /// Returns User if successful, throws exception if failed
  Future<User> login(String username, String password) async {
    final db = await _databaseHelper.database;
    final uname = username.toLowerCase().trim();
    final prefs = await SharedPreferences.getInstance();

    // Dikunci sementara setelah terlalu sering salah (cegah tebak password).
    final lockedUntilMs = prefs.getInt('$_keyLockPrefix$uname');
    if (lockedUntilMs != null) {
      final lockedUntil = DateTime.fromMillisecondsSinceEpoch(lockedUntilMs);
      final now = clock();
      if (now.isBefore(lockedUntil)) {
        final wait = lockedUntil.difference(now).inSeconds + 1;
        throw Exception(
            'Terlalu banyak percobaan salah. Coba lagi dalam $wait detik.');
      }
    }

    // Find user by username
    final result = await db.query(
      'users',
      where: 'username = ? AND is_active = 1',
      whereArgs: [uname],
    );

    final storedHash =
        result.isEmpty ? null : result.first['password_hash'] as String;

    // Pesan sama untuk username tidak ada / password salah
    // (tidak membocorkan username mana yang terdaftar).
    if (storedHash == null ||
        !PasswordHelper.verifyPassword(password, storedHash)) {
      final fails = (prefs.getInt('$_keyFailPrefix$uname') ?? 0) + 1;
      await prefs.setInt('$_keyFailPrefix$uname', fails);
      if (fails >= maxFailedAttempts) {
        final factor = 1 << (fails - maxFailedAttempts).clamp(0, 10);
        var lock = baseLockDuration * factor;
        if (lock > maxLockDuration) lock = maxLockDuration;
        await prefs.setInt(
          '$_keyLockPrefix$uname',
          clock().add(lock).millisecondsSinceEpoch,
        );
      }
      throw Exception('Username atau password salah');
    }

    await prefs.remove('$_keyFailPrefix$uname');
    await prefs.remove('$_keyLockPrefix$uname');

    final userMap = result.first;

    // Upgrade hash lama (SHA-256 sekali) ke PBKDF2 setelah login berhasil.
    if (PasswordHelper.needsRehash(storedHash)) {
      await db.update(
        'users',
        {'password_hash': PasswordHelper.hashPassword(password)},
        where: 'id = ?',
        whereArgs: [userMap['id']],
      );
    }

    final user = User.fromMap(userMap);

    // Save session
    final session = await _session;
    await session.saveSession(
      userId: user.id!,
      username: user.username,
      role: user.role.value,
      name: user.name,
    );

    return user;
  }

  /// True bila akun owner bawaan masih memakai password bawaan.
  /// Petunjuk password bawaan di layar login hanya tampil dalam kondisi ini.
  Future<bool> isDefaultOwnerPasswordActive() async {
    final db = await _databaseHelper.database;
    final result = await db.query(
      'users',
      columns: ['password_hash'],
      where: 'username = ? AND is_active = 1',
      whereArgs: [AppConstants.defaultOwnerUsername],
    );
    if (result.isEmpty) return false;
    return PasswordHelper.verifyPassword(
      AppConstants.defaultOwnerPassword,
      result.first['password_hash'] as String,
    );
  }

  /// Logout and clear session
  Future<void> logout() async {
    final session = await _session;
    await session.clearSession();
  }

  /// Check if user is logged in
  Future<bool> isLoggedIn() async {
    final session = await _session;
    return session.isLoggedIn();
  }

  /// Get current logged in user
  /// Returns null if not logged in
  Future<User?> getCurrentUser() async {
    final session = await _session;

    if (!session.isLoggedIn()) {
      return null;
    }

    final userId = session.getUserId();
    if (userId == null) {
      return null;
    }

    final db = await _databaseHelper.database;
    final result = await db.query(
      'users',
      where: 'id = ? AND is_active = 1',
      whereArgs: [userId],
    );

    if (result.isEmpty) {
      // Session exists but user not found/inactive, clear session
      await session.clearSession();
      return null;
    }

    return User.fromMap(result.first);
  }

  /// Change password for current user
  Future<void> changePassword({
    required int userId,
    required String currentPassword,
    required String newPassword,
  }) async {
    final db = await _databaseHelper.database;

    // Get current user
    final result = await db.query(
      'users',
      where: 'id = ?',
      whereArgs: [userId],
    );

    if (result.isEmpty) {
      throw Exception('User tidak ditemukan');
    }

    final storedHash = result.first['password_hash'] as String;

    // Verify current password
    if (!PasswordHelper.verifyPassword(currentPassword, storedHash)) {
      throw Exception('Password lama salah');
    }

    // Validate new password
    final validation = PasswordHelper.validatePassword(newPassword);
    if (validation != null) {
      throw Exception(validation);
    }

    // Hash new password
    final newHash = PasswordHelper.hashPassword(newPassword);

    // Update password (reset last_synced_at agar perubahan password kasir ikut tersinkron di Pro)
    await db.update(
      'users',
      {
        'password_hash': newHash,
        'updated_at': DateTime.now().toIso8601String(),
        'last_synced_at': null,
      },
      where: 'id = ?',
      whereArgs: [userId],
    );
    TrackingSyncService().triggerBackgroundSync();
  }
}
