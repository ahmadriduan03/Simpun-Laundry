import 'package:flutter_laundry_offline_app/core/services/session_service.dart';
import 'package:flutter_laundry_offline_app/core/services/tracking_sync_service.dart';
import 'package:flutter_laundry_offline_app/core/utils/date_formatter.dart';
import 'package:flutter_laundry_offline_app/core/utils/uuid_helper.dart';
import 'package:flutter_laundry_offline_app/data/database/database_helper.dart';
import 'package:flutter_laundry_offline_app/data/models/expense.dart';
import 'package:flutter_laundry_offline_app/data/repositories/audit_repository.dart';

class ExpenseRepository {
  final DatabaseHelper _databaseHelper;
  final AuditRepository _auditRepository;

  ExpenseRepository({
    DatabaseHelper? databaseHelper,
    AuditRepository? auditRepository,
  })  : _databaseHelper = databaseHelper ?? DatabaseHelper.instance,
        _auditRepository = auditRepository ?? AuditRepository();

  Future<List<Expense>> getExpensesByDateRange(
    DateTime start,
    DateTime end,
  ) async {
    final db = await _databaseHelper.database;
    final range = DateFormatter.dayRangeArgs(start, end);

    final result = await db.query(
      'expenses',
      where: 'expense_date >= ? AND expense_date < ? AND deleted_at IS NULL',
      whereArgs: range,
      orderBy: 'expense_date DESC, id DESC',
    );

    return result.map((map) => Expense.fromMap(map)).toList();
  }

  Future<int> getTotalExpensesByDateRange(
    DateTime start,
    DateTime end,
  ) async {
    final db = await _databaseHelper.database;
    final range = DateFormatter.dayRangeArgs(start, end);

    final result = await db.rawQuery(
      'SELECT COALESCE(SUM(amount), 0) as total FROM expenses WHERE expense_date >= ? AND expense_date < ? AND deleted_at IS NULL',
      range,
    );

    return (result.first['total'] as int?) ?? 0;
  }

  Future<Map<String, int>> getExpensesByCategory(
    DateTime start,
    DateTime end,
  ) async {
    final db = await _databaseHelper.database;
    final range = DateFormatter.dayRangeArgs(start, end);

    final result = await db.rawQuery(
      'SELECT category, COALESCE(SUM(amount), 0) as total FROM expenses WHERE expense_date >= ? AND expense_date < ? AND deleted_at IS NULL GROUP BY category',
      range,
    );

    final map = <String, int>{};
    for (final row in result) {
      map[row['category'] as String] = (row['total'] as int?) ?? 0;
    }
    return map;
  }

  Future<Expense> addExpense({
    required String category,
    required String description,
    required int amount,
    required DateTime expenseDate,
    String? notes,
  }) async {
    if (description.trim().isEmpty) {
      throw Exception('Deskripsi pengeluaran tidak boleh kosong');
    }
    if (amount <= 0) {
      throw Exception('Nominal pengeluaran harus lebih dari 0');
    }

    final db = await _databaseHelper.database;
    final session = await SessionService.getInstance();
    final userId = session.getUserId();
    final now = DateTime.now();

    final id = await db.insert('expenses', {
      'entity_uuid': UuidHelper.generateUuid(),
      'category': category,
      'description': description.trim(),
      'amount': amount,
      'expense_date': expenseDate.toIso8601String(),
      'notes': notes?.trim(),
      'created_by': userId,
      'created_at': now.toIso8601String(),
    });

    await _auditRepository.log(
      action: 'CREATE_EXPENSE',
      entityType: 'expense',
      entityId: id.toString(),
      details: '$category - ${description.trim()} (Rp $amount)',
    );
    TrackingSyncService().triggerBackgroundSync();

    return Expense(
      id: id,
      category: category,
      description: description.trim(),
      amount: amount,
      expenseDate: expenseDate,
      notes: notes?.trim(),
      createdBy: userId,
      createdAt: now,
    );
  }

  Future<void> deleteExpense(int id, {String? description}) async {
    final db = await _databaseHelper.database;
    final nowUtc = DateTime.now().toUtc().toIso8601String();
    await db.update(
      'expenses',
      {'deleted_at': nowUtc, 'last_synced_at': null},
      where: 'id = ?',
      whereArgs: [id],
    );

    await _auditRepository.log(
      action: 'DELETE_EXPENSE',
      entityType: 'expense',
      entityId: id.toString(),
      details: description ?? 'Menghapus catatan pengeluaran',
    );
    TrackingSyncService().triggerBackgroundSync();
  }
}
