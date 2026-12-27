import 'dart:convert';

import 'package:flutter_laundry_offline_app/core/services/laundry_print.dart';
import 'package:flutter_laundry_offline_app/core/services/printer_service.dart';
import 'package:flutter_laundry_offline_app/data/models/order.dart';
import 'package:flutter_laundry_offline_app/data/models/order_item.dart';
import 'package:flutter_laundry_offline_app/data/models/payment.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/test_db.dart';

Order contohOrder({String nama = 'Budi Santoso', String? notes}) {
  final now = DateTime(2026, 12, 23, 10, 15);
  return Order(
    id: 1,
    invoiceNo: 'LNDR-261223-0001',
    customerName: nama,
    customerPhone: '084012345678',
    orderDate: now,
    createdAt: now,
    dueDate: now.add(const Duration(days: 3)),
    totalPrice: 55000,
    discount: 5000,
    paid: 55000,
    notes: notes,
    items: const [
      OrderItem(orderId: 1, serviceName: 'Cuci Setrika', quantity: 3.5,
          unit: 'kg', pricePerUnit: 10000, subtotal: 35000),
      OrderItem(orderId: 1, serviceName: 'Cuci Bed Cover', quantity: 1,
          unit: 'pcs', pricePerUnit: 25000, subtotal: 25000),
    ],
    payments: [
      Payment(orderId: 1, amount: 100000, change: 45000,
          paymentDate: now, paymentMethod: PaymentMethod.cash),
    ],
  );
}

/// Ambil teks yang bisa dibaca dari byte ESC/POS (buang kode kontrol).
String teks(List<int> bytes) =>
    latin1.decode(bytes.map((b) => b < 32 && b != 10 ? 32 : b).toList());

void main() {
  setUp(() => setUpTestDb('printer'));

  test('struk 58mm: kiloan desimal, subtotal, diskon, kembalian', () async {
    final bytes = await LaundryPrint.instance.printOrderReceipt(contohOrder());
    final t = teks(bytes);
    expect(t, contains('3,5 kg'));
    expect(t, isNot(contains('4 kg')));
    expect(t, contains('Diskon'));
    expect(t, contains('Bayar'));
    expect(t, contains('Kembalian'));
    expect(t, contains('45.000'));
    expect(t, contains('LUNAS'));
  });

  test('nama/catatan dengan emoji atau huruf non-Latin tidak membuat cetak gagal',
      () async {
    final bytes = await LaundryPrint.instance.printOrderReceipt(
      contohOrder(nama: 'Siti 😊 Ńürhalizá', notes: 'Jangan dilipat 🙏 — pisah warna'),
    );
    expect(bytes, isNotEmpty);
  });

  test('cetak tanpa printer memberi pesan jelas, bukan error plugin', () async {
    PrinterService.pluginTimeout = const Duration(milliseconds: 200);
    SharedPreferences.setMockInitialValues({
      'printer_mac': '00:11:22:33:44:55',
      'printer_name': 'RPP02',
    });
    await expectLater(
      PrinterService().printReceipt(contohOrder()),
      throwsA(predicate((e) => e.toString().contains('Printer tidak terhubung'))),
    );
  });
}
