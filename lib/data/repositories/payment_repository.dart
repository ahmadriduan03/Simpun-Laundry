import 'package:flutter_laundry_offline_app/core/utils/date_formatter.dart';
import 'package:flutter_laundry_offline_app/core/utils/uuid_helper.dart';
import 'package:flutter_laundry_offline_app/data/database/database_helper.dart';
import 'package:flutter_laundry_offline_app/data/models/payment.dart';
import 'package:flutter_laundry_offline_app/data/repositories/audit_repository.dart';

class PaymentRepository {
  final DatabaseHelper _databaseHelper;
  final AuditRepository _auditRepository;

  PaymentRepository({
    DatabaseHelper? databaseHelper,
    AuditRepository? auditRepository,
  })  : _databaseHelper = databaseHelper ?? DatabaseHelper.instance,
        _auditRepository = auditRepository ?? AuditRepository();

  /// Get all payments for an order
  Future<List<Payment>> getPaymentsByOrderId(int orderId) async {
    final db = await _databaseHelper.database;

    final result = await db.query(
      'payments',
      where: 'order_id = ?',
      whereArgs: [orderId],
      orderBy: 'payment_date DESC',
    );

    return result.map((map) => Payment.fromMap(map)).toList();
  }

  /// Add payment and update order paid amount
  ///
  /// Sisa tagihan dan kembalian dihitung ulang di dalam transaksi dari data
  /// order terbaru, sehingga pembayaran ganda (tombol ditekan dua kali) atau
  /// kembalian yang salah dari layar tidak menggelembungkan omzet.
  Future<Payment> addPayment(Payment payment) async {
    if (payment.amount <= 0) {
      throw Exception('Jumlah pembayaran harus lebih dari 0');
    }

    final db = await _databaseHelper.database;

    int? depositCustomerId;
    int depositDeducted = 0;
    String depositInvoiceNo = '';

    final savedPayment = await db.transaction((txn) async {
      final orderResult = await txn.query(
        'orders',
        columns: ['paid', 'total_price', 'customer_id', 'invoice_no'],
        where: 'id = ?',
        whereArgs: [payment.orderId],
      );
      if (orderResult.isEmpty) {
        throw Exception('Order tidak ditemukan');
      }

      final currentPaid = orderResult.first['paid'] as int;
      final totalPrice = orderResult.first['total_price'] as int;
      final customerId = orderResult.first['customer_id'] as int?;
      final invoiceNo = (orderResult.first['invoice_no'] ?? '').toString();
      final remaining = totalPrice - currentPaid;
      if (remaining <= 0) {
        throw Exception('Order sudah lunas');
      }

      // Yang masuk ke order maksimal sebesar sisa tagihan, lebihnya kembalian.
      final applied = payment.amount > remaining ? remaining : payment.amount;
      final change = payment.amount - applied;

      final now = DateTime.now().toIso8601String();

      // Jika metode bayar Deposit, validasi & potong saldo atomik di transaksi yang sama.
      if (payment.paymentMethod == PaymentMethod.deposit && applied > 0) {
        if (customerId == null) {
          throw Exception(
            'Order ini belum terhubung ke pelanggan terdaftar untuk pembayaran Deposit',
          );
        }
        final custRows = await txn.query(
          'customers',
          columns: ['deposit_balance'],
          where: 'id = ?',
          whereArgs: [customerId],
        );
        if (custRows.isEmpty) {
          throw Exception('Pelanggan tidak ditemukan');
        }
        final currentBalance = (custRows.first['deposit_balance'] as int?) ?? 0;
        if (currentBalance < applied) {
          throw Exception(
            'Saldo deposit pelanggan tidak mencukupi (Rp $currentBalance)',
          );
        }
        await txn.update(
          'customers',
          {
            'deposit_balance': currentBalance - applied,
            'updated_at': now,
            'last_synced_at': null,
          },
          where: 'id = ?',
          whereArgs: [customerId],
        );
        await txn.insert('deposit_transactions', {
          'entity_uuid': UuidHelper.generateUuid(),
          'customer_id': customerId,
          'type': 'usage',
          'amount': applied,
          'quota_kg': 0,
          'order_id': payment.orderId,
          'notes': 'Pelunasan $invoiceNo',
          'created_by': payment.receivedBy,
          'created_at': now,
        });
        depositCustomerId = customerId;
        depositDeducted = applied;
        depositInvoiceNo = invoiceNo;
      }

      final paymentId = await txn.insert('payments', {
        'entity_uuid': UuidHelper.generateUuid(),
        'order_id': payment.orderId,
        'amount': payment.amount,
        'change': change,
        'payment_date': payment.paymentDate.toIso8601String(),
        'payment_method': payment.paymentMethod.value,
        'notes': payment.notes,
        'received_by': payment.receivedBy,
        'created_at': now,
      });

      await txn.update(
        'orders',
        {
          'paid': currentPaid + applied,
          'updated_at': now,
          'last_synced_at': null,
        },
        where: 'id = ?',
        whereArgs: [payment.orderId],
      );

      return payment.copyWith(id: paymentId, change: change);
    });

    if (depositCustomerId != null && depositDeducted > 0) {
      await _auditRepository.log(
        action: 'DEPOSIT_USAGE',
        entityType: 'customer',
        entityId: depositCustomerId.toString(),
        details: 'Pakai saldo Rp $depositDeducted (Pelunasan $depositInvoiceNo)',
      );
    }

    return savedPayment;
  }

  /// Get total paid amount for an order
  Future<int> getTotalPaidAmount(int orderId) async {
    final db = await _databaseHelper.database;

    final result = await db.rawQuery(
      'SELECT SUM(amount) as total FROM payments WHERE order_id = ?',
      [orderId],
    );

    return (result.first['total'] as int?) ?? 0;
  }

  /// Get payments by date range
  Future<List<Payment>> getPaymentsByDateRange(
    DateTime start,
    DateTime end,
  ) async {
    final db = await _databaseHelper.database;

    final range = DateFormatter.dayRangeArgs(start, end);

    final result = await db.query(
      'payments',
      where: 'payment_date >= ? AND payment_date < ?',
      whereArgs: range,
      orderBy: 'payment_date DESC',
    );

    return result.map((map) => Payment.fromMap(map)).toList();
  }

  /// Get total revenue by date range (amount - change = actual revenue)
  Future<int> getTotalRevenueByDateRange(DateTime start, DateTime end) async {
    final db = await _databaseHelper.database;

    final range = DateFormatter.dayRangeArgs(start, end);

    final result = await db.rawQuery(
      'SELECT SUM(amount - change) as total FROM payments WHERE payment_date >= ? AND payment_date < ?',
      range,
    );

    return (result.first['total'] as int?) ?? 0;
  }

  /// Get today's total revenue
  Future<int> getTodayRevenue() async {
    final today = DateTime.now();
    return getTotalRevenueByDateRange(today, today);
  }

  /// Get revenue by payment method (amount - change = actual revenue)
  Future<Map<PaymentMethod, int>> getRevenueByPaymentMethod(
    DateTime start,
    DateTime end,
  ) async {
    final db = await _databaseHelper.database;

    final range = DateFormatter.dayRangeArgs(start, end);

    final revenue = <PaymentMethod, int>{};
    for (final method in PaymentMethod.values) {
      final result = await db.rawQuery(
        'SELECT SUM(amount - change) as total FROM payments WHERE payment_method = ? AND payment_date >= ? AND payment_date < ?',
        [method.value, ...range],
      );
      revenue[method] = (result.first['total'] as int?) ?? 0;
    }

    return revenue;
  }

  /// Get this month's total order count
  Future<int> getThisMonthOrderCount() async {
    final db = await _databaseHelper.database;
    final now = DateTime.now();
    final range = DateFormatter.dayRangeArgs(
      DateTime(now.year, now.month, 1),
      DateTime(now.year, now.month + 1, 0),
    );

    final result = await db.rawQuery(
      'SELECT COUNT(*) as count FROM orders WHERE order_date >= ? AND order_date < ?',
      range,
    );

    return result.first['count'] as int;
  }
}
