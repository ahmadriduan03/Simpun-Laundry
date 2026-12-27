import 'package:flutter_laundry_offline_app/core/services/session_service.dart';
import 'package:flutter_laundry_offline_app/data/database/database_helper.dart';
import 'package:flutter_laundry_offline_app/data/models/inventory_item.dart';
import 'package:flutter_laundry_offline_app/data/repositories/audit_repository.dart';

class InventoryRepository {
  final DatabaseHelper _databaseHelper;
  final AuditRepository _auditRepository;

  InventoryRepository({
    DatabaseHelper? databaseHelper,
    AuditRepository? auditRepository,
  })  : _databaseHelper = databaseHelper ?? DatabaseHelper.instance,
        _auditRepository = auditRepository ?? AuditRepository();

  Future<List<InventoryItem>> getAllItems() async {
    final db = await _databaseHelper.database;
    final result = await db.query(
      'inventory_items',
      orderBy: 'name ASC',
    );
    return result.map((map) => InventoryItem.fromMap(map)).toList();
  }

  Future<int> getLowStockCount() async {
    final db = await _databaseHelper.database;
    final result = await db.rawQuery(
      'SELECT COUNT(*) as count FROM inventory_items WHERE stock <= min_stock',
    );
    return (result.first['count'] as int?) ?? 0;
  }

  Future<InventoryItem> addItem({
    required String name,
    required String unit,
    required double stock,
    required double minStock,
    required int costPerUnit,
  }) async {
    if (name.trim().isEmpty) {
      throw Exception('Nama bahan baku tidak boleh kosong');
    }

    final db = await _databaseHelper.database;
    final now = DateTime.now();

    final id = await db.insert('inventory_items', {
      'name': name.trim(),
      'unit': unit.trim(),
      'stock': stock,
      'min_stock': minStock,
      'cost_per_unit': costPerUnit,
      'created_at': now.toIso8601String(),
      'updated_at': now.toIso8601String(),
    });

    await _auditRepository.log(
      action: 'CREATE_INVENTORY_ITEM',
      entityType: 'inventory',
      entityId: id.toString(),
      details: 'Tambah stok: ${name.trim()} ($stock $unit)',
    );

    return InventoryItem(
      id: id,
      name: name.trim(),
      unit: unit.trim(),
      stock: stock,
      minStock: minStock,
      costPerUnit: costPerUnit,
      createdAt: now,
      updatedAt: now,
    );
  }

  /// Adjust stock atomically (type: 'in' adds, 'out' subtracts)
  Future<void> adjustStock({
    required int itemId,
    required double amount,
    required String type,
    String? notes,
  }) async {
    if (amount <= 0) {
      throw Exception('Jumlah perubahan stok harus lebih dari 0');
    }

    final db = await _databaseHelper.database;
    final session = await SessionService.getInstance();
    final userId = session.getUserId();
    final now = DateTime.now().toIso8601String();
    final delta = type == 'in' ? amount : -amount;

    await db.transaction((txn) async {
      final result = await txn.query(
        'inventory_items',
        where: 'id = ?',
        whereArgs: [itemId],
      );
      if (result.isEmpty) {
        throw Exception('Item stok tidak ditemukan');
      }

      final currentStock = (result.first['stock'] as num?)?.toDouble() ?? 0;
      final newStock = (currentStock + delta).clamp(0.0, double.infinity);

      await txn.update(
        'inventory_items',
        {
          'stock': newStock,
          'updated_at': now,
        },
        where: 'id = ?',
        whereArgs: [itemId],
      );

      await txn.insert('inventory_logs', {
        'item_id': itemId,
        'change_amount': delta,
        'type': type,
        'notes': notes?.trim(),
        'created_by': userId,
        'created_at': now,
      });
    });

    await _auditRepository.log(
      action: type == 'in' ? 'STOCK_IN' : 'STOCK_OUT',
      entityType: 'inventory',
      entityId: itemId.toString(),
      details: 'Perubahan stok $delta${notes != null ? ' ($notes)' : ''}',
    );
  }

  Future<void> deleteItem(int itemId, {String? name}) async {
    final db = await _databaseHelper.database;
    await db.delete('inventory_items', where: 'id = ?', whereArgs: [itemId]);

    await _auditRepository.log(
      action: 'DELETE_INVENTORY_ITEM',
      entityType: 'inventory',
      entityId: itemId.toString(),
      details: 'Hapus bahan baku: ${name ?? itemId}',
    );
  }

  Future<List<InventoryLog>> getItemLogs(int itemId, {int limit = 20}) async {
    final db = await _databaseHelper.database;
    final result = await db.query(
      'inventory_logs',
      where: 'item_id = ?',
      whereArgs: [itemId],
      orderBy: 'created_at DESC',
      limit: limit,
    );
    return result.map((map) => InventoryLog.fromMap(map)).toList();
  }
}
