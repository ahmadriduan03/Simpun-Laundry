import 'package:flutter/foundation.dart';
import 'package:flutter_laundry_offline_app/core/services/session_service.dart';
import 'package:flutter_laundry_offline_app/core/services/tracking_sync_service.dart';
import 'package:flutter_laundry_offline_app/core/utils/uuid_helper.dart';
import 'package:flutter_laundry_offline_app/data/database/database_helper.dart';
import 'package:flutter_laundry_offline_app/data/models/audit_log.dart';

class AuditRepository {
  final DatabaseHelper _databaseHelper;

  AuditRepository({DatabaseHelper? databaseHelper})
      : _databaseHelper = databaseHelper ?? DatabaseHelper.instance;

  /// Record an audit event safely (never crashes the caller on failure)
  Future<void> log({
    required String action,
    required String entityType,
    String? entityId,
    String? details,
  }) async {
    try {
      final db = await _databaseHelper.database;
      final session = await SessionService.getInstance();
      final userId = session.getUserId();
      final username = session.getUsername() ?? 'system';

      await db.insert('audit_logs', {
        'entity_uuid': UuidHelper.generateUuid(),
        'user_id': userId,
        'username': username,
        'action': action,
        'entity_type': entityType,
        'entity_id': entityId,
        'details': details,
        'created_at': DateTime.now().toIso8601String(),
      });
      TrackingSyncService().triggerBackgroundSync();
    } catch (e) {
      debugPrint('AuditRepository.log failed: $e');
    }
  }

  /// Get recent audit logs
  Future<List<AuditLog>> getLogs({
    int limit = 100,
    String? entityType,
  }) async {
    final db = await _databaseHelper.database;

    String? where;
    List<dynamic>? whereArgs;
    if (entityType != null && entityType.isNotEmpty) {
      where = 'entity_type = ?';
      whereArgs = [entityType];
    }

    final result = await db.query(
      'audit_logs',
      where: where,
      whereArgs: whereArgs,
      orderBy: 'created_at DESC',
      limit: limit,
    );

    return result.map((map) => AuditLog.fromMap(map)).toList();
  }
}
