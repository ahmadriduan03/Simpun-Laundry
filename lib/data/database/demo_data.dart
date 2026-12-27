import 'dart:math';

import 'package:sqflite/sqflite.dart';
import 'package:flutter_laundry_offline_app/core/constants/app_constants.dart';
import 'package:flutter_laundry_offline_app/core/utils/date_formatter.dart';
import 'package:flutter_laundry_offline_app/core/utils/password_helper.dart';
import 'package:flutter_laundry_offline_app/data/database/database_helper.dart';
import 'package:flutter_laundry_offline_app/data/models/order_item.dart';

/// Akun demo yang ditampilkan di layar login.
class DemoAccount {
  final String label;
  final String username;
  final String password;
  const DemoAccount(this.label, this.username, this.password);
}

/// Data contoh untuk demo/kelas. Aktif hanya bila dibangun dengan
/// `--dart-define=DEMO_DATA=true`; tanpa itu aplikasi sama dengan versi kelas.
///
/// Semua nama, nomor HP (awalan 0840, bukan nomor seluler aktif) dan alamat
/// adalah fiktif.
class DemoData {
  DemoData._();

  static const bool enabled = bool.fromEnvironment('DEMO_DATA');

  static const List<DemoAccount> accounts = [
    DemoAccount('Owner', AppConstants.defaultOwnerUsername,
        AppConstants.defaultOwnerPassword),
    DemoAccount('Kasir', 'kasir', 'kasir123'),
  ];

  static const String _seededKey = 'demo_seeded';

  static const List<String> _names = [
    'Budi Santoso', 'Siti Rahmawati', 'Andi Pratama', 'Dewi Lestari',
    'Rudi Hartono', 'Rina Wulandari', 'Agus Setiawan', 'Maya Anggraini',
    'Hendra Gunawan', 'Lina Marlina', 'Fajar Nugroho', 'Ayu Kartika',
    'Joko Susilo', 'Nur Aisyah', 'Bayu Saputra',
  ];

  static const List<String> _streets = [
    'Jl. Kaliurang Km 5', 'Jl. Palagan Tentara Pelajar', 'Jl. Monjali',
    'Jl. Gejayan', 'Jl. Seturan Raya', 'Perum Griya Asri Blok C',
  ];

  static const List<String> _notes = [
    'Pisahkan baju putih',
    'Jangan pakai pewangi',
    'Lipat rapi, tanpa hanger',
    'Ada noda di kemeja biru',
    'Setrika agak tipis',
  ];

  /// Isi data contoh bila database masih kosong (belum ada order/pelanggan)
  /// dan belum pernah diisi. Mengembalikan true bila data diisi.
  static Future<bool> seedIfEmpty({DateTime? now}) async {
    if (!enabled) return false;
    return seed(now: now);
  }

  /// Isi data contoh tanpa memeriksa [enabled] (dipakai test).
  static Future<bool> seed({DateTime? now}) async {
    final db = await DatabaseHelper.instance.database;

    final seeded = await db.query('app_settings',
        where: 'key = ?', whereArgs: [_seededKey]);
    if (seeded.isNotEmpty) return false;
    final orders = Sqflite.firstIntValue(
            await db.rawQuery('SELECT COUNT(*) FROM orders')) ??
        0;
    final customers = Sqflite.firstIntValue(
            await db.rawQuery('SELECT COUNT(*) FROM customers')) ??
        0;
    if (orders > 0 || customers > 0) return false;

    final today = now ?? DateTime.now();
    final rnd = Random(20261223);

    await db.transaction((txn) async {
      // Pengaturan laundry
      final settings = {
        AppConstants.keyLaundryName: 'Laundry Bersih Ceria',
        AppConstants.keyLaundryAddress: 'Jl. Kaliurang Km 7 No. 12, Sleman',
        AppConstants.keyLaundryPhone: '084012340000',
        _seededKey: today.toIso8601String(),
      };
      for (final e in settings.entries) {
        await txn.insert('app_settings', {'key': e.key, 'value': e.value},
            conflictAlgorithm: ConflictAlgorithm.replace);
      }

      // Akun kasir demo
      final kasir = accounts[1];
      final existingKasir = await txn.query('users',
          where: 'username = ?', whereArgs: [kasir.username]);
      if (existingKasir.isEmpty) {
        await txn.insert('users', {
          'username': kasir.username,
          'password_hash': PasswordHelper.hashPassword(kasir.password),
          'name': 'Rina (Kasir)',
          'role': 'kasir',
          'is_active': 1,
          'created_at': today.toIso8601String(),
          'updated_at': today.toIso8601String(),
        });
      }
      final owner = (await txn.query('users',
              where: "role = 'owner'", orderBy: 'id', limit: 1))
          .first['id'] as int;
      final kasirId = (await txn.query('users',
              where: 'username = ?', whereArgs: [kasir.username]))
          .first['id'] as int;

      // Layanan tambahan
      final extraServices = [
        {'name': 'Cuci Setrika Express (1 hari)', 'unit': 'kg', 'price': 15000, 'duration_days': 1},
        {'name': 'Cuci Jas', 'unit': 'pcs', 'price': 30000, 'duration_days': 3},
        {'name': 'Cuci Sepatu', 'unit': 'pcs', 'price': 35000, 'duration_days': 3},
      ];
      for (final s in extraServices) {
        await txn.insert('services', {...s, 'is_active': 1});
      }
      final services = await txn.query('services', where: 'is_active = 1');
      final kiloan = services.where((s) => s['unit'] == 'kg').toList();
      final satuan = services.where((s) => s['unit'] == 'pcs').toList();

      // Pelanggan
      final customerIds = <int>[];
      for (var i = 0; i < _names.length; i++) {
        final phone = '0840${(11110000 + i * 137 + 2026).toString()}';
        final created = today.subtract(Duration(days: 30 + i));
        customerIds.add(await txn.insert('customers', {
          'name': _names[i],
          'phone': phone,
          'address': '${_streets[i % _streets.length]} No. ${i + 3}',
          'total_orders': 0,
          'total_spent': 0,
          'created_at': created.toIso8601String(),
          'updated_at': created.toIso8601String(),
        }));
      }

      // Order 14 hari terakhir (±40)
      final perDay = <String, int>{};
      final todayStart = DateTime(today.year, today.month, today.day);
      final stats = <int, List<int>>{}; // id -> [orders, spent]
      final lastOrder = <int, DateTime>{};
      var lastInvoiceToday = 0;

      for (var n = 0; n < 40; n++) {
        final daysAgo = 13 - (n * 14 ~/ 40);
        var orderDate = todayStart
            .subtract(Duration(days: daysAgo))
            .add(Duration(hours: 8 + rnd.nextInt(11), minutes: rnd.nextInt(60)));
        if (orderDate.isAfter(today)) {
          orderDate = today.subtract(Duration(minutes: 5 + rnd.nextInt(90)));
        }
        final ci = rnd.nextInt(customerIds.length);
        final customerId = customerIds[ci];

        // Item: kiloan 1,5–6 kg (+ kadang satuan)
        final items = <Map<String, Object?>>[];
        final k = kiloan[rnd.nextInt(kiloan.length)];
        final kg = (3 + rnd.nextInt(10)) / 2; // 1,5 .. 6
        items.add({
          'service_id': k['id'],
          'service_name': k['name'],
          'quantity': kg,
          'unit': 'kg',
          'price_per_unit': k['price'],
          'subtotal': OrderItem.calculateSubtotal(kg, k['price'] as int),
        });
        if (rnd.nextInt(3) == 0) {
          final s = satuan[rnd.nextInt(satuan.length)];
          final qty = 1 + rnd.nextInt(2);
          items.add({
            'service_id': s['id'],
            'service_name': s['name'],
            'quantity': qty.toDouble(),
            'unit': 'pcs',
            'price_per_unit': s['price'],
            'subtotal': (s['price'] as int) * qty,
          });
        }
        final subtotal = items.fold<int>(0, (a, i) => a + (i['subtotal'] as int));
        final discount = rnd.nextInt(8) == 0 ? 5000 : 0;
        final total = subtotal - discount;

        final maxDuration = items
            .map((i) => services.firstWhere((s) => s['id'] == i['service_id'])['duration_days'] as int)
            .reduce(max);
        final dueDate = DateTime(orderDate.year, orderDate.month,
            orderDate.day + maxDuration, 17);

        // Status menurut umur order
        String status;
        if (daysAgo >= 5) {
          status = 'done';
        } else if (daysAgo >= 3) {
          status = rnd.nextBool() ? 'done' : 'ready';
        } else if (daysAgo >= 1) {
          status = ['process', 'ready', 'process'][rnd.nextInt(3)];
        } else {
          status = (n == 39 || rnd.nextBool()) ? 'pending' : 'process';
        }

        // Pembayaran: selesai = lunas; lainnya lunas / DP / belum
        final payments = <Map<String, Object?>>[];
        final method = ['cash', 'cash', 'cash', 'transfer', 'qris'][rnd.nextInt(5)];
        final cashier = rnd.nextBool() ? owner : kasirId;
        int paid = 0;
        if (status == 'done') {
          final r = rnd.nextInt(3);
          if (r == 0) {
            // DP saat antar, pelunasan saat ambil
            final dp = (total ~/ 2) ~/ 1000 * 1000;
            payments.add(_pay(dp, 0, orderDate, method, cashier));
            final pickup = orderDate.add(Duration(days: maxDuration, hours: 2));
            payments.add(_pay(total - dp, 0,
                pickup.isAfter(today) ? today : pickup, 'cash', cashier));
          } else {
            final cash = method == 'cash' ? _roundUp(total) : total;
            payments.add(_pay(cash, cash - total, orderDate, method, cashier));
          }
          paid = total;
        } else {
          final r = rnd.nextInt(3);
          if (r == 0) {
            final cash = method == 'cash' ? _roundUp(total) : total;
            payments.add(_pay(cash, cash - total, orderDate, method, cashier));
            paid = total;
          } else if (r == 1) {
            final dp = (total ~/ 2) ~/ 1000 * 1000;
            if (dp > 0) {
              payments.add(_pay(dp, 0, orderDate, method, cashier));
              paid = dp;
            }
          }
        }

        // Nomor invoice per hari
        final dayKey = DateFormatter.formatForInvoice(orderDate);
        final seq = (perDay[dayKey] ?? 0) + 1;
        perDay[dayKey] = seq;
        if (DateFormatter.formatIsoDate(orderDate) ==
            DateFormatter.formatIsoDate(today)) {
          lastInvoiceToday = seq;
        }
        final invoice =
            '${AppConstants.defaultInvoicePrefix}-$dayKey-${seq.toString().padLeft(AppConstants.invoiceNumberLength, '0')}';

        final updated = status == 'pending'
            ? orderDate
            : orderDate.add(Duration(hours: 4 + rnd.nextInt(24)));
        final orderId = await txn.insert('orders', {
          'invoice_no': invoice,
          'customer_id': customerId,
          'customer_name': _names[ci],
          'customer_phone': '0840${(11110000 + ci * 137 + 2026)}',
          'order_date': orderDate.toIso8601String(),
          'due_date': dueDate.toIso8601String(),
          'status': status,
          'total_items': items.length,
          'total_weight': kg,
          'total_price': total,
          'discount': discount,
          'paid': paid,
          'notes': rnd.nextInt(4) == 0 ? _notes[rnd.nextInt(_notes.length)] : null,
          'created_by': cashier,
          'created_at': orderDate.toIso8601String(),
          'updated_at': (updated.isAfter(today) ? today : updated).toIso8601String(),
        });
        for (final item in items) {
          await txn.insert('order_items', {...item, 'order_id': orderId});
        }
        for (final p in payments) {
          await txn.insert('payments', {...p, 'order_id': orderId});
        }

        final st = stats.putIfAbsent(customerId, () => [0, 0]);
        st[0] += 1;
        st[1] += total;
        if (lastOrder[customerId] == null || orderDate.isAfter(lastOrder[customerId]!)) {
          lastOrder[customerId] = orderDate;
        }
      }

      for (final e in stats.entries) {
        await txn.update(
          'customers',
          {
            'total_orders': e.value[0],
            'total_spent': e.value[1],
            'last_order_date': lastOrder[e.key]!.toIso8601String(),
          },
          where: 'id = ?',
          whereArgs: [e.key],
        );
      }

      // Lanjutkan penomoran invoice hari ini
      await txn.insert('app_settings', {
        'key': AppConstants.keyLastInvoiceDate,
        'value': DateFormatter.formatIsoDate(today),
      }, conflictAlgorithm: ConflictAlgorithm.replace);
      await txn.insert('app_settings', {
        'key': AppConstants.keyLastInvoiceNumber,
        'value': lastInvoiceToday.toString(),
      }, conflictAlgorithm: ConflictAlgorithm.replace);
    });

    return true;
  }

  static Map<String, Object?> _pay(
      int amount, int change, DateTime date, String method, int receivedBy) {
    return {
      'amount': amount,
      'change': change,
      'payment_date': date.toIso8601String(),
      'payment_method': method,
      'received_by': receivedBy,
      'created_at': date.toIso8601String(),
    };
  }

  /// Uang tunai yang biasa diserahkan pelanggan (dibulatkan ke 10rb/50rb).
  static int _roundUp(int total) {
    if (total % 10000 == 0) return total;
    final to10 = (total ~/ 10000 + 1) * 10000;
    final to50 = (total ~/ 50000 + 1) * 50000;
    return total > 40000 ? to50 : to10;
  }
}
