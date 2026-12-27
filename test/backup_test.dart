import 'dart:io';

import 'package:flutter_laundry_offline_app/core/services/backup_service.dart';
import 'package:flutter_laundry_offline_app/data/database/database_helper.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'helpers/test_db.dart';

void main() {
  late Directory dir;
  late BackupService service;

  setUp(() async {
    await setUpTestDb('backup');
    dir = await Directory.systemTemp.createTemp('backup_test');
    service = BackupService(backupDirectory: dir);
  });

  Future<int> jumlahOrder() async {
    final db = await DatabaseHelper.instance.database;
    return (await db.rawQuery('SELECT COUNT(*) c FROM orders')).first['c'] as int;
  }

  test('backup berisi data dan bisa dipulihkan setelah data berubah', () async {
    await buatOrder(invoice: 'LNDR-B-0001');
    await buatOrder(invoice: 'LNDR-B-0002');

    final info = await service.createBackup();
    expect(info.orders, 2);
    expect(info.users, greaterThan(0));
    expect(await service.listBackups(), hasLength(1));

    // Data berubah setelah backup.
    await buatOrder(invoice: 'LNDR-B-0003');
    expect(await jumlahOrder(), 3);

    final restored = await service.restore(info.file);
    expect(restored.orders, 2);
    expect(await jumlahOrder(), 2);
  });

  test('file bukan database ditolak dan database aktif tidak berubah', () async {
    await buatOrder(invoice: 'LNDR-B-0010');
    final palsu = File('${dir.path}/laundry-backup-palsu.db')
      ..writeAsStringSync('ini bukan database ' * 20);

    await expectLater(service.restore(palsu), throwsException);
    expect(await jumlahOrder(), 1);
  });

  test('database SQLite lain (tabel tidak lengkap) ditolak', () async {
    await buatOrder(invoice: 'LNDR-B-0020');
    final other = File('${dir.path}/lain.db');
    final db = await databaseFactory.openDatabase(other.path);
    await db.execute('CREATE TABLE catatan (id INTEGER PRIMARY KEY, isi TEXT)');
    await db.insert('catatan', {'isi': 'x' * 200});
    await db.close();

    await expectLater(service.restore(other), throwsException);
    expect(await jumlahOrder(), 1);
  });

  test('file backup terpotong (rusak) ditolak, database aktif tetap utuh',
      () async {
    await buatOrder(invoice: 'LNDR-B-0030');
    final info = await service.createBackup();
    final bytes = info.file.readAsBytesSync();
    final rusak = File('${dir.path}/laundry-backup-rusak.db')
      ..writeAsBytesSync(bytes.sublist(0, bytes.length ~/ 2));

    await expectLater(service.restore(rusak), throwsException);
    expect(await jumlahOrder(), 1);
    // Database masih bisa dipakai menulis.
    await buatOrder(invoice: 'LNDR-B-0031');
    expect(await jumlahOrder(), 2);
  });
}
