import 'package:flutter_laundry_offline_app/data/database/database_helper.dart';
import 'package:flutter_laundry_offline_app/data/models/b2b_invoice.dart';
import 'package:flutter_laundry_offline_app/data/repositories/audit_repository.dart';

class B2bRepository {
  final DatabaseHelper _databaseHelper;
  final AuditRepository _auditRepository;

  B2bRepository({
    DatabaseHelper? databaseHelper,
    AuditRepository? auditRepository,
  })  : _databaseHelper = databaseHelper ?? DatabaseHelper.instance,
        _auditRepository = auditRepository ?? AuditRepository();

  Future<List<B2bInvoice>> getAllInvoices() async {
    final db = await _databaseHelper.database;
    final result = await db.query(
      'b2b_invoices',
      orderBy: 'created_at DESC',
    );
    return result.map((m) => B2bInvoice.fromMap(m)).toList();
  }

  /// Create a combined B2B invoice from a partner's unpaid orders in [start]..[end]
  Future<B2bInvoice> generateInvoiceForCustomer({
    required int customerId,
    required String customerName,
    String? customerPhone,
    required String periodLabel,
    required DateTime start,
    required DateTime end,
    DateTime? dueDate,
    String? notes,
  }) async {
    final db = await _databaseHelper.database;
    final startStr = DateTime(start.year, start.month, start.day).toIso8601String();
    final endStr = DateTime(end.year, end.month, end.day, 23, 59, 59).toIso8601String();

    final summary = await db.rawQuery(
      '''
      SELECT
        COUNT(*) as order_count,
        COALESCE(SUM(total_price), 0) as total_amount,
        COALESCE(SUM(paid), 0) as paid_amount
      FROM orders
      WHERE customer_id = ? AND order_date >= ? AND order_date <= ?
      ''',
      [customerId, startStr, endStr],
    );

    final row = summary.first;
    final orderCount = (row['order_count'] as int?) ?? 0;
    if (orderCount == 0) {
      throw Exception('Tidak ada order untuk pelanggan ini pada periode tersebut.');
    }

    final totalAmount = (row['total_amount'] as int?) ?? 0;
    final paidAmount = (row['paid_amount'] as int?) ?? 0;
    final now = DateTime.now();
    final invoiceNo =
        'B2B-${now.year}${now.month.toString().padLeft(2, '0')}${now.day.toString().padLeft(2, '0')}-${now.millisecondsSinceEpoch % 10000}';
    final status = paidAmount >= totalAmount
        ? 'paid'
        : (paidAmount > 0 ? 'partial' : 'unpaid');

    final id = await db.insert('b2b_invoices', {
      'invoice_no': invoiceNo,
      'customer_id': customerId,
      'customer_name': customerName,
      'customer_phone': customerPhone,
      'period_label': periodLabel,
      'order_count': orderCount,
      'total_amount': totalAmount,
      'paid_amount': paidAmount,
      'due_date': dueDate?.toIso8601String(),
      'status': status,
      'notes': notes?.trim(),
      'created_at': now.toIso8601String(),
    });

    await _auditRepository.log(
      action: 'CREATE_B2B_INVOICE',
      entityType: 'b2b_invoice',
      entityId: id.toString(),
      details: '$invoiceNo - $customerName ($orderCount order, Rp $totalAmount)',
    );

    return B2bInvoice(
      id: id,
      invoiceNo: invoiceNo,
      customerId: customerId,
      customerName: customerName,
      customerPhone: customerPhone,
      periodLabel: periodLabel,
      orderCount: orderCount,
      totalAmount: totalAmount,
      paidAmount: paidAmount,
      dueDate: dueDate,
      status: status,
      notes: notes?.trim(),
      createdAt: now,
    );
  }

  Future<void> markAsPaid(int invoiceId, int totalAmount) async {
    final db = await _databaseHelper.database;
    await db.update(
      'b2b_invoices',
      {'paid_amount': totalAmount, 'status': 'paid'},
      where: 'id = ?',
      whereArgs: [invoiceId],
    );
    await _auditRepository.log(
      action: 'B2B_INVOICE_PAID',
      entityType: 'b2b_invoice',
      entityId: invoiceId.toString(),
      details: 'Tagihan B2B ditandai lunas (Rp $totalAmount)',
    );
  }
}
