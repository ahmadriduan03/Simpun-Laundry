import 'package:flutter_laundry_offline_app/core/services/tracking_sync_service.dart';
import 'package:flutter_laundry_offline_app/core/utils/password_helper.dart';
import 'package:flutter_laundry_offline_app/data/database/database_helper.dart';
import 'package:flutter_laundry_offline_app/data/models/user.dart';
import 'package:flutter_laundry_offline_app/data/repositories/audit_repository.dart';

class UserRepository {
  final DatabaseHelper _databaseHelper;
  final AuditRepository _auditRepository;

  UserRepository({
    DatabaseHelper? databaseHelper,
    AuditRepository? auditRepository,
  })  : _databaseHelper = databaseHelper ?? DatabaseHelper.instance,
        _auditRepository = auditRepository ?? AuditRepository();

  /// Get all users (for owner management)
  Future<List<User>> getAllUsers() async {
    final db = await _databaseHelper.database;
    final result = await db.query(
      'users',
      orderBy: 'role ASC, name ASC',
    );
    return result.map((map) => User.fromMap(map)).toList();
  }

  /// Get all active users
  Future<List<User>> getActiveUsers() async {
    final db = await _databaseHelper.database;
    final result = await db.query(
      'users',
      where: 'is_active = 1',
      orderBy: 'role ASC, name ASC',
    );
    return result.map((map) => User.fromMap(map)).toList();
  }

  /// Get user by ID
  Future<User?> getUserById(int id) async {
    final db = await _databaseHelper.database;
    final result = await db.query(
      'users',
      where: 'id = ?',
      whereArgs: [id],
    );
    if (result.isEmpty) return null;
    return User.fromMap(result.first);
  }

  /// Get user by username
  Future<User?> getUserByUsername(String username) async {
    final db = await _databaseHelper.database;
    final result = await db.query(
      'users',
      where: 'username = ?',
      whereArgs: [username.toLowerCase().trim()],
    );
    if (result.isEmpty) return null;
    return User.fromMap(result.first);
  }

  /// Create new user
  Future<User> createUser({
    required String username,
    required String password,
    required String name,
    required UserRole role,
    int commissionRate = 0,
    String? commissionType,
  }) async {
    final db = await _databaseHelper.database;

    // Validate username
    final usernameValidation = PasswordHelper.validateUsername(username);
    if (usernameValidation != null) {
      throw Exception(usernameValidation);
    }

    // Check username uniqueness
    final existing = await getUserByUsername(username);
    if (existing != null) {
      throw Exception('Username sudah digunakan');
    }

    // Validate password
    final passwordValidation = PasswordHelper.validatePassword(password);
    if (passwordValidation != null) {
      throw Exception(passwordValidation);
    }

    final safeRate = commissionRate < 0 ? 0 : commissionRate;
    final safeType = (commissionType == 'per_kg' || commissionType == 'per_order')
        ? commissionType!
        : role.defaultCommissionType;

    // Hash password
    final passwordHash = PasswordHelper.hashPassword(password);

    // Create user
    final now = DateTime.now().toIso8601String();
    final id = await db.insert('users', {
      'username': username.toLowerCase().trim(),
      'password_hash': passwordHash,
      'name': name.trim(),
      'role': role.value,
      'commission_rate': safeRate,
      'commission_type': safeType,
      'is_active': 1,
      'created_at': now,
      'updated_at': now,
    });

    await _auditRepository.log(
      action: 'CREATE_USER',
      entityType: 'user',
      entityId: id.toString(),
      details: 'Buat akun @${username.toLowerCase().trim()} (${role.value})',
    );
    TrackingSyncService().triggerBackgroundSync();

    return User(
      id: id,
      username: username.toLowerCase().trim(),
      passwordHash: passwordHash,
      name: name.trim(),
      role: role,
      commissionRate: safeRate,
      commissionType: safeType,
      isActive: true,
      createdAt: DateTime.now(),
      updatedAt: DateTime.now(),
    );
  }

  /// Update user info (not password)
  Future<User> updateUser({
    required int id,
    required String name,
    required UserRole role,
    int? commissionRate,
    String? commissionType,
  }) async {
    final db = await _databaseHelper.database;

    // Check user exists
    final existing = await getUserById(id);
    if (existing == null) {
      throw Exception('User tidak ditemukan');
    }

    // Jangan sampai tidak ada owner aktif (aplikasi terkunci).
    if (existing.role == UserRole.owner &&
        role != UserRole.owner &&
        existing.isActive) {
      await _ensureAnotherActiveOwner(id);
    }

    final safeRate = (commissionRate ?? existing.commissionRate) < 0
        ? 0
        : (commissionRate ?? existing.commissionRate);
    final rawType = commissionType ?? existing.commissionType;
    final safeType = (rawType == 'per_kg' || rawType == 'per_order')
        ? rawType
        : role.defaultCommissionType;

    // Update user
    final now = DateTime.now().toIso8601String();
    await db.update(
      'users',
      {
        'name': name.trim(),
        'role': role.value,
        'commission_rate': safeRate,
        'commission_type': safeType,
        'updated_at': now,
        'last_synced_at': null,
      },
      where: 'id = ?',
      whereArgs: [id],
    );
    TrackingSyncService().triggerBackgroundSync();

    return existing.copyWith(
      name: name.trim(),
      role: role,
      commissionRate: safeRate,
      commissionType: safeType,
      updatedAt: DateTime.now(),
    );
  }

  /// Reset user password (owner only)
  Future<void> resetPassword({
    required int userId,
    required String newPassword,
  }) async {
    final db = await _databaseHelper.database;

    // Check user exists
    final existing = await getUserById(userId);
    if (existing == null) {
      throw Exception('User tidak ditemukan');
    }

    // Validate password
    final validation = PasswordHelper.validatePassword(newPassword);
    if (validation != null) {
      throw Exception(validation);
    }

    // Hash new password
    final newHash = PasswordHelper.hashPassword(newPassword);

    // Update password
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

    await _auditRepository.log(
      action: 'RESET_PASSWORD',
      entityType: 'user',
      entityId: userId.toString(),
      details: 'Reset password untuk @${existing.username}',
    );
    TrackingSyncService().triggerBackgroundSync();
  }

  /// Lempar Exception bila [userId] adalah satu-satunya owner aktif.
  Future<void> _ensureAnotherActiveOwner(int userId) async {
    final db = await _databaseHelper.database;
    final others = await db.rawQuery(
      "SELECT COUNT(*) as count FROM users WHERE role = 'owner' AND is_active = 1 AND id != ?",
      [userId],
    );
    if ((others.first['count'] as int) == 0) {
      throw Exception(
          'Minimal harus ada satu owner aktif. Tambahkan owner lain dulu.');
    }
  }

  /// Soft delete user (set is_active = 0)
  Future<void> deactivateUser(int id) async {
    final db = await _databaseHelper.database;

    final user = await getUserById(id);
    if (user != null && user.role == UserRole.owner && user.isActive) {
      await _ensureAnotherActiveOwner(id);
    }

    await db.update(
      'users',
      {
        'is_active': 0,
        'updated_at': DateTime.now().toIso8601String(),
        'last_synced_at': null,
      },
      where: 'id = ?',
      whereArgs: [id],
    );

    await _auditRepository.log(
      action: 'DEACTIVATE_USER',
      entityType: 'user',
      entityId: id.toString(),
      details: 'User ID #$id dinonaktifkan',
    );
    TrackingSyncService().triggerBackgroundSync();
  }

  /// Activate user
  Future<void> activateUser(int id) async {
    final db = await _databaseHelper.database;

    await db.update(
      'users',
      {
        'is_active': 1,
        'updated_at': DateTime.now().toIso8601String(),
        'last_synced_at': null,
      },
      where: 'id = ?',
      whereArgs: [id],
    );

    await _auditRepository.log(
      action: 'ACTIVATE_USER',
      entityType: 'user',
      entityId: id.toString(),
      details: 'User ID #$id diaktifkan kembali',
    );
    TrackingSyncService().triggerBackgroundSync();
  }

  /// Toggle user active status
  Future<bool> toggleUserStatus(int id) async {
    final user = await getUserById(id);
    if (user == null) {
      throw Exception('User tidak ditemukan');
    }

    if (user.isActive) {
      await deactivateUser(id);
      return false;
    } else {
      await activateUser(id);
      return true;
    }
  }

  /// Get user count by role
  Future<Map<UserRole, int>> getUserCountByRole() async {
    final db = await _databaseHelper.database;

    final ownerCount = await db.rawQuery(
      "SELECT COUNT(*) as count FROM users WHERE role = 'owner' AND is_active = 1",
    );
    final kasirCount = await db.rawQuery(
      "SELECT COUNT(*) as count FROM users WHERE role = 'kasir' AND is_active = 1",
    );

    return {
      UserRole.owner: ownerCount.first['count'] as int,
      UserRole.kasir: kasirCount.first['count'] as int,
    };
  }
}
