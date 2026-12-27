import 'package:flutter_laundry_offline_app/data/database/database_helper.dart';
import 'package:flutter_laundry_offline_app/data/database/demo_data.dart';
import 'package:flutter_laundry_offline_app/data/repositories/auth_repository.dart';
import 'package:flutter_laundry_offline_app/data/repositories/report_repository.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/test_db.dart';

void main() {
  setUp(() => setUpTestDb('demo'));

  test('tanpa --dart-define=DEMO_DATA=true tidak mengisi apa pun', () async {
    expect(DemoData.enabled, isFalse);
    expect(await DemoData.seedIfEmpty(), isFalse);
    final db = await DatabaseHelper.instance.database;
    expect(await db.query('orders'), isEmpty);
  });

  test('data demo realistis, konsisten, dan hanya diisi sekali', () async {
    expect(await DemoData.seed(), isTrue);
    expect(await DemoData.seed(), isFalse);

    final db = await DatabaseHelper.instance.database;
    final orders = await db.query('orders');
    expect(orders.length, 40);
    expect((await db.query('customers')).length, 15);
    expect(orders.map((o) => o['invoice_no']).toSet().length, 40);
    expect(orders.map((o) => o['status']).toSet(),
        containsAll(['pending', 'process', 'ready', 'done']));

    for (final o in orders) {
      final total = o['total_price'] as int;
      final paid = o['paid'] as int;
      expect(paid, inInclusiveRange(0, total));
      final items = await db.query('order_items', where: 'order_id = ?', whereArgs: [o['id']]);
      final sum = items.fold<int>(0, (a, i) => a + (i['subtotal'] as int));
      expect(sum - (o['discount'] as int), total, reason: '${o['invoice_no']}');
      final pays = await db.query('payments', where: 'order_id = ?', whereArgs: [o['id']]);
      final net = pays.fold<int>(0, (a, p) => a + (p['amount'] as int) - (p['change'] as int));
      expect(net, paid, reason: '${o['invoice_no']}');
      if (o['status'] == 'done') expect(paid, total);
    }

    final phones = (await db.query('customers')).map((c) => c['phone'] as String);
    expect(phones.every((p) => p.startsWith('0840')), isTrue);

    // Laporan 14 hari terisi
    final now = DateTime.now();
    final report = await ReportRepository()
        .getReportData(now.subtract(const Duration(days: 13)), now);
    expect(report.totalOrders, 40);
    expect(report.totalPaid, greaterThan(0));

    // Akun demo bisa login
    for (final a in DemoData.accounts) {
      final user = await AuthRepository().login(a.username, a.password);
      expect(user.username, a.username);
    }
  });

  test('tidak mengisi bila sudah ada data', () async {
    await buatOrder(invoice: 'LNDR-D-0001');
    expect(await DemoData.seed(), isFalse);
  });
}
