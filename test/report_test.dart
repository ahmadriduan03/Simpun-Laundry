import 'dart:io';

import 'package:excel/excel.dart';
import 'package:flutter_laundry_offline_app/core/services/export_service.dart';
import 'package:flutter_laundry_offline_app/data/database/database_helper.dart';
import 'package:flutter_laundry_offline_app/data/models/payment.dart';
import 'package:flutter_laundry_offline_app/data/repositories/payment_repository.dart';
import 'package:flutter_laundry_offline_app/data/repositories/report_repository.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/test_db.dart';

void main() {
  setUp(() => setUpTestDb('report'));

  final now = DateTime.now();
  final today = DateTime(now.year, now.month, now.day);

  test('order di detik terakhir hari ini ikut di laporan hari ini', () async {
    // 23:59:59.500 > '...T23:59:59.000' sehingga dulu terlewat.
    await buatOrder(
      total: 20000,
      invoice: 'LNDR-A-0001',
      orderDate: today.add(const Duration(hours: 23, minutes: 59, seconds: 59, milliseconds: 500)),
    );
    final data = await ReportRepository().getReportData(today, today);
    expect(data.totalOrders, 1);
    expect(data.totalRevenue, 20000);
    final orders = await ReportRepository().getOrdersByDateRange(today, today);
    expect(orders, hasLength(1));
  });

  test('order besok tidak masuk laporan hari ini', () async {
    await buatOrder(
      total: 20000,
      invoice: 'LNDR-A-0002',
      orderDate: today.add(const Duration(days: 1)),
    );
    final data = await ReportRepository().getReportData(today, today);
    expect(data.totalOrders, 0);
  });

  test('belum dibayar = sisa tagihan order periode ini (bukan omzet - uang masuk)',
      () async {
    // Order lama (minggu lalu) dilunasi hari ini.
    final lama = await buatOrder(
      total: 40000,
      invoice: 'LNDR-A-0003',
      orderDate: today.subtract(const Duration(days: 7)),
    );
    await PaymentRepository().addPayment(Payment(
      orderId: lama.id!,
      amount: 40000,
      paymentDate: now,
      paymentMethod: PaymentMethod.cash,
    ));
    // Order hari ini belum dibayar.
    await buatOrder(total: 50000, invoice: 'LNDR-A-0004', orderDate: now);

    final data = await ReportRepository().getReportData(today, today);
    expect(data.totalRevenue, 50000);
    expect(data.totalPaid, 40000); // uang masuk hari ini
    expect(data.totalUnpaid, 50000);
  });

  test('jumlah kiloan di layanan populer tidak dibulatkan ke bawah', () async {
    await buatOrder(total: 35000, qty: 3.5, invoice: 'LNDR-A-0005', orderDate: now);
    final data = await ReportRepository().getReportData(today, today);
    expect(data.topServices.single.totalQuantity, 3.5);
  });

  test('export Excel menyimpan uang sebagai angka (bisa dijumlah)', () async {
    await buatOrder(total: 35000, qty: 3.5, invoice: 'LNDR-A-0006', orderDate: now);
    final repo = ReportRepository();
    final data = await repo.getReportData(today, today);
    final orders = await repo.getOrdersByDateRange(today, today);
    final dir = await Directory.systemTemp.createTemp('lapor');
    final path = await ExportService().exportOrdersToExcel(orders, data, directory: dir);
    final excel = Excel.decodeBytes(File(path).readAsBytesSync());
    final sheet = excel['Daftar Order'];
    final total = sheet.cell(CellIndex.indexByString('F2')).value;
    expect(total, isA<IntCellValue>());
    expect((total as IntCellValue).value, 35000);
    await DatabaseHelper.instance.close();
  });
}
