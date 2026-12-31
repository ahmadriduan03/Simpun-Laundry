import 'package:flutter_laundry_offline_app/core/services/session_service.dart';
import 'package:flutter_laundry_offline_app/core/services/tracking_sync_service.dart';
import 'package:flutter_laundry_offline_app/core/utils/date_formatter.dart';
import 'package:flutter_laundry_offline_app/core/utils/uuid_helper.dart';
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
    final range = DateFormatter.dayRangeArgs(start, end);

    final summary = await db.rawQuery(
      '''
      SELECT
        COUNT(*) as order_count,
        COALESCE(SUM(total_price), 0) as total_amount,
        COALESCE(SUM(paid), 0) as paid_amount
      FROM orders
      WHERE customer_id = ? AND order_date >= ? AND order_date < ?
      ''',
      [customerId, ...range],
    );

    final row = summary.first;
    final orderCount = (row['order_count'] as int?) ?? 0;
    if (orderCount == 0) {
      throw Exception('Tidak ada order untuk pelanggan ini pada periode tersebut.');
    }

    final totalAmount = (row['total_amount'] as int?) ?? 0;
    final paidAmount = (row['paid_amount'] as int?) ?? 0;
    final now = DateTime.now();
    final uniqueSuffix = UuidHelper.generateUuid().replaceAll('-', '').substring(0, 6).toUpperCase();
    final invoiceNo =
        'B2B-${now.year}${now.month.toString().padLeft(2, '0')}${now.day.toString().padLeft(2, '0')}-$uniqueSuffix';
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

  Future<void> markAsPaid(
    int invoiceId,
    int totalAmount, {
    String paymentMethod = 'transfer',
  }) async {
    final db = await _databaseHelper.database;
    final session = await SessionService.getInstance();
    final receivedBy = session.getUserId();
    final nowIso = DateTime.now().toIso8601String();
    int settledOrders = 0;
    int settledAmount = 0;
    String invoiceNo = '#$invoiceId';

    await db.transaction((txn) async {
      final invRows = await txn.query(
        'b2b_invoices',
        where: 'id = ?',
        whereArgs: [invoiceId],
        limit: 1,
      );
      if (invRows.isEmpty) {
        throw Exception('Tagihan B2B tidak ditemukan');
      }
      final inv = invRows.first;
      if ((inv['status'] as String?) == 'paid') {
        return;
      }

      invoiceNo = (inv['invoice_no'] as String?) ?? invoiceNo;
      final customerId = (inv['customer_id'] as num?)?.toInt();
      final periodLabel = (inv['period_label'] as String?)?.trim() ?? '';
      final createdAtStr = (inv['created_at'] as String?) ?? nowIso;

      if (customerId != null) {
        List<Map<String, Object?>> unpaidOrders;
        final match = RegExp(r'^(\d{1,2})/(\d{4})$').firstMatch(periodLabel);
        if (match != null) {
          final month = int.tryParse(match.group(1)!) ?? 0;
          final year = int.tryParse(match.group(2)!) ?? 0;
          if (month >= 1 && month <= 12 && year >= 2000) {
            final start = DateTime(year, month, 1);
            final end = DateTime(year, month + 1, 0);
            final range = DateFormatter.dayRangeArgs(start, end);
            unpaidOrders = await txn.query(
              'orders',
              columns: ['id', 'total_price', 'paid'],
              where:
                  'customer_id = ? AND order_date >= ? AND order_date < ? AND paid < total_price',
              whereArgs: [customerId, ...range],
            );
          } else {
            unpaidOrders = await txn.query(
              'orders',
              columns: ['id', 'total_price', 'paid'],
              where: 'customer_id = ? AND order_date <= ? AND paid < total_price',
              whereArgs: [customerId, createdAtStr],
            );
          }
        } else {
          unpaidOrders = await txn.query(
            'orders',
            columns: ['id', 'total_price', 'paid'],
            where: 'customer_id = ? AND order_date <= ? AND paid < total_price',
            whereArgs: [customerId, createdAtStr],
          );
        }

        for (final o in unpaidOrders) {
          final oid = (o['id'] as num).toInt();
          final orderTotal = (o['total_price'] as num?)?.toInt() ?? 0;
          final orderPaid = (o['paid'] as num?)?.toInt() ?? 0;
          final remaining = orderTotal - orderPaid;
          if (remaining <= 0) continue;

          await txn.insert('payments', {
            'entity_uuid': UuidHelper.generateUuid(),
            'order_id': oid,
            'amount': remaining,
            'change': 0,
            'payment_date': nowIso,
            'payment_method': paymentMethod,
            'notes': 'Pelunasan B2B $invoiceNo',
            'received_by': receivedBy,
            'created_at': nowIso,
            'last_synced_at': null,
          });

          await txn.update(
            'orders',
            {
              'paid': orderTotal,
              'updated_at': nowIso,
              'last_synced_at': null,
            },
            where: 'id = ?',
            whereArgs: [oid],
          );
          settledOrders++;
          settledAmount += remaining;
        }
      }

      await txn.update(
        'b2b_invoices',
        {'paid_amount': totalAmount, 'status': 'paid'},
        where: 'id = ?',
        whereArgs: [invoiceId],
      );
    });

    await _auditRepository.log(
      action: 'B2B_INVOICE_PAID',
      entityType: 'b2b_invoice',
      entityId: invoiceId.toString(),
      details:
          'Tagihan B2B $invoiceNo lunas ($paymentMethod, $settledOrders order dilunasi, Rp ${settledAmount > 0 ? settledAmount : totalAmount})',
    );
    TrackingSyncService().triggerBackgroundSync();
  }
}
