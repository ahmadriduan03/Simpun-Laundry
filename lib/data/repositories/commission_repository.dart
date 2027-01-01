import 'package:flutter_laundry_offline_app/core/services/tracking_sync_service.dart';
import 'package:flutter_laundry_offline_app/core/utils/date_formatter.dart';
import 'package:flutter_laundry_offline_app/core/utils/uuid_helper.dart';
import 'package:flutter_laundry_offline_app/data/database/database_helper.dart';
import 'package:flutter_laundry_offline_app/data/models/commission.dart';
import 'package:flutter_laundry_offline_app/data/models/user.dart';
import 'package:flutter_laundry_offline_app/data/repositories/audit_repository.dart';

class CommissionRepository {
  final DatabaseHelper _databaseHelper;
  final AuditRepository _auditRepository;

  CommissionRepository({
    DatabaseHelper? databaseHelper,
    AuditRepository? auditRepository,
  })  : _databaseHelper = databaseHelper ?? DatabaseHelper.instance,
        _auditRepository = auditRepository ?? AuditRepository();

  Future<List<Employee>> getEmployees() async {
    final db = await _databaseHelper.database;
    final result = await db.query(
      'employees',
      where: 'is_active = 1',
      orderBy: 'name ASC',
    );
    return result.map((m) => Employee.fromMap(m)).toList();
  }

  Future<int> addEmployee({
    required String name,
    required String role,
    required int commissionRate,
    required String rateType,
  }) async {
    if (name.trim().isEmpty) throw Exception('Nama karyawan wajib diisi');
    if (commissionRate < 0) throw Exception('Tarif komisi tidak boleh negatif');
    final db = await _databaseHelper.database;
    final id = await db.insert('employees', {
      'name': name.trim(),
      'role': role,
      'commission_rate': commissionRate,
      'rate_type': rateType,
      'is_active': 1,
      'created_at': DateTime.now().toIso8601String(),
    });
    await _auditRepository.log(
      action: 'CREATE_EMPLOYEE',
      entityType: 'employee',
      entityId: id.toString(),
      details: 'Tambah karyawan: ${name.trim()} ($role, Rp $commissionRate/$rateType)',
    );
    return id;
  }

  /// Pastikan ada baris `employees` pendamping untuk memenuhi FK `commissions.employee_id`.
  Future<int> _ensureEmployeeRowForUser(dynamic db, User user) async {
    final existing = await db.query(
      'employees',
      where: 'LOWER(name) = ? AND LOWER(role) = ?',
      whereArgs: [user.name.trim().toLowerCase(), user.role.value],
      limit: 1,
    );
    if (existing.isNotEmpty) {
      final empId = existing.first['id'] as int;
      await db.update(
        'employees',
        {
          'commission_rate': user.commissionRate,
          'rate_type': user.commissionType,
          'is_active': user.isActive ? 1 : 0,
        },
        where: 'id = ?',
        whereArgs: [empId],
      );
      return empId;
    }
    return await db.insert('employees', {
      'name': user.name.trim(),
      'role': user.role.value,
      'commission_rate': user.commissionRate,
      'rate_type': user.commissionType,
      'is_active': user.isActive ? 1 : 0,
      'created_at': DateTime.now().toIso8601String(),
    });
  }

  /// Mengecek apakah nomor invoice sudah pernah diklaim untuk role yang sama (anti-klaim ganda).
  Future<bool> hasDuplicateInvoiceClaim({
    required String invoiceNo,
    required String role,
  }) async {
    final cleanInv = invoiceNo.trim().toLowerCase();
    if (cleanInv.isEmpty) return false;
    final db = await _databaseHelper.database;
    final rows = await db.query(
      'commissions',
      columns: ['id'],
      where:
          "LOWER(TRIM(COALESCE(invoice_no,''))) = ? AND LOWER(COALESCE(role,'')) = ? AND status IN ('pending','approved')",
      whereArgs: [cleanInv, role.trim().toLowerCase()],
      limit: 1,
    );
    return rows.isNotEmpty;
  }

  /// Mencari order berdasarkan nomor invoice untuk auto-isi berat (kg) & validasi klaim komisi.
  Future<Map<String, dynamic>?> findOrderForClaim(String invoiceNo) async {
    final cleanInv = invoiceNo.trim().toLowerCase();
    if (cleanInv.isEmpty) return null;
    final db = await _databaseHelper.database;
    final orders = await db.query(
      'orders',
      columns: ['id', 'invoice_no', 'customer_name', 'is_delivery'],
      where: 'LOWER(TRIM(invoice_no)) = ? AND (deleted_at IS NULL OR deleted_at = ?)',
      whereArgs: [cleanInv, ''],
      limit: 1,
    );
    if (orders.isEmpty) return null;
    final o = orders.first;
    final orderId = o['id'] as int;
    final kgRows = await db.rawQuery(
      "SELECT COALESCE(SUM(quantity), 0) AS total_kg FROM order_items WHERE order_id = ? AND LOWER(COALESCE(unit,'')) = 'kg' AND (deleted_at IS NULL OR deleted_at = '')",
      [orderId],
    );
    final totalKg = (kgRows.first['total_kg'] as num?)?.toDouble() ?? 0;
    return {
      'invoice_no': (o['invoice_no'] ?? '').toString(),
      'customer_name': (o['customer_name'] ?? '').toString(),
      'is_delivery': (o['is_delivery'] as num?)?.toInt() == 1,
      'total_kg': totalKg,
    };
  }

  /// Pembanding otomatis data order asli pada bulan yang sama untuk Owner.
  Future<Map<String, dynamic>> getPeriodComparison(DateTime month) async {
    final db = await _databaseHelper.database;
    final range = DateFormatter.dayRangeArgs(
      DateTime(month.year, month.month, 1),
      DateTime(month.year, month.month + 1, 0),
    );
    final orderRows = await db.rawQuery(
      '''
      SELECT COUNT(*) AS total_orders,
             COALESCE(SUM(CASE WHEN is_delivery = 1 THEN 1 ELSE 0 END), 0) AS delivery_orders
      FROM orders
      WHERE order_date >= ? AND order_date < ? AND (deleted_at IS NULL OR deleted_at = '')
      ''',
      range,
    );
    final kgRows = await db.rawQuery(
      '''
      SELECT COALESCE(SUM(oi.quantity), 0) AS total_kg
      FROM order_items oi
      JOIN orders o ON o.id = oi.order_id
      WHERE o.order_date >= ? AND o.order_date < ?
        AND (o.deleted_at IS NULL OR o.deleted_at = '')
        AND LOWER(COALESCE(oi.unit,'')) = 'kg'
        AND (oi.deleted_at IS NULL OR oi.deleted_at = '')
      ''',
      range,
    );
    return {
      'total_orders': (orderRows.first['total_orders'] as num?)?.toInt() ?? 0,
      'delivery_orders': (orderRows.first['delivery_orders'] as num?)?.toInt() ?? 0,
      'total_kg': (kgRows.first['total_kg'] as num?)?.toDouble() ?? 0,
    };
  }

  /// Pencatatan komisi berbasis akun `User` (dipakai baik laporan harian karyawan maupun input Owner).
  Future<void> addUserCommission({
    required User user,
    required double quantity,
    String? invoiceNo,
    String? notes,
    bool autoApproved = false,
  }) async {
    if (quantity <= 0) throw Exception('Jumlah harus lebih dari 0');

    final cleanInv = (invoiceNo ?? '').trim();
    if (cleanInv.isNotEmpty) {
      final isDup = await hasDuplicateInvoiceClaim(
        invoiceNo: cleanInv,
        role: user.role.value,
      );
      if (isDup) {
        throw Exception(
          'Invoice $cleanInv sudah pernah diklaim untuk role ${user.role.displayName}.',
        );
      }
    }

    final db = await _databaseHelper.database;
    final empId = await _ensureEmployeeRowForUser(db, user);
    final rate = user.commissionRate < 0 ? 0 : user.commissionRate;
    final amount = (rate * quantity).round();
    final now = DateTime.now().toIso8601String();
    final uuid = UuidHelper.generateUuid();
    final status = autoApproved ? 'approved' : 'pending';

    final id = await db.insert('commissions', {
      'entity_uuid': uuid,
      'employee_id': empId,
      'user_id': user.id,
      'username': user.username,
      'employee_name': user.name,
      'role': user.role.value,
      'invoice_no': invoiceNo?.trim().isEmpty == true ? null : invoiceNo?.trim(),
      'quantity': quantity,
      'rate_type': user.commissionType,
      'commission_rate': rate,
      'amount': amount,
      'notes': notes?.trim().isEmpty == true ? null : notes?.trim(),
      'status': status,
      'commission_date': now,
      'created_at': now,
      'updated_at': now,
    });

    await _auditRepository.log(
      action: autoApproved ? 'ADD_COMMISSION' : 'REPORT_COMMISSION',
      entityType: 'commission',
      entityId: id.toString(),
      details: '${user.name} (@${user.username}, ${user.role.value}): Rp $amount (${quantity.toStringAsFixed(1)} ${user.commissionType == 'per_kg' ? 'kg' : 'order'}) [$status]',
    );
    TrackingSyncService().triggerBackgroundSync();
  }

  Future<void> addCommission({
    required Employee employee,
    required double quantity,
    String? invoiceNo,
    String? notes,
  }) async {
    if (employee.id == null) return;
    if (quantity <= 0) throw Exception('Jumlah harus lebih dari 0');

    final amount = (employee.commissionRate * quantity).round();

    final db = await _databaseHelper.database;
    final now = DateTime.now().toIso8601String();
    final id = await db.insert('commissions', {
      'entity_uuid': UuidHelper.generateUuid(),
      'employee_id': employee.id,
      'employee_name': employee.name,
      'role': employee.role,
      'rate_type': employee.rateType,
      'commission_rate': employee.commissionRate,
      'invoice_no': invoiceNo?.trim(),
      'quantity': quantity,
      'amount': amount,
      'notes': notes?.trim(),
      'status': 'approved',
      'commission_date': now,
      'created_at': now,
      'updated_at': now,
    });

    await _auditRepository.log(
      action: 'ADD_COMMISSION',
      entityType: 'commission',
      entityId: id.toString(),
      details: '${employee.name}: Rp $amount (${quantity.toStringAsFixed(1)})',
    );
    TrackingSyncService().triggerBackgroundSync();
  }

  Future<void> updateCommissionStatus(int id, String status) async {
    if (status != 'approved' && status != 'rejected') {
      throw Exception('Status tidak valid');
    }
    final db = await _databaseHelper.database;
    await db.update(
      'commissions',
      {
        'status': status,
        'updated_at': DateTime.now().toIso8601String(),
        'last_synced_at': null,
      },
      where: 'id = ?',
      whereArgs: [id],
    );
    await _auditRepository.log(
      action: status == 'approved' ? 'APPROVE_COMMISSION' : 'REJECT_COMMISSION',
      entityType: 'commission',
      entityId: id.toString(),
      details: 'Verifikasi laporan komisi #$id → $status',
    );
    TrackingSyncService().triggerBackgroundSync();
  }

  Future<List<CommissionEntry>> getCommissionsByMonth(
    DateTime month, {
    String? username,
  }) async {
    final db = await _databaseHelper.database;
    final range = DateFormatter.dayRangeArgs(
      DateTime(month.year, month.month, 1),
      DateTime(month.year, month.month + 1, 0),
    );

    final whereClause = (username != null && username.trim().isNotEmpty)
        ? 'WHERE c.commission_date >= ? AND c.commission_date < ? AND LOWER(c.username) = ?'
        : 'WHERE c.commission_date >= ? AND c.commission_date < ?';
    final args = (username != null && username.trim().isNotEmpty)
        ? [...range, username.trim().toLowerCase()]
        : range;

    final result = await db.rawQuery(
      '''
      SELECT c.*,
             COALESCE(NULLIF(c.employee_name, ''), e.name) as employee_name,
             COALESCE(NULLIF(c.role, ''), e.role) as role
      FROM commissions c
      LEFT JOIN employees e ON e.id = c.employee_id
      $whereClause
      ORDER BY c.commission_date DESC
      ''',
      args,
    );
    return result.map((m) => CommissionEntry.fromMap(m)).toList();
  }
}
