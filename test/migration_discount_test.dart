import 'package:flutter_laundry_offline_app/core/constants/app_constants.dart';
import 'package:flutter_laundry_offline_app/core/utils/quantity_formatter.dart';
import 'package:flutter_laundry_offline_app/data/database/database_helper.dart';
import 'package:flutter_laundry_offline_app/data/models/order_item.dart';
import 'package:flutter_laundry_offline_app/data/repositories/order_repository.dart';
import 'package:flutter_laundry_offline_app/logic/cubits/order/order_cubit.dart';
import 'package:flutter_laundry_offline_app/logic/cubits/order/order_state.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'helpers/test_db.dart';

/// Skema versi 1 (sebelum kolom payments.change), sesuai rilis pertama kelas.
Future<void> buatDbVersi1(String path) async {
  final db = await databaseFactory.openDatabase(path,
      options: OpenDatabaseOptions(
        version: 1,
        onCreate: (db, _) async {
          await db.execute('''CREATE TABLE users (id INTEGER PRIMARY KEY AUTOINCREMENT,
            username TEXT UNIQUE NOT NULL, password_hash TEXT NOT NULL, name TEXT NOT NULL,
            role TEXT NOT NULL, is_active INTEGER DEFAULT 1, created_at TEXT, updated_at TEXT)''');
          await db.execute('''CREATE TABLE customers (id INTEGER PRIMARY KEY AUTOINCREMENT,
            name TEXT NOT NULL, phone TEXT UNIQUE, address TEXT, notes TEXT,
            total_orders INTEGER DEFAULT 0, total_spent INTEGER DEFAULT 0,
            last_order_date TEXT, created_at TEXT, updated_at TEXT)''');
          await db.execute('''CREATE TABLE services (id INTEGER PRIMARY KEY AUTOINCREMENT,
            name TEXT NOT NULL, unit TEXT NOT NULL, price INTEGER NOT NULL,
            duration_days INTEGER DEFAULT 3, is_active INTEGER DEFAULT 1, created_at TEXT)''');
          await db.execute('''CREATE TABLE orders (id INTEGER PRIMARY KEY AUTOINCREMENT,
            invoice_no TEXT UNIQUE NOT NULL, customer_id INTEGER, customer_name TEXT NOT NULL,
            customer_phone TEXT, order_date TEXT NOT NULL, due_date TEXT, status TEXT NOT NULL,
            total_items INTEGER DEFAULT 0, total_weight REAL DEFAULT 0,
            total_price INTEGER NOT NULL, paid INTEGER DEFAULT 0, notes TEXT,
            created_by INTEGER, created_at TEXT, updated_at TEXT)''');
          await db.execute('''CREATE TABLE order_items (id INTEGER PRIMARY KEY AUTOINCREMENT,
            order_id INTEGER NOT NULL, service_id INTEGER, service_name TEXT NOT NULL,
            quantity REAL NOT NULL, unit TEXT NOT NULL, price_per_unit INTEGER NOT NULL,
            subtotal INTEGER NOT NULL)''');
          await db.execute('''CREATE TABLE payments (id INTEGER PRIMARY KEY AUTOINCREMENT,
            order_id INTEGER NOT NULL, amount INTEGER NOT NULL, payment_date TEXT NOT NULL,
            payment_method TEXT NOT NULL, notes TEXT, received_by INTEGER, created_at TEXT)''');
          await db.execute('CREATE TABLE app_settings (key TEXT PRIMARY KEY, value TEXT NOT NULL)');
          await db.insert('users', {
            'username': 'owner', 'password_hash': 'x:y', 'name': 'Owner', 'role': 'owner'});
          final now = DateTime.now().toIso8601String();
          await db.insert('orders', {
            'invoice_no': 'LNDR-260101-0001', 'customer_name': 'Lama', 'order_date': now,
            'status': 'done', 'total_price': 40000, 'paid': 40000});
          await db.insert('payments', {
            'order_id': 1, 'amount': 40000, 'payment_date': now, 'payment_method': 'cash'});
        },
      ));
  await db.close();
}

void main() {
  setUp(() => setUpTestDb('migration'));

  test('upgrade dari versi 1 tidak menghapus data dan menambah kolom baru',
      () async {
    await buatDbVersi1(await DatabaseHelper.instance.databasePath);

    final db = await DatabaseHelper.instance.database;
    expect(await db.getVersion(), AppConstants.databaseVersion);
    final order = (await db.query('orders')).single;
    expect(order['invoice_no'], 'LNDR-260101-0001');
    expect(order['discount'], 0);
    expect((order['entity_uuid'] as String?)?.isNotEmpty, isTrue);
    expect((order['tracking_token'] as String?)?.isNotEmpty, isTrue);
    expect(await db.query('vouchers'), isEmpty);
    expect(await db.query('voucher_usages'), isEmpty);
    expect(await db.query('sync_queue'), isEmpty);
    final pay = (await db.query('payments')).single;
    expect(pay['amount'], 40000);
    expect(pay['change'], 0);
    final owner = (await db.query('users')).single;
    expect(owner['username'], 'owner');
    expect(owner.containsKey('last_synced_at'), isTrue);
  });

  test('order dengan diskon: total = subtotal - diskon, kembalian benar',
      () async {
    final cubit = OrderCubit();
    await cubit.createOrder(
      customerName: 'Dewi',
      items: const [
        OrderItem(orderId: 0, serviceName: 'Cuci Setrika', quantity: 3.5,
            unit: 'kg', pricePerUnit: 10000, subtotal: 35000),
        OrderItem(orderId: 0, serviceName: 'Cuci Bed Cover', quantity: 1,
            unit: 'pcs', pricePerUnit: 25000, subtotal: 25000),
      ],
      dueDate: DateTime.now().add(const Duration(days: 3)),
      discount: 5000,
      initialPayment: 100000,
    );
    expect(cubit.state, isNot(isA<OrderError>()));
    final db = await DatabaseHelper.instance.database;
    final row = (await db.query('orders')).single;
    expect(row['total_price'], 55000);
    expect(row['discount'], 5000);
    expect(row['paid'], 55000);
    expect((await db.query('payments')).single['change'], 45000);

    final order = (await OrderRepository().getOrderById(row['id'] as int))!;
    expect(order.subtotal, 60000);
    expect(order.isPaid, isTrue);
    await cubit.close();
  });

  test('diskon lebih besar dari subtotal ditolak', () async {
    final cubit = OrderCubit();
    await cubit.createOrder(
      customerName: 'Dewi',
      items: const [
        OrderItem(orderId: 0, serviceName: 'Cuci Kering', quantity: 1,
            unit: 'kg', pricePerUnit: 8000, subtotal: 8000),
      ],
      dueDate: DateTime.now(),
      discount: 9000,
    );
    expect(cubit.state, isA<OrderError>());
    final db = await DatabaseHelper.instance.database;
    expect(await db.query('orders'), isEmpty);
    await cubit.close();
  });

  test('format jumlah kiloan', () {
    expect(QuantityFormatter.withUnit(3.5, 'kg'), '3,5 kg');
    expect(QuantityFormatter.withUnit(1, 'pcs'), '1 pcs');
    expect(QuantityFormatter.format(2.25), '2,25');
  });
}
