import 'dart:io';

import 'package:intl/intl.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart' show SharePlus, ShareParams, XFile;
import 'package:sqflite/sqflite.dart';
import 'package:flutter_laundry_offline_app/core/constants/app_constants.dart';
import 'package:flutter_laundry_offline_app/core/services/tracking_sync_service.dart';
import 'package:flutter_laundry_offline_app/data/database/database_helper.dart';

/// Ringkasan isi file backup (untuk ditampilkan sebelum dipulihkan).
class BackupInfo {
  final File file;
  final DateTime modified;
  final int sizeBytes;
  final int orders;
  final int customers;
  final int users;

  const BackupInfo({
    required this.file,
    required this.modified,
    required this.sizeBytes,
    required this.orders,
    required this.customers,
    required this.users,
  });

  String get name => p.basename(file.path);
}

/// Backup & restore database SQLite (file utuh).
///
/// - Backup: database ditutup dulu supaya file konsisten, disalin, lalu
///   salinan diperiksa (bisa dibuka, tabel lengkap, ada owner). Backup yang
///   tidak lolos dihapus dan dilaporkan gagal (tidak diam-diam kosong).
/// - Restore: file diperiksa dulu (header SQLite, integrity_check, tabel,
///   owner aktif, versi tidak lebih baru dari aplikasi), disalin ke file
///   sementara, lalu menggantikan database dengan rename. Database lama
///   disimpan sebagai `.sebelum-pulih` dan dipakai lagi bila gagal, sehingga
///   tidak pernah tersisa database setengah jadi.
class BackupService {
  BackupService({DatabaseHelper? databaseHelper, Directory? backupDirectory})
      : _db = databaseHelper ?? DatabaseHelper.instance,
        _backupDirectory = backupDirectory;

  final DatabaseHelper _db;
  final Directory? _backupDirectory;

  static const List<String> requiredTables = [
    'users',
    'customers',
    'services',
    'orders',
    'order_items',
    'payments',
    'app_settings',
  ];

  static const String filePrefix = 'laundry-backup-';

  Future<Directory> backupDirectory() async {
    final base = _backupDirectory ??
        Directory(p.join(
          (await getExternalStorageDirectory() ??
                  await getApplicationDocumentsDirectory())
              .path,
          'backup',
        ));
    if (!await base.exists()) await base.create(recursive: true);
    return base;
  }

  /// Buat file backup baru. Melempar Exception bila gagal/isi tidak valid.
  Future<BackupInfo> createBackup({DateTime? now}) async {
    await TrackingSyncService.pauseBackgroundSync();
    final dbPath = await _db.databasePath;
    final source = File(dbPath);

    try {
      // Pastikan database sudah ada & berisi (buka sekali bila belum).
      await _db.database;
      // Tutup supaya semua perubahan tertulis ke file utama.
      await _db.close();

      final dir = await backupDirectory();
      final stamp = DateFormat('yyyyMMdd-HHmmss').format(now ?? DateTime.now());
      final target = File(p.join(dir.path, '$filePrefix$stamp.db'));

      try {
        if (!await source.exists()) {
          throw Exception('Database belum ada, tidak ada yang bisa di-backup');
        }
        await source.copy(target.path);
        final info = await inspect(target);
        if (info.users == 0) {
          throw Exception('Backup kosong (tidak ada akun pengguna)');
        }
        return info;
      } catch (e) {
        if (await target.exists()) await target.delete();
        rethrow;
      } finally {
        // Buka lagi database untuk aplikasi.
        await _db.database;
      }
    } finally {
      TrackingSyncService.resumeBackgroundSync();
    }
  }

  /// Daftar file backup, terbaru di atas.
  Future<List<File>> listBackups() async {
    final dir = await backupDirectory();
    final files = await dir
        .list()
        .where((e) =>
            e is File &&
            p.basename(e.path).startsWith(filePrefix) &&
            e.path.endsWith('.db'))
        .cast<File>()
        .toList();
    files.sort((a, b) => b.path.compareTo(a.path));
    return files;
  }

  /// Periksa file backup tanpa mengubah apa pun. Melempar Exception bila
  /// file bukan backup aplikasi ini yang sehat.
  Future<BackupInfo> inspect(File file) async {
    if (!await file.exists()) {
      throw Exception('File backup tidak ditemukan');
    }
    final size = await file.length();
    if (size < 100) {
      throw Exception('File bukan backup database yang valid');
    }

    final raf = await file.open();
    final header = await raf.read(16);
    await raf.close();
    if (String.fromCharCodes(header) != 'SQLite format 3\u0000') {
      throw Exception('File bukan backup database yang valid');
    }

    Database? db;
    try {
      db = await databaseFactory.openDatabase(
        file.path,
        options: OpenDatabaseOptions(readOnly: true, singleInstance: false),
      );

      final integrity = await db.rawQuery('PRAGMA integrity_check');
      if (integrity.isEmpty || integrity.first.values.first != 'ok') {
        throw Exception('File backup rusak');
      }

      final version = await db.getVersion();
      if (version > AppConstants.databaseVersion) {
        throw Exception(
            'Backup dibuat oleh versi aplikasi yang lebih baru. Perbarui aplikasi dulu.');
      }

      final tables = (await db.rawQuery(
              "SELECT name FROM sqlite_master WHERE type = 'table'"))
          .map((r) => r['name'] as String)
          .toSet();
      final missing = requiredTables.where((t) => !tables.contains(t)).toList();
      if (missing.isNotEmpty) {
        throw Exception('Bukan backup aplikasi laundry ini (tabel tidak lengkap)');
      }

      final owners = Sqflite.firstIntValue(await db.rawQuery(
              "SELECT COUNT(*) FROM users WHERE role = 'owner' AND is_active = 1")) ??
          0;
      if (owners == 0) {
        throw Exception('Backup tidak memiliki akun owner aktif');
      }

      Future<int> count(String table) async =>
          Sqflite.firstIntValue(await db!.rawQuery('SELECT COUNT(*) FROM $table')) ?? 0;

      return BackupInfo(
        file: file,
        modified: await file.lastModified(),
        sizeBytes: size,
        orders: await count('orders'),
        customers: await count('customers'),
        users: await count('users'),
      );
    } on DatabaseException {
      throw Exception('File backup rusak atau bukan database');
    } finally {
      await db?.close();
    }
  }

  /// Ganti database aktif dengan isi [file]. Setelah berhasil, pengguna
  /// harus login ulang (id pengguna bisa berbeda).
  Future<BackupInfo> restore(File file) async {
    // 1. Validasi file asli dulu, sebelum menyentuh database aktif.
    await inspect(file);

    final dbPath = await _db.databasePath;
    final tmp = File('$dbPath.pulih-tmp');
    final previous = File('$dbPath.sebelum-pulih');

    // 2. Salin ke file sementara di folder database lalu periksa lagi
    //    (memastikan salinan utuh).
    if (await tmp.exists()) await tmp.delete();
    await file.copy(tmp.path);
    try {
      await inspect(tmp);
    } catch (_) {
      if (await tmp.exists()) await tmp.delete();
      rethrow;
    }

    // 3. Tukar file: database lama disimpan dulu (jeda sync latar belakang agar DB tidak terbuka di tengah proses).
    await TrackingSyncService.pauseBackgroundSync();
    try {
      await _db.close();
      final current = File(dbPath);
      if (await previous.exists()) await previous.delete();
      if (await current.exists()) await current.rename(previous.path);
      for (final suffix in ['-journal', '-wal', '-shm']) {
        final f = File('$dbPath$suffix');
        if (await f.exists()) await f.delete();
      }

      try {
        await tmp.rename(dbPath);
        // 4. Buka (migrasi otomatis bila backup dari versi lama).
        await _db.database;
        return await inspect(File(dbPath));
      } catch (e) {
        // Gagal -> kembalikan database lama utuh.
        await _db.close();
        final broken = File(dbPath);
        if (await broken.exists()) await broken.delete();
        if (await previous.exists()) await previous.rename(dbPath);
        if (await tmp.exists()) await tmp.delete();
        await _db.database;
        throw Exception('Pemulihan gagal, data lama dikembalikan: '
            '${e.toString().replaceAll('Exception: ', '')}');
      }
    } finally {
      TrackingSyncService.resumeBackgroundSync();
    }
  }

  /// Bagikan file backup (Google Drive, WhatsApp, dll.) supaya ada salinan
  /// di luar HP.
  Future<void> share(File file) async {
    await SharePlus.instance.share(
      ShareParams(files: [XFile(file.path)], text: 'Backup data laundry'),
    );
  }
}
