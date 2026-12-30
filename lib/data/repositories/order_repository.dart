import 'package:sqflite/sqflite.dart';
import 'package:flutter_laundry_offline_app/core/utils/date_formatter.dart';
import 'package:flutter_laundry_offline_app/core/utils/invoice_generator.dart';
import 'package:flutter_laundry_offline_app/core/utils/uuid_helper.dart';
import 'package:flutter_laundry_offline_app/data/database/database_helper.dart';
import 'package:flutter_laundry_offline_app/data/models/order.dart';
import 'package:flutter_laundry_offline_app/data/models/order_item.dart';
import 'package:flutter_laundry_offline_app/data/models/payment.dart';
import 'package:flutter_laundry_offline_app/data/repositories/audit_repository.dart';
import 'package:flutter_laundry_offline_app/data/repositories/customer_repository.dart';

class OrderRepository {
  final DatabaseHelper _databaseHelper;
  final CustomerRepository _customerRepository;
  final AuditRepository _auditRepository;

  OrderRepository({
    DatabaseHelper? databaseHelper,
    CustomerRepository? customerRepository,
    AuditRepository? auditRepository,
  })  : _databaseHelper = databaseHelper ?? DatabaseHelper.instance,
        _customerRepository = customerRepository ?? CustomerRepository(),
        _auditRepository = auditRepository ?? AuditRepository();

  /// Get all orders with optional filter and pagination
  Future<List<Order>> getAllOrders({
    OrderStatus? status,
    int limit = 20,
    int offset = 0,
  }) async {
    final db = await _databaseHelper.database;

    String? where;
    List<dynamic>? whereArgs;

    if (status != null) {
      where = 'status = ?';
      whereArgs = [status.value];
    }

    final result = await db.query(
      'orders',
      where: where,
      whereArgs: whereArgs,
      orderBy: 'created_at DESC',
      limit: limit,
      offset: offset,
    );

    return result.map((map) => Order.fromMap(map)).toList();
  }

  /// Get order by ID with items and payments
  Future<Order?> getOrderById(int id) async {
    final db = await _databaseHelper.database;

    final orderResult = await db.query(
      'orders',
      where: 'id = ?',
      whereArgs: [id],
    );

    if (orderResult.isEmpty) return null;

    final order = Order.fromMap(orderResult.first);

    // Get items
    final itemsResult = await db.query(
      'order_items',
      where: 'order_id = ?',
      whereArgs: [id],
    );
    final items = itemsResult.map((map) => OrderItem.fromMap(map)).toList();

    // Get payments
    final paymentsResult = await db.query(
      'payments',
      where: 'order_id = ?',
      whereArgs: [id],
      orderBy: 'payment_date DESC',
    );
    final payments = paymentsResult.map((map) => Payment.fromMap(map)).toList();

    return order.copyWith(items: items, payments: payments);
  }

  /// Create new order with items
  Future<Order> createOrder({
    required Order order,
    required List<OrderItem> items,
    Payment? initialPayment,
  }) async {
    final db = await _databaseHelper.database;

    // Auto-save customer saat input manual (baik dengan No. HP maupun hanya Nama)
    int? customerId = order.customerId;
    if (customerId == null && order.customerName.trim().isNotEmpty) {
      try {
        if (order.customerPhone != null && order.customerPhone!.trim().isNotEmpty) {
          final customer = await _customerRepository.getOrCreateByPhone(
            name: order.customerName.trim(),
            phone: order.customerPhone!.trim(),
          );
          customerId = customer.id;
        } else {
          final customer = await _customerRepository.getOrCreateByName(
            name: order.customerName.trim(),
          );
          customerId = customer.id;
        }
      } catch (_) {
        // Ignore customer creation errors, continue with order
      }
    }

    if (order.totalPrice < 0) {
      throw Exception('Total order tidak boleh minus');
    }
    if (order.discount < 0) {
      throw Exception('Diskon tidak boleh minus');
    }

    // Pembayaran awal: yang masuk ke order maksimal total, lebihnya kembalian.
    final payAmount = initialPayment?.amount ?? 0;
    if (payAmount < 0) {
      throw Exception('Jumlah pembayaran tidak boleh minus');
    }
    final paid = payAmount > order.totalPrice ? order.totalPrice : payAmount;
    final change = payAmount - paid;

    // Create order in transaction
    final createdOrder = await db.transaction((txn) async {
      // Nomor invoice dibuat di transaksi yang sama supaya tidak dobel.
      final invoiceNo = order.invoiceNo.isEmpty
          ? await InvoiceGenerator.generateWith(txn)
          : order.invoiceNo;

      // Insert order
      final now = DateTime.now().toIso8601String();
      final entityUuid = (order.entityUuid != null && order.entityUuid!.isNotEmpty)
          ? order.entityUuid!
          : UuidHelper.generateUuid();
      final trackingToken = (order.trackingToken != null && order.trackingToken!.isNotEmpty)
          ? order.trackingToken!
          : UuidHelper.generateTrackingToken();
      final orderId = await txn.insert('orders', {
        'invoice_no': invoiceNo,
        'customer_id': customerId,
        'customer_name': order.customerName,
        'customer_phone': order.customerPhone,
        'order_date': order.orderDate.toIso8601String(),
        'due_date': order.dueDate?.toIso8601String(),
        'status': order.status.value,
        'total_items': order.totalItems,
        'total_weight': order.totalWeight,
        'total_price': order.totalPrice,
        'discount': order.discount,
        'delivery_fee': order.deliveryFee,
        'is_delivery': order.isDelivery ? 1 : 0,
        'pickup_address': order.pickupAddress,
        'courier_name': order.courierName,
        'rack_location': order.rackLocation,
        'paid': paid,
        'notes': order.notes,
        'entity_uuid': entityUuid,
        'tracking_token': trackingToken,
        'created_by': order.createdBy,
        'created_at': now,
        'updated_at': now,
      });

      // Insert items
      for (final item in items) {
        await txn.insert('order_items', {
          'order_id': orderId,
          'service_id': item.serviceId,
          'service_name': item.serviceName,
          'quantity': item.quantity,
          'unit': item.unit,
          'price_per_unit': item.pricePerUnit,
          'subtotal': item.subtotal,
          'entity_uuid': UuidHelper.generateUuid(),
        });
      }

      // Insert initial payment if provided
      if (initialPayment != null && initialPayment.amount > 0) {
        await txn.insert('payments', {
          'order_id': orderId,
          'amount': initialPayment.amount,
          'change': change,
          'payment_date': initialPayment.paymentDate.toIso8601String(),
          'payment_method': initialPayment.paymentMethod.value,
          'notes': initialPayment.notes,
          'received_by': initialPayment.receivedBy,
          'entity_uuid': UuidHelper.generateUuid(),
          'created_at': now,
        });
      }

      return order.copyWith(
        id: orderId,
        invoiceNo: invoiceNo,
        customerId: customerId,
        paid: paid,
        entityUuid: entityUuid,
        trackingToken: trackingToken,
      );
    });

    // Update customer stats AFTER transaction completes (to avoid deadlock)
    if (customerId != null) {
      try {
        await _customerRepository.updateCustomerStats(
          customerId: customerId,
          orderAmount: order.totalPrice,
        );
      } catch (_) {
        // Ignore stats update errors
      }
    }

    return createdOrder;
  }

  /// Update order status
  Future<void> updateOrderStatus(int id, OrderStatus newStatus) async {
    final db = await _databaseHelper.database;

    await db.update(
      'orders',
      {
        'status': newStatus.value,
        'updated_at': DateTime.now().toIso8601String(),
      },
      where: 'id = ?',
      whereArgs: [id],
    );
  }

  /// Delete order
  ///
  /// Order yang sudah punya pembayaran tidak boleh dihapus: pembayaran ikut
  /// terhapus (cascade) dan omzet di laporan hilang diam-diam.
  Future<void> deleteOrder(int id) async {
    final db = await _databaseHelper.database;

    await db.transaction((txn) async {
      final rows = await txn.query(
        'orders',
        columns: ['customer_id', 'total_price'],
        where: 'id = ?',
        whereArgs: [id],
      );
      if (rows.isEmpty) throw Exception('Order tidak ditemukan');

      final payments = Sqflite.firstIntValue(await txn.rawQuery(
            'SELECT COUNT(*) FROM payments WHERE order_id = ?',
            [id],
          )) ??
          0;
      if (payments > 0) {
        throw Exception(
            'Order sudah ada pembayaran, tidak bisa dihapus agar laporan uang tetap benar');
      }

      // Items will be cascade deleted
      await txn.delete('orders', where: 'id = ?', whereArgs: [id]);

      // Kembalikan statistik pelanggan
      final customerId = rows.first['customer_id'] as int?;
      if (customerId != null) {
        await txn.rawUpdate('''
          UPDATE customers SET
            total_orders = MAX(total_orders - 1, 0),
            total_spent = MAX(total_spent - ?, 0),
            updated_at = ?
          WHERE id = ?
        ''', [rows.first['total_price'], DateTime.now().toIso8601String(), customerId]);
      }
    });

    await _auditRepository.log(
      action: 'DELETE_ORDER',
      entityType: 'order',
      entityId: id.toString(),
      details: 'Order ID #$id dihapus',
    );
  }

  /// Update rack location and/or pickup-delivery info for an order
  Future<void> updateLogistics({
    required int orderId,
    String? rackLocation,
    bool? isDelivery,
    String? pickupAddress,
    String? courierName,
    int? deliveryFee,
  }) async {
    final db = await _databaseHelper.database;
    final updates = <String, Object?>{
      'updated_at': DateTime.now().toIso8601String(),
    };
    if (rackLocation != null) updates['rack_location'] = rackLocation.trim();
    if (isDelivery != null) updates['is_delivery'] = isDelivery ? 1 : 0;
    if (pickupAddress != null) updates['pickup_address'] = pickupAddress.trim();
    if (courierName != null) updates['courier_name'] = courierName.trim();
    if (deliveryFee != null) updates['delivery_fee'] = deliveryFee;

    await db.update('orders', updates, where: 'id = ?', whereArgs: [orderId]);

    await _auditRepository.log(
      action: 'UPDATE_ORDER_LOGISTICS',
      entityType: 'order',
      entityId: orderId.toString(),
      details: 'Rak: ${rackLocation ?? '-'}, Kurir: ${courierName ?? '-'}',
    );
  }

  /// Get unclaimed orders (status = 'ready') waiting at least [minDays] days
  Future<List<Order>> getUnclaimedOrders({int minDays = 3}) async {
    final db = await _databaseHelper.database;
    final cutoff = DateTime.now()
        .subtract(Duration(days: minDays))
        .toIso8601String();

    final result = await db.query(
      'orders',
      where: 'status = ? AND updated_at <= ?',
      whereArgs: [OrderStatus.ready.value, cutoff],
      orderBy: 'updated_at ASC',
    );

    return result.map((map) => Order.fromMap(map)).toList();
  }

  /// Search orders
  Future<List<Order>> searchOrders(String query) async {
    final db = await _databaseHelper.database;

    final result = await db.query(
      'orders',
      where: 'customer_name LIKE ? OR customer_phone LIKE ? OR invoice_no LIKE ?',
      whereArgs: ['%$query%', '%$query%', '%$query%'],
      orderBy: 'created_at DESC',
    );

    return result.map((map) => Order.fromMap(map)).toList();
  }

  /// Get orders by date range
  Future<List<Order>> getOrdersByDateRange(DateTime start, DateTime end) async {
    final db = await _databaseHelper.database;

    final result = await db.query(
      'orders',
      where: 'order_date >= ? AND order_date < ?',
      whereArgs: DateFormatter.dayRangeArgs(start, end),
      orderBy: 'created_at DESC',
    );

    return result.map((map) => Order.fromMap(map)).toList();
  }

  /// Get orders by status count
  Future<Map<OrderStatus, int>> getOrderCountByStatus() async {
    final db = await _databaseHelper.database;

    final counts = <OrderStatus, int>{};
    for (final status in OrderStatus.values) {
      final result = await db.rawQuery(
        'SELECT COUNT(*) as count FROM orders WHERE status = ?',
        [status.value],
      );
      counts[status] = result.first['count'] as int;
    }

    return counts;
  }

  /// Get today's order count by status
  Future<Map<OrderStatus, int>> getTodayOrderCountByStatus() async {
    final db = await _databaseHelper.database;
    final today = DateTime.now();
    final range = DateFormatter.dayRangeArgs(today, today);

    final counts = <OrderStatus, int>{};
    for (final status in OrderStatus.values) {
      final result = await db.rawQuery(
        'SELECT COUNT(*) as count FROM orders WHERE status = ? AND created_at >= ? AND created_at < ?',
        [status.value, ...range],
      );
      counts[status] = result.first['count'] as int;
    }

    return counts;
  }

  /// Get recent orders
  Future<List<Order>> getRecentOrders({int limit = 5}) async {
    final db = await _databaseHelper.database;

    final result = await db.query(
      'orders',
      orderBy: 'created_at DESC',
      limit: limit,
    );

    return result.map((map) => Order.fromMap(map)).toList();
  }

  /// Update paid amount after payment
  Future<void> updatePaidAmount(int orderId, int newPaidAmount) async {
    final db = await _databaseHelper.database;

    await db.update(
      'orders',
      {
        'paid': newPaidAmount,
        'updated_at': DateTime.now().toIso8601String(),
      },
      where: 'id = ?',
      whereArgs: [orderId],
    );
  }
}
