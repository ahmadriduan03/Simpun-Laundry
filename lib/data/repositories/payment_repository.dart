import 'package:flutter_laundry_offline_app/core/utils/date_formatter.dart';
import 'package:flutter_laundry_offline_app/data/database/database_helper.dart';
import 'package:flutter_laundry_offline_app/data/models/payment.dart';

class PaymentRepository {
  final DatabaseHelper _databaseHelper;

  PaymentRepository({DatabaseHelper? databaseHelper})
      : _databaseHelper = databaseHelper ?? DatabaseHelper.instance;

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

    return await db.transaction((txn) async {
      final orderResult = await txn.query(
        'orders',
        columns: ['paid', 'total_price'],
        where: 'id = ?',
        whereArgs: [payment.orderId],
      );
      if (orderResult.isEmpty) {
        throw Exception('Order tidak ditemukan');
      }

      final currentPaid = orderResult.first['paid'] as int;
      final totalPrice = orderResult.first['total_price'] as int;
      final remaining = totalPrice - currentPaid;
      if (remaining <= 0) {
        throw Exception('Order sudah lunas');
      }

      // Yang masuk ke order maksimal sebesar sisa tagihan, lebihnya kembalian.
      final applied = payment.amount > remaining ? remaining : payment.amount;
      final change = payment.amount - applied;

      final now = DateTime.now().toIso8601String();
      final paymentId = await txn.insert('payments', {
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
      'SELECT COUNT(*) as count FROM orders WHERE created_at >= ? AND created_at < ?',
      range,
    );

    return result.first['count'] as int;
  }
}
