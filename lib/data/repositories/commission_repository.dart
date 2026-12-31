import 'package:flutter_laundry_offline_app/core/utils/date_formatter.dart';
import 'package:flutter_laundry_offline_app/data/database/database_helper.dart';
import 'package:flutter_laundry_offline_app/data/models/commission.dart';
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

  Future<void> addCommission({
    required Employee employee,
    required double quantity,
    String? invoiceNo,
    String? notes,
  }) async {
    if (employee.id == null) return;
    if (quantity <= 0) throw Exception('Jumlah harus lebih dari 0');

    final amount = employee.rateType == 'per_kg'
        ? (employee.commissionRate * quantity).round()
        : employee.commissionRate;

    final db = await _databaseHelper.database;
    final now = DateTime.now();
    final id = await db.insert('commissions', {
      'employee_id': employee.id,
      'invoice_no': invoiceNo?.trim(),
      'quantity': quantity,
      'amount': amount,
      'notes': notes?.trim(),
      'commission_date': now.toIso8601String(),
      'created_at': now.toIso8601String(),
    });

    await _auditRepository.log(
      action: 'ADD_COMMISSION',
      entityType: 'commission',
      entityId: id.toString(),
      details: '${employee.name}: Rp $amount (${quantity.toStringAsFixed(1)})',
    );
  }

  Future<List<CommissionEntry>> getCommissionsByMonth(DateTime month) async {
    final db = await _databaseHelper.database;
    final range = DateFormatter.dayRangeArgs(
      DateTime(month.year, month.month, 1),
      DateTime(month.year, month.month + 1, 0),
    );

    final result = await db.rawQuery(
      '''
      SELECT c.*, e.name as employee_name
      FROM commissions c
      LEFT JOIN employees e ON e.id = c.employee_id
      WHERE c.commission_date >= ? AND c.commission_date < ?
      ORDER BY c.commission_date DESC
      ''',
      range,
    );
    return result.map((m) => CommissionEntry.fromMap(m)).toList();
  }
}
