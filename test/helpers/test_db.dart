import 'package:flutter_laundry_offline_app/core/utils/date_formatter.dart';
import 'package:flutter_laundry_offline_app/data/database/database_helper.dart';
import 'package:flutter_laundry_offline_app/data/models/order.dart';
import 'package:flutter_laundry_offline_app/data/models/order_item.dart';
import 'package:flutter_laundry_offline_app/data/models/payment.dart';
import 'package:flutter_laundry_offline_app/data/repositories/order_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// Siapkan database SQLite (ffi) baru yang kosong untuk satu file test.
/// [name] harus unik per file test karena flutter test menjalankan file paralel.
Future<void> setUpTestDb(String name) async {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;
  SharedPreferences.setMockInitialValues({});
  await DateFormatter.initialize();
  DatabaseHelper.databaseName = 'test_$name.db';
  await DatabaseHelper.instance.deleteDatabase();
}

/// Buat order sederhana langsung lewat repository.
Future<Order> buatOrder({
  int total = 50000,
  int paid = 0,
  DateTime? orderDate,
  String invoice = '',
  String nama = 'Budi Santoso',
  String? phone,
  Payment? payment,
  OrderStatus status = OrderStatus.pending,
  double qty = 5,
}) {
  final tanggal = orderDate ?? DateTime.now();
  return OrderRepository().createOrder(
    order: Order(
      invoiceNo: invoice,
      customerName: nama,
      customerPhone: phone,
      orderDate: tanggal,
      dueDate: tanggal.add(const Duration(days: 3)),
      status: status,
      totalItems: 1,
      totalWeight: qty,
      totalPrice: total,
      paid: paid,
    ),
    items: [
      OrderItem(
        orderId: 0,
        serviceId: null,
        serviceName: 'Cuci Setrika',
        quantity: qty,
        unit: 'kg',
        pricePerUnit: (total / qty).round(),
        subtotal: total,
      ),
    ],
    initialPayment: payment,
  );
}
