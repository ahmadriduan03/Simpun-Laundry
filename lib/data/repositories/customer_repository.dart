import 'dart:convert';
import 'package:flutter_laundry_offline_app/core/services/tracking_sync_service.dart';
import 'package:flutter_laundry_offline_app/core/utils/currency_formatter.dart';
import 'package:flutter_laundry_offline_app/data/database/database_helper.dart';
import 'package:flutter_laundry_offline_app/data/models/customer.dart';
import 'package:flutter_laundry_offline_app/data/repositories/audit_repository.dart';

class CustomerRepository {
  final DatabaseHelper _databaseHelper;
  final AuditRepository _auditRepository;

  CustomerRepository({
    DatabaseHelper? databaseHelper,
    AuditRepository? auditRepository,
  })  : _databaseHelper = databaseHelper ?? DatabaseHelper.instance,
        _auditRepository = auditRepository ?? AuditRepository();

  /// Get all customers
  Future<List<Customer>> getAllCustomers() async {
    final db = await _databaseHelper.database;
    final result = await db.query(
      'customers',
      orderBy: 'name ASC',
    );
    return result.map((map) => Customer.fromMap(map)).toList();
  }

  /// Get customer by ID
  Future<Customer?> getCustomerById(int id) async {
    final db = await _databaseHelper.database;
    final result = await db.query(
      'customers',
      where: 'id = ?',
      whereArgs: [id],
    );
    if (result.isEmpty) return null;
    return Customer.fromMap(result.first);
  }

  /// Search customers by name or phone
  Future<List<Customer>> searchCustomers(String query) async {
    final db = await _databaseHelper.database;
    final result = await db.query(
      'customers',
      where: 'name LIKE ? OR phone LIKE ?',
      whereArgs: ['%$query%', '%$query%'],
      orderBy: 'name ASC',
    );
    return result.map((map) => Customer.fromMap(map)).toList();
  }

  /// Create new customer
  Future<Customer> createCustomer(Customer customer) async {
    final db = await _databaseHelper.database;

    if (customer.name.trim().isEmpty) {
      throw Exception('Nama customer tidak boleh kosong');
    }

    // Check phone uniqueness if provided
    if (customer.phone != null && customer.phone!.isNotEmpty) {
      final existing = await getCustomerByPhone(customer.phone!);
      if (existing != null) {
        throw Exception('Nomor HP sudah terdaftar');
      }
    }

    final now = DateTime.now().toIso8601String();
    final id = await db.insert('customers', {
      'name': customer.name.trim(),
      'phone': customer.phone?.trim(),
      'address': customer.address?.trim(),
      'notes': customer.notes?.trim(),
      'total_orders': 0,
      'total_spent': 0,
      'created_at': now,
      'updated_at': now,
    });
    TrackingSyncService().triggerBackgroundSync();

    return customer.copyWith(
      id: id,
      totalOrders: 0,
      totalSpent: 0,
      createdAt: DateTime.now(),
      updatedAt: DateTime.now(),
    );
  }

  /// Update customer
  Future<Customer> updateCustomer(Customer customer) async {
    final db = await _databaseHelper.database;

    if (customer.id == null) {
      throw Exception('Customer ID tidak ditemukan');
    }

    if (customer.name.trim().isEmpty) {
      throw Exception('Nama customer tidak boleh kosong');
    }

    // Check phone uniqueness if provided (excluding current customer)
    if (customer.phone != null && customer.phone!.isNotEmpty) {
      final existing = await getCustomerByPhone(customer.phone!);
      if (existing != null && existing.id != customer.id) {
        throw Exception('Nomor HP sudah terdaftar');
      }
    }

    final now = DateTime.now().toIso8601String();
    await db.update(
      'customers',
      {
        'name': customer.name.trim(),
        'phone': customer.phone?.trim(),
        'address': customer.address?.trim(),
        'notes': customer.notes?.trim(),
        'updated_at': now,
        'last_synced_at': null,
      },
      where: 'id = ?',
      whereArgs: [customer.id],
    );
    TrackingSyncService().triggerBackgroundSync();

    return customer.copyWith(updatedAt: DateTime.now());
  }

  /// Get customer by phone (normalisasi format 08..., 628..., dan +62 8...)
  Future<Customer?> getCustomerByPhone(String phone) async {
    final db = await _databaseHelper.database;
    var cleaned = phone.replaceAll(RegExp(r'[^0-9]'), '');
    if (cleaned.isEmpty) return null;
    if (cleaned.startsWith('0')) {
      cleaned = '62${cleaned.substring(1)}';
    } else if (cleaned.startsWith('8')) {
      cleaned = '62$cleaned';
    }
    final localVariant =
        cleaned.startsWith('62') ? '0${cleaned.substring(2)}' : cleaned;
    final bareVariant =
        cleaned.startsWith('62') ? cleaned.substring(2) : cleaned;
    final result = await db.query(
      'customers',
      where:
          "REPLACE(REPLACE(REPLACE(phone, '-', ''), ' ', ''), '+', '') IN (?, ?, ?)",
      whereArgs: [cleaned, localVariant, bareVariant],
      limit: 1,
    );
    if (result.isEmpty) return null;
    return Customer.fromMap(result.first);
  }

  /// Get or create customer by name (when no phone provided)
  /// If exact name exists, return existing customer
  /// If not, create new customer
  Future<Customer> getOrCreateByName({
    required String name,
  }) async {
    final db = await _databaseHelper.database;

    // Check if customer with this exact name exists
    final result = await db.query(
      'customers',
      where: 'LOWER(name) = LOWER(?)',
      whereArgs: [name.trim()],
      limit: 1,
    );

    if (result.isNotEmpty) {
      return Customer.fromMap(result.first);
    }

    // Create new customer
    final now = DateTime.now().toIso8601String();
    final id = await db.insert('customers', {
      'name': name.trim(),
      'phone': null,
      'total_orders': 0,
      'total_spent': 0,
      'created_at': now,
      'updated_at': now,
    });

    return Customer(
      id: id,
      name: name.trim(),
      totalOrders: 0,
      totalSpent: 0,
      createdAt: DateTime.now(),
      updatedAt: DateTime.now(),
    );
  }

  /// Get or create customer by phone (phone is unique identifier)
  /// If phone exists, update name if different and return existing customer
  /// If phone doesn't exist, create new customer
  Future<Customer> getOrCreateByPhone({
    required String name,
    required String phone,
  }) async {
    final db = await _databaseHelper.database;
    final cleanedPhone = phone.replaceAll(RegExp(r'[^0-9]'), '');

    if (cleanedPhone.isEmpty) {
      throw Exception('Nomor HP tidak boleh kosong');
    }

    // Check if customer with this phone exists
    final existing = await getCustomerByPhone(cleanedPhone);

    if (existing != null) {
      // Update name if different
      if (existing.name != name.trim()) {
        await db.update(
          'customers',
          {
            'name': name.trim(),
            'updated_at': DateTime.now().toIso8601String(),
            'last_synced_at': null,
          },
          where: 'id = ?',
          whereArgs: [existing.id],
        );
        return existing.copyWith(name: name.trim());
      }
      return existing;
    }

    // Create new customer
    final now = DateTime.now().toIso8601String();
    final id = await db.insert('customers', {
      'name': name.trim(),
      'phone': cleanedPhone,
      'total_orders': 0,
      'total_spent': 0,
      'created_at': now,
      'updated_at': now,
    });

    return Customer(
      id: id,
      name: name.trim(),
      phone: cleanedPhone,
      totalOrders: 0,
      totalSpent: 0,
      createdAt: DateTime.now(),
      updatedAt: DateTime.now(),
    );
  }

  /// Delete customer (blokir jika masih memiliki saldo deposit, catat audit & antrekan sync cloud)
  Future<void> deleteCustomer(int id) async {
    final db = await _databaseHelper.database;
    String deletedName = 'ID #$id';

    await db.transaction((txn) async {
      final rows = await txn.query(
        'customers',
        where: 'id = ?',
        whereArgs: [id],
        limit: 1,
      );
      if (rows.isEmpty) {
        throw Exception('Pelanggan tidak ditemukan');
      }
      final row = rows.first;
      deletedName = (row['name'] as String?) ?? deletedName;
      final depositBalance = (row['deposit_balance'] as num?)?.toInt() ?? 0;
      if (depositBalance > 0) {
        throw Exception(
          'Pelanggan "$deletedName" masih memiliki saldo deposit ${CurrencyFormatter.format(depositBalance)}. Gunakan atau kembalikan saldo terlebih dahulu sebelum menghapus.',
        );
      }

      final entityUuid = (row['entity_uuid'] as String?) ?? '';
      if (entityUuid.isNotEmpty) {
        final nowUtc = DateTime.now().toUtc().toIso8601String();
        await txn.insert('sync_queue', {
          'entity_type': 'customers',
          'entity_uuid': entityUuid,
          'op': 'delete',
          'payload_json': jsonEncode({
            'entity_uuid': entityUuid,
            'name': deletedName,
            'phone': (row['phone'] ?? '').toString(),
            'address': (row['address'] ?? '').toString(),
            'loyalty_points': (row['loyalty_points'] as num?)?.toInt() ?? 0,
            'preferences': (row['preferences'] ?? '').toString(),
            'total_orders': (row['total_orders'] as num?)?.toInt() ?? 0,
            'total_spent': (row['total_spent'] as num?)?.toInt() ?? 0,
            'updated_at': nowUtc,
            'deleted_at': nowUtc,
          }),
          'created_at': nowUtc,
        });
      }

      await txn.delete(
        'customers',
        where: 'id = ?',
        whereArgs: [id],
      );
    });

    await _auditRepository.log(
      action: 'DELETE_CUSTOMER',
      entityType: 'customer',
      entityId: id.toString(),
      details: 'Hapus pelanggan: $deletedName',
    );
    TrackingSyncService().triggerBackgroundSync();
  }

  /// Update customer order stats (called after order creation)
  Future<void> updateCustomerStats({
    required int customerId,
    required int orderAmount,
  }) async {
    final db = await _databaseHelper.database;

    final customer = await getCustomerById(customerId);
    if (customer == null) return;

    await db.update(
      'customers',
      {
        'total_orders': customer.totalOrders + 1,
        'total_spent': customer.totalSpent + orderAmount,
        'last_order_date': DateTime.now().toIso8601String(),
        'updated_at': DateTime.now().toIso8601String(),
        'last_synced_at': null,
      },
      where: 'id = ?',
      whereArgs: [customerId],
    );
  }

  /// Get top customers by total spent
  Future<List<Customer>> getTopCustomers({int limit = 10}) async {
    final db = await _databaseHelper.database;
    final result = await db.query(
      'customers',
      orderBy: 'total_spent DESC',
      limit: limit,
    );
    return result.map((map) => Customer.fromMap(map)).toList();
  }

  /// Get customer count
  Future<int> getCustomerCount() async {
    final db = await _databaseHelper.database;
    final result = await db.rawQuery(
      'SELECT COUNT(*) as count FROM customers',
    );
    return result.first['count'] as int;
  }
}
