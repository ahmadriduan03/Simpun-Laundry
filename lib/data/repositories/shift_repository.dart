import 'package:flutter_laundry_offline_app/core/services/session_service.dart';
import 'package:flutter_laundry_offline_app/core/services/tracking_sync_service.dart';
import 'package:flutter_laundry_offline_app/data/database/database_helper.dart';
import 'package:flutter_laundry_offline_app/data/models/cashier_shift.dart';
import 'package:flutter_laundry_offline_app/data/repositories/audit_repository.dart';

class ShiftRepository {
  final DatabaseHelper _databaseHelper;
  final AuditRepository _auditRepository;

  ShiftRepository({
    DatabaseHelper? databaseHelper,
    AuditRepository? auditRepository,
  })  : _databaseHelper = databaseHelper ?? DatabaseHelper.instance,
        _auditRepository = auditRepository ?? AuditRepository();

  Future<CashierShift?> getActiveShift() async {
    final db = await _databaseHelper.database;
    final result = await db.query(
      'cashier_shifts',
      where: 'status = ?',
      whereArgs: ['open'],
      orderBy: 'opened_at DESC',
      limit: 1,
    );
    if (result.isEmpty) return null;
    return CashierShift.fromMap(result.first);
  }

  Future<List<CashierShift>> getShiftHistory({int limit = 30}) async {
    final db = await _databaseHelper.database;
    final result = await db.query(
      'cashier_shifts',
      orderBy: 'opened_at DESC',
      limit: limit,
    );
    return result.map((map) => CashierShift.fromMap(map)).toList();
  }

  /// Sum cash payments received since [openedAt]
  Future<int> getCashPaymentsSince(DateTime openedAt) async {
    final db = await _databaseHelper.database;
    final result = await db.rawQuery(
      '''
      SELECT COALESCE(SUM(amount - COALESCE(change, 0)), 0) as total
      FROM payments
      WHERE payment_method = 'cash' AND payment_date >= ?
      ''',
      [openedAt.toIso8601String()],
    );
    return (result.first['total'] as int?) ?? 0;
  }

  Future<CashierShift> openShift({
    required int openingCash,
    String? notes,
  }) async {
    final active = await getActiveShift();
    if (active != null) {
      throw Exception('Masih ada shift yang aktif. Tutup shift dulu.');
    }
    if (openingCash < 0) {
      throw Exception('Kas awal tidak boleh minus');
    }

    final db = await _databaseHelper.database;
    final session = await SessionService.getInstance();
    final userId = session.getUserId();
    final username = session.getUsername() ?? 'kasir';
    final now = DateTime.now();

    final id = await db.insert('cashier_shifts', {
      'user_id': userId,
      'username': username,
      'opening_cash': openingCash,
      'expected_cash': openingCash,
      'status': 'open',
      'opened_at': now.toIso8601String(),
      'notes': notes?.trim(),
    });

    await _auditRepository.log(
      action: 'OPEN_SHIFT',
      entityType: 'shift',
      entityId: id.toString(),
      details: 'Buka shift oleh @$username dengan kas awal Rp $openingCash',
    );
    TrackingSyncService().triggerBackgroundSync();

    return CashierShift(
      id: id,
      userId: userId,
      username: username,
      openingCash: openingCash,
      expectedCash: openingCash,
      status: 'open',
      openedAt: now,
      notes: notes?.trim(),
    );
  }

  Future<CashierShift> closeShift({
    required int shiftId,
    required int closingCash,
    String? notes,
  }) async {
    final db = await _databaseHelper.database;
    final result = await db.query(
      'cashier_shifts',
      where: 'id = ?',
      whereArgs: [shiftId],
    );
    if (result.isEmpty) {
      throw Exception('Shift tidak ditemukan');
    }

    final shift = CashierShift.fromMap(result.first);
    if (!shift.isOpen) {
      throw Exception('Shift ini sudah ditutup sebelumnya');
    }
    if (closingCash < 0) {
      throw Exception('Uang fisik di laci tidak boleh negatif');
    }
    final cashSales = await getCashPaymentsSince(shift.openedAt);
    final expectedCash = shift.openingCash + cashSales;
    final difference = closingCash - expectedCash;
    final now = DateTime.now();

    await db.update(
      'cashier_shifts',
      {
        'expected_cash': expectedCash,
        'closing_cash': closingCash,
        'difference': difference,
        'status': 'closed',
        'closed_at': now.toIso8601String(),
        'notes': notes?.trim(),
        'last_synced_at': null,
      },
      where: 'id = ?',
      whereArgs: [shiftId],
    );

    await _auditRepository.log(
      action: 'CLOSE_SHIFT',
      entityType: 'shift',
      entityId: shiftId.toString(),
      details:
          'Tutup shift: harap Rp $expectedCash, fisik Rp $closingCash, selisih Rp $difference',
    );
    TrackingSyncService().triggerBackgroundSync();

    return CashierShift(
      id: shift.id,
      userId: shift.userId,
      username: shift.username,
      openingCash: shift.openingCash,
      expectedCash: expectedCash,
      closingCash: closingCash,
      difference: difference,
      status: 'closed',
      openedAt: shift.openedAt,
      closedAt: now,
      notes: notes?.trim(),
    );
  }
}
