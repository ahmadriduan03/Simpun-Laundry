import 'package:flutter_laundry_offline_app/core/services/session_service.dart';
import 'package:flutter_laundry_offline_app/core/services/tracking_sync_service.dart';
import 'package:flutter_laundry_offline_app/core/utils/uuid_helper.dart';
import 'package:flutter_laundry_offline_app/data/database/database_helper.dart';
import 'package:flutter_laundry_offline_app/data/models/deposit_transaction.dart';
import 'package:flutter_laundry_offline_app/data/repositories/audit_repository.dart';

class DepositRepository {
  final DatabaseHelper _databaseHelper;
  final AuditRepository _auditRepository;

  DepositRepository({
    DatabaseHelper? databaseHelper,
    AuditRepository? auditRepository,
  })  : _databaseHelper = databaseHelper ?? DatabaseHelper.instance,
        _auditRepository = auditRepository ?? AuditRepository();

  Future<List<DepositTransaction>> getTransactionsByCustomer(
    int customerId, {
    int limit = 50,
  }) async {
    final db = await _databaseHelper.database;
    final result = await db.query(
      'deposit_transactions',
      where: 'customer_id = ?',
      whereArgs: [customerId],
      orderBy: 'created_at DESC',
      limit: limit,
    );
    return result.map((map) => DepositTransaction.fromMap(map)).toList();
  }

  /// Top-up or deduct customer deposit balance (IDR) atomically
  Future<void> adjustBalance({
    required int customerId,
    required int amount,
    required bool isTopUp,
    int? orderId,
    String? notes,
  }) async {
    if (amount <= 0) {
      throw Exception('Nominal saldo harus lebih dari 0');
    }

    final db = await _databaseHelper.database;
    final session = await SessionService.getInstance();
    final userId = session.getUserId();
    final now = DateTime.now().toIso8601String();

    await db.transaction((txn) async {
      final result = await txn.query(
        'customers',
        columns: ['deposit_balance', 'name'],
        where: 'id = ?',
        whereArgs: [customerId],
      );
      if (result.isEmpty) {
        throw Exception('Pelanggan tidak ditemukan');
      }

      final current = (result.first['deposit_balance'] as int?) ?? 0;
      if (!isTopUp && current < amount) {
        throw Exception('Saldo deposit pelanggan tidak mencukupi (Rp $current)');
      }

      final nextBalance = isTopUp ? current + amount : current - amount;
      await txn.update(
        'customers',
        {
          'deposit_balance': nextBalance,
          'updated_at': now,
          'last_synced_at': null,
        },
        where: 'id = ?',
        whereArgs: [customerId],
      );

      await txn.insert('deposit_transactions', {
        'entity_uuid': UuidHelper.generateUuid(),
        'customer_id': customerId,
        'type': isTopUp ? 'topup' : 'usage',
        'amount': amount,
        'quota_kg': 0,
        'order_id': orderId,
        'notes': notes?.trim(),
        'created_by': userId,
        'created_at': now,
      });
    });

    await _auditRepository.log(
      action: isTopUp ? 'DEPOSIT_TOPUP' : 'DEPOSIT_USAGE',
      entityType: 'customer',
      entityId: customerId.toString(),
      details:
          '${isTopUp ? 'Top-up' : 'Pakai'} saldo Rp $amount${notes != null ? ' ($notes)' : ''}',
    );
    TrackingSyncService().triggerBackgroundSync();
  }

  /// Top-up or deduct customer prepaid quota (kg) atomically
  Future<void> adjustQuota({
    required int customerId,
    required double quotaKg,
    required bool isTopUp,
    int? orderId,
    String? notes,
  }) async {
    if (quotaKg <= 0) {
      throw Exception('Jumlah kuota (kg) harus lebih dari 0');
    }

    final db = await _databaseHelper.database;
    final session = await SessionService.getInstance();
    final userId = session.getUserId();
    final now = DateTime.now().toIso8601String();

    await db.transaction((txn) async {
      final result = await txn.query(
        'customers',
        columns: ['quota_kg'],
        where: 'id = ?',
        whereArgs: [customerId],
      );
      if (result.isEmpty) {
        throw Exception('Pelanggan tidak ditemukan');
      }

      final current = (result.first['quota_kg'] as num?)?.toDouble() ?? 0;
      if (!isTopUp && current < quotaKg) {
        throw Exception(
          'Kuota pelanggan tidak mencukupi (${current.toStringAsFixed(1)} kg)',
        );
      }

      final nextQuota = isTopUp ? current + quotaKg : current - quotaKg;
      await txn.update(
        'customers',
        {
          'quota_kg': nextQuota,
          'updated_at': now,
          'last_synced_at': null,
        },
        where: 'id = ?',
        whereArgs: [customerId],
      );

      await txn.insert('deposit_transactions', {
        'entity_uuid': UuidHelper.generateUuid(),
        'customer_id': customerId,
        'type': isTopUp ? 'quota_topup' : 'quota_usage',
        'amount': 0,
        'quota_kg': quotaKg,
        'order_id': orderId,
        'notes': notes?.trim(),
        'created_by': userId,
        'created_at': now,
      });
    });

    await _auditRepository.log(
      action: isTopUp ? 'QUOTA_TOPUP' : 'QUOTA_USAGE',
      entityType: 'customer',
      entityId: customerId.toString(),
      details: '${isTopUp ? 'Top-up' : 'Pakai'} kuota $quotaKg kg',
    );
  }

  /// Update customer loyalty points & care preferences
  Future<void> updateLoyaltyAndPreferences({
    required int customerId,
    required int loyaltyPoints,
    String? preferences,
  }) async {
    final db = await _databaseHelper.database;
    await db.update(
      'customers',
      {
        'loyalty_points': loyaltyPoints < 0 ? 0 : loyaltyPoints,
        'preferences': preferences?.trim(),
        'updated_at': DateTime.now().toIso8601String(),
        'last_synced_at': null,
      },
      where: 'id = ?',
      whereArgs: [customerId],
    );
    TrackingSyncService().triggerBackgroundSync();
  }
}
