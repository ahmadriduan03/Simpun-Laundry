import 'package:flutter_laundry_offline_app/data/database/database_helper.dart';
import 'package:flutter_laundry_offline_app/data/models/order_item.dart';
import 'package:flutter_laundry_offline_app/data/models/payment.dart';
import 'package:flutter_laundry_offline_app/data/repositories/order_repository.dart';
import 'package:flutter_laundry_offline_app/data/repositories/payment_repository.dart';
import 'package:flutter_laundry_offline_app/logic/cubits/order/order_cubit.dart';
import 'package:flutter_laundry_offline_app/logic/cubits/order/order_state.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/test_db.dart';

Payment bayar(int orderId, int amount, {int change = 0}) => Payment(
      orderId: orderId,
      amount: amount,
      change: change,
      paymentDate: DateTime.now(),
      paymentMethod: PaymentMethod.cash,
    );

Future<int> omzetHariIni() => PaymentRepository().getTodayRevenue();

void main() {
  setUp(() => setUpTestDb('money'));

  test('subtotal kiloan desimal dihitung bulat tanpa pembulatan ganda', () {
    expect(OrderItem.calculateSubtotal(3.5, 10000), 35000);
    expect(OrderItem.calculateSubtotal(2.3, 7000), 16100);
    expect(OrderItem.calculateSubtotal(0.1 + 0.2, 10000), 3000);
  });

  test('pembayaran ganda (tombol ditekan dua kali) ditolak, omzet tidak dobel',
      () async {
    final order = await buatOrder(total: 50000, invoice: 'LNDR-261223-0001');
    final repo = PaymentRepository();

    await repo.addPayment(bayar(order.id!, 50000));
    // Pembayaran kedua dibuat dari layar yang masih menganggap kurang 50.000.
    await expectLater(repo.addPayment(bayar(order.id!, 50000)), throwsException);

    expect(await omzetHariIni(), 50000);
    final saved = await OrderRepository().getOrderById(order.id!);
    expect(saved!.paid, 50000);
    expect(saved.payments, hasLength(1));
  });

  test('kembalian dihitung dari sisa tagihan di database, bukan dari layar',
      () async {
    final order = await buatOrder(
      total: 30000,
      paid: 10000,
      invoice: 'LNDR-261223-0002',
      payment: bayar(0, 10000),
    );

    // Layar mengirim kembalian 0 (salah); sisa sebenarnya 20.000.
    final p = await PaymentRepository().addPayment(bayar(order.id!, 50000));

    expect(p.change, 30000);
    expect(await omzetHariIni(), 30000);
    final saved = await OrderRepository().getOrderById(order.id!);
    expect(saved!.paid, 30000);
    expect(saved.isPaid, isTrue);
  });

  test('pembayaran 0 atau negatif ditolak', () async {
    final order = await buatOrder(total: 30000, invoice: 'LNDR-261223-0003');
    await expectLater(
        PaymentRepository().addPayment(bayar(order.id!, 0)), throwsException);
    await expectLater(
        PaymentRepository().addPayment(bayar(order.id!, -5000)), throwsException);
    expect(await omzetHariIni(), 0);
  });

  test('cubit menghitung ulang subtotal & total dari qty x harga', () async {
    final cubit = OrderCubit();
    await cubit.createOrder(
      customerName: 'Sari',
      items: const [
        OrderItem(
          orderId: 0,
          serviceName: 'Cuci Setrika',
          quantity: 3.5,
          unit: 'kg',
          pricePerUnit: 10000,
          subtotal: 99, // subtotal dari layar salah
        ),
        OrderItem(
          orderId: 0,
          serviceName: 'Bed Cover',
          quantity: 1,
          unit: 'pcs',
          pricePerUnit: 25000,
          subtotal: 25000,
        ),
      ],
      dueDate: DateTime.now().add(const Duration(days: 2)),
      initialPayment: 100000,
    );
    final db = await DatabaseHelper.instance.database;
    final order = (await db.query('orders')).single;
    expect(order['total_price'], 60000);
    expect(order['paid'], 60000);
    final pay = (await db.query('payments')).single;
    expect(pay['amount'], 100000);
    expect(pay['change'], 40000);
    final items = await db.query('order_items', orderBy: 'id');
    expect(items.first['subtotal'], 35000);
    await cubit.close();
  });

  test('dua order dibuat bersamaan tidak menghasilkan nomor invoice sama',
      () async {
    final a = OrderCubit();
    final b = OrderCubit();
    Future<void> buat(OrderCubit c, String nama) => c.createOrder(
          customerName: nama,
          items: const [
            OrderItem(
              orderId: 0,
              serviceName: 'Cuci Kering',
              quantity: 2,
              unit: 'kg',
              pricePerUnit: 8000,
              subtotal: 16000,
            ),
          ],
          dueDate: DateTime.now().add(const Duration(days: 2)),
        );
    await Future.wait([buat(a, 'Andi'), buat(b, 'Rina')]);
    expect(a.state, isNot(isA<OrderError>()));
    expect(b.state, isNot(isA<OrderError>()));

    final db = await DatabaseHelper.instance.database;
    final invoices =
        (await db.query('orders')).map((e) => e['invoice_no']).toSet();
    expect(invoices, hasLength(2));
    await a.close();
    await b.close();
  });

  test('penghitung invoice ter-reset tidak membuat nomor dobel', () async {
    final cubit = OrderCubit();
    Future<void> buat() => cubit.createOrder(
          customerName: 'Andi',
          items: const [
            OrderItem(
              orderId: 0,
              serviceName: 'Cuci Kering',
              quantity: 2,
              unit: 'kg',
              pricePerUnit: 8000,
              subtotal: 16000,
            ),
          ],
          dueDate: DateTime.now().add(const Duration(days: 2)),
        );
    await buat();
    final db = await DatabaseHelper.instance.database;
    // Penghitung kembali ke 0 (mis. pengaturan diubah/diimpor).
    await db.update('app_settings', {'value': '0'},
        where: 'key = ?', whereArgs: ['last_invoice_number']);
    await buat();
    expect(cubit.state, isNot(isA<OrderError>()));
    final invoices = (await db.query('orders')).map((e) => e['invoice_no']);
    expect(invoices.toSet(), hasLength(2));
    await cubit.close();
  });

  test('order yang sudah dibayar tidak bisa dihapus (uang tidak hilang)',
      () async {
    final order = await buatOrder(
      total: 30000,
      paid: 30000,
      invoice: 'LNDR-261223-0009',
      payment: bayar(0, 30000),
    );
    await expectLater(OrderRepository().deleteOrder(order.id!), throwsException);
    expect(await omzetHariIni(), 30000);
  });

  test('hapus order belum dibayar mengembalikan statistik pelanggan', () async {
    final order = await buatOrder(
      total: 30000,
      invoice: 'LNDR-261223-0010',
      phone: '084011112222',
    );
    final db = await DatabaseHelper.instance.database;
    expect((await db.query('customers')).single['total_orders'], 1);
    await OrderRepository().deleteOrder(order.id!);
    final c = (await db.query('customers')).single;
    expect(c['total_orders'], 0);
    expect(c['total_spent'], 0);
  });
}
