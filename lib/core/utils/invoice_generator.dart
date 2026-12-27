import 'package:sqflite/sqflite.dart';
import 'package:flutter_laundry_offline_app/core/constants/app_constants.dart';
import 'package:flutter_laundry_offline_app/core/utils/date_formatter.dart';
import 'package:flutter_laundry_offline_app/data/database/database_helper.dart';

class InvoiceGenerator {
  /// Generate invoice number
  /// Format: PREFIX-YYMMDD-NNNN
  /// Example: LNDR-260115-0001
  ///
  /// Dijalankan di dalam transaksi supaya dua order yang dibuat bersamaan
  /// tidak mendapat nomor yang sama.
  static Future<String> generate() async {
    final db = await DatabaseHelper.instance.database;
    return db.transaction((txn) => generateWith(txn));
  }

  /// Hitung nomor invoice berikutnya memakai [db] (database atau transaksi).
  /// Panggil di dalam transaksi yang sama dengan INSERT order.
  static Future<String> generateWith(DatabaseExecutor db, {DateTime? now}) async {
    final today = now ?? DateTime.now();
    final dateStr = DateFormatter.formatForInvoice(today);
    final todayStr = DateFormatter.formatIsoDate(today);

    // Get settings
    final settingsResult = await db.query(
      'app_settings',
      where: 'key IN (?, ?, ?)',
      whereArgs: [
        AppConstants.keyInvoicePrefix,
        AppConstants.keyLastInvoiceDate,
        AppConstants.keyLastInvoiceNumber,
      ],
    );

    final settings = Map.fromEntries(
      settingsResult.map((e) => MapEntry(e['key'] as String, e['value'] as String)),
    );

    final rawPrefix = settings[AppConstants.keyInvoicePrefix] ?? '';
    final prefix = rawPrefix.trim().isEmpty
        ? AppConstants.defaultInvoicePrefix
        : rawPrefix.trim().toUpperCase();
    final lastDate = settings[AppConstants.keyLastInvoiceDate] ?? '';
    final lastNumber =
        int.tryParse(settings[AppConstants.keyLastInvoiceNumber] ?? '0') ?? 0;

    // Same day -> increment, new day -> reset to 1
    var nextNumber = lastDate == todayStr ? lastNumber + 1 : 1;

    // Jangan pernah lebih kecil dari nomor yang sudah terpakai hari ini
    // (penghitung bisa mundur bila pengaturan diubah/diimpor).
    final base = '$prefix-$dateStr-';
    final existing = await db.rawQuery(
      'SELECT invoice_no FROM orders WHERE invoice_no LIKE ?',
      ['$base%'],
    );
    for (final row in existing) {
      final seq = int.tryParse((row['invoice_no'] as String).substring(base.length));
      if (seq != null && seq >= nextNumber) nextNumber = seq + 1;
    }

    // Update settings
    await db.rawInsert('''
      INSERT OR REPLACE INTO app_settings (key, value) VALUES (?, ?)
    ''', [AppConstants.keyLastInvoiceDate, todayStr]);

    await db.rawInsert('''
      INSERT OR REPLACE INTO app_settings (key, value) VALUES (?, ?)
    ''', [AppConstants.keyLastInvoiceNumber, nextNumber.toString()]);

    // Format: LNDR-260115-0001
    final paddedNumber = nextNumber.toString().padLeft(AppConstants.invoiceNumberLength, '0');
    return '$base$paddedNumber';
  }
  /// Validate invoice format
  static bool isValidInvoice(String invoice) {
    // Pattern: PREFIX-YYMMDD-NNNN
    final pattern = RegExp(r'^[A-Z]+-\d{6}-\d{4}$');
    return pattern.hasMatch(invoice);
  }

  /// Extract date from invoice
  static DateTime? extractDate(String invoice) {
    try {
      final parts = invoice.split('-');
      if (parts.length != 3) return null;

      final dateStr = parts[1];
      final year = 2000 + int.parse(dateStr.substring(0, 2));
      final month = int.parse(dateStr.substring(2, 4));
      final day = int.parse(dateStr.substring(4, 6));

      return DateTime(year, month, day);
    } catch (e) {
      return null;
    }
  }

  /// Extract sequence number from invoice
  static int? extractSequence(String invoice) {
    try {
      final parts = invoice.split('-');
      if (parts.length != 3) return null;
      return int.parse(parts[2]);
    } catch (e) {
      return null;
    }
  }
}
