import 'dart:convert';
import 'dart:io';

import 'package:flutter_laundry_offline_app/core/constants/app_constants.dart';
import 'package:flutter_laundry_offline_app/core/utils/uuid_helper.dart';
import 'package:flutter_laundry_offline_app/data/database/database_helper.dart';
import 'package:flutter_laundry_offline_app/data/models/order.dart';
import 'package:flutter_laundry_offline_app/data/repositories/settings_repository.dart';

/// Layanan sinkronisasi ringan Fase B Tahap 1 (tanpa dependensi pub baru).
/// Menggunakan dart:io HttpClient dengan timeout singkat 5 detik agar
/// alur kasir offline tidak pernah terganggu.
class TrackingSyncService {
  static final TrackingSyncService _instance = TrackingSyncService._internal();
  factory TrackingSyncService() => _instance;
  TrackingSyncService._internal();

  final SettingsRepository _settingsRepository = SettingsRepository();
  final DatabaseHelper _dbHelper = DatabaseHelper.instance;

  static const Duration _timeout = Duration(seconds: 5);
  static bool _bgSyncRunning = false;
  static bool _bgSyncPending = false;
  static bool _proSyncActive = false;
  static int _pauseCount = 0;
  static Future<void>? _activeBgFuture;

  /// Jeda sementara sinkronisasi latar belakang (misal saat backup/restore
  /// menutup & memindahkan file SQLite) dan tunggu pekerjaan aktif selesai.
  static Future<void> pauseBackgroundSync() async {
    _pauseCount++;
    _bgSyncPending = false;
    final running = _activeBgFuture;
    if (running != null) {
      try {
        await running;
      } catch (_) {}
    }
  }

  /// Lanjutkan kembali sinkronisasi latar belakang setelah backup/restore selesai.
  static void resumeBackgroundSync() {
    if (_pauseCount > 0) _pauseCount--;
  }

  /// Jalankan sinkronisasi otomatis di latar belakang tanpa memblokir UI kasir.
  /// Aman dipanggil berulang kali: di paket Free / offline / unit test langsung
  /// berhenti secara sinkron tanpa membuka SQLite.
  void triggerBackgroundSync({bool refreshPlan = false}) {
    if (_pauseCount > 0) return;
    if (!refreshPlan && !_proSyncActive) return;
    if (_bgSyncRunning) {
      _bgSyncPending = true;
      return;
    }
    _bgSyncRunning = true;
    final future = Future<void>(() async {
      try {
        if (_pauseCount > 0) return;
        if (refreshPlan) {
          await syncNow();
        } else {
          final settings = await _settingsRepository.getAllSettings();
          final enabled = settings[AppConstants.keySyncEnabled] == '1';
          final plan = settings[AppConstants.keyCloudPlan] ?? 'free';
          final storeKey = (settings[AppConstants.keyStoreKey] ?? '').trim();
          _proSyncActive = enabled && plan == 'pro' && storeKey.isNotEmpty;
          if (_proSyncActive && _pauseCount == 0) {
            await pushOperationalUpdates();
            if (_pauseCount == 0) {
              await pullFromCloud();
            }
          }
        }
      } catch (_) {
        // Offline / jaringan tidak tersedia: abaikan agar alur kasir tetap lancar.
      } finally {
        _bgSyncRunning = false;
        _activeBgFuture = null;
        if (_bgSyncPending && _pauseCount == 0 && _proSyncActive) {
          _bgSyncPending = false;
          triggerBackgroundSync(refreshPlan: false);
        } else {
          _bgSyncPending = false;
        }
      }
    });
    _activeBgFuture = future;
  }

  String _normalizeBaseUrl(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return '';
    return trimmed.endsWith('/') ? trimmed.substring(0, trimmed.length - 1) : trimmed;
  }

  /// Pastikan semua timestamp yang dikirim ke Go API berbentuk RFC3339 UTC valid (berakhiran Z).
  String _toUtcIso(dynamic raw, {DateTime? fallback}) {
    final str = (raw ?? '').toString().trim();
    if (str.isNotEmpty) {
      final normalized =
          str.contains(' ') && !str.contains('T') ? str.replaceFirst(' ', 'T') : str;
      final parsed = DateTime.tryParse(normalized);
      if (parsed != null) return parsed.toUtc().toIso8601String();
    }
    return (fallback ?? DateTime.now()).toUtc().toIso8601String();
  }

  String? _toUtcIsoOrNull(dynamic raw) {
    final str = (raw ?? '').toString().trim();
    if (str.isEmpty) return null;
    final normalized =
        str.contains(' ') && !str.contains('T') ? str.replaceFirst(' ', 'T') : str;
    final parsed = DateTime.tryParse(normalized);
    return parsed?.toUtc().toIso8601String();
  }

  /// Konversi timestamp server (UTC) ke waktu lokal perangkat tanpa suffix Z,
  /// agar query SQLite DATE(...) & dayRangeArgs(...) akurat untuk WIB/WITA/WIT.
  String _toLocalIso(dynamic raw, {DateTime? fallback}) {
    final str = (raw ?? '').toString().trim();
    if (str.isNotEmpty) {
      final normalized =
          str.contains(' ') && !str.contains('T') ? str.replaceFirst(' ', 'T') : str;
      final parsed = DateTime.tryParse(normalized);
      if (parsed != null) return parsed.toLocal().toIso8601String();
    }
    return (fallback ?? DateTime.now()).toLocal().toIso8601String();
  }

  String? _toLocalIsoOrNull(dynamic raw) {
    final str = (raw ?? '').toString().trim();
    if (str.isEmpty) return null;
    final normalized =
        str.contains(' ') && !str.contains('T') ? str.replaceFirst(' ', 'T') : str;
    final parsed = DateTime.tryParse(normalized);
    return parsed?.toLocal().toIso8601String();
  }

  /// Validasi store_key ke GET /api/v1/sync/whoami dan simpan identitas cabang + status paket.
  Future<Map<String, dynamic>> verifyAndSaveStoreKey({
    String? apiBaseUrl,
    String? trackBaseUrl,
    required String storeKey,
    bool overwriteOutletProfile = true,
  }) async {
    final cleanApi = _normalizeBaseUrl(apiBaseUrl ?? '').isNotEmpty
        ? _normalizeBaseUrl(apiBaseUrl!)
        : AppConstants.defaultApiBaseUrl;
    final cleanTrack = _normalizeBaseUrl(trackBaseUrl ?? '').isNotEmpty
        ? _normalizeBaseUrl(trackBaseUrl!)
        : AppConstants.defaultTrackBaseUrl;
    final cleanKey = storeKey.trim();

    if (cleanKey.isEmpty) {
      throw Exception('Store Key cabang wajib diisi');
    }

    final uri = Uri.parse('$cleanApi/api/v1/sync/whoami');
    final client = HttpClient()..connectionTimeout = _timeout;
    try {
      final request = await client.getUrl(uri).timeout(_timeout);
      request.headers.set('x-store-key', cleanKey);
      request.headers.set('Accept', 'application/json');

      final response = await request.close().timeout(_timeout);
      final body = await response.transform(utf8.decoder).join();
      Map<String, dynamic> data;
      try {
        final decoded = jsonDecode(body);
        data = decoded is Map<String, dynamic> ? decoded : <String, dynamic>{};
      } catch (_) {
        throw Exception('Respons server tidak valid (HTTP ${response.statusCode})');
      }

      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw Exception(data['error'] ?? 'store_key tidak valid (${response.statusCode})');
      }

      // Simpan konfigurasi cloud & identitas cabang
      await _settingsRepository.setSetting(AppConstants.keyApiBaseUrl, cleanApi);
      await _settingsRepository.setSetting(AppConstants.keyTrackBaseUrl, cleanTrack);
      await _settingsRepository.setSetting(AppConstants.keyStoreKey, cleanKey);
      await _settingsRepository.setSetting(
        AppConstants.keyCloudPlan,
        (data['plan'] ?? 'free').toString(),
      );
      await _settingsRepository.setSetting(
        AppConstants.keyCloudStatus,
        (data['subscription_status'] ?? 'active').toString(),
      );
      await _settingsRepository.setSetting(
        AppConstants.keyCloudExpiresAt,
        (data['expires_at'] ?? '').toString(),
      );
      await _settingsRepository.setSetting(AppConstants.keySyncEnabled, '1');
      _proSyncActive =
          (data['plan'] ?? 'free').toString() == 'pro' && cleanKey.isNotEmpty;

      final tenantName = (data['tenant_name'] ?? '').toString();
      final ownerName = (data['owner_name'] ?? '').toString();
      final outletName = (data['outlet_name'] ?? '').toString();
      final address = (data['address'] ?? '').toString();
      final phone = (data['phone'] ?? '').toString();
      if (tenantName.isNotEmpty) {
        await _settingsRepository.setSetting(AppConstants.keyCloudTenantName, tenantName);
      }
      if (ownerName.isNotEmpty) {
        await _settingsRepository.setSetting(AppConstants.keyCloudOwnerName, ownerName);
      }
      if (overwriteOutletProfile) {
        if (outletName.isNotEmpty) {
          await _settingsRepository.setSetting(AppConstants.keyLaundryName, outletName);
        }
        if (address.isNotEmpty) {
          await _settingsRepository.setSetting(AppConstants.keyLaundryAddress, address);
        }
        if (phone.isNotEmpty) {
          await _settingsRepository.setSetting(AppConstants.keyLaundryPhone, phone);
        }
      }

      return data;
    } finally {
      client.close(force: true);
    }
  }

  /// Putuskan koneksi cloud lokal. Seluruh data SQLite tetap aman 100%.
  Future<void> disconnectCloud() async {
    _proSyncActive = false;
    await _settingsRepository.setSetting(AppConstants.keyStoreKey, '');
    await _settingsRepository.setSetting(AppConstants.keyCloudPlan, 'free');
    await _settingsRepository.setSetting(AppConstants.keyCloudStatus, 'offline');
    await _settingsRepository.setSetting(AppConstants.keyCloudExpiresAt, '');
    await _settingsRepository.setSetting(AppConstants.keySyncEnabled, '0');
  }

  /// Membentuk link tracking publik jika cloud aktif dan order memiliki tracking_token.
  Future<String?> buildTrackingUrl(Order order) async {
    if (order.trackingToken == null || order.trackingToken!.isEmpty) return null;
    final settings = await _settingsRepository.getAllSettings();
    final enabled = settings[AppConstants.keySyncEnabled] == '1';
    final plan = settings[AppConstants.keyCloudPlan] ?? 'free';
    final trackBaseRaw = _normalizeBaseUrl(settings[AppConstants.keyTrackBaseUrl] ?? '');
    final trackBase = trackBaseRaw.isNotEmpty ? trackBaseRaw : AppConstants.defaultTrackBaseUrl;
    if (!enabled || plan != 'pro') return null;
    return '$trackBase/?t=${Uri.encodeQueryComponent(order.trackingToken!)}';
  }

  /// Kirim 1 order ke server (best-effort, tidak pernah melempar error ke UI kasir).
  Future<bool> pushOrderBestEffort(Order order) async {
    if (order.entityUuid == null || order.trackingToken == null) return false;
    final settings = await _settingsRepository.getAllSettings();
    final enabled = settings[AppConstants.keySyncEnabled] == '1';
    final plan = settings[AppConstants.keyCloudPlan] ?? 'free';
    final apiBaseRaw = _normalizeBaseUrl(settings[AppConstants.keyApiBaseUrl] ?? '');
    final apiBase = apiBaseRaw.isNotEmpty ? apiBaseRaw : AppConstants.defaultApiBaseUrl;
    final storeKey = (settings[AppConstants.keyStoreKey] ?? '').trim();
    if (!enabled || plan != 'pro' || storeKey.isEmpty) {
      return false;
    }

    final payload = {
      'orders': [
        {
          'entity_uuid': order.entityUuid,
          'tracking_token': order.trackingToken,
          'invoice_no': order.invoiceNo,
          'customer_name': order.customerName,
          'status': order.status.value,
          'rack_location': order.rackLocation ?? '',
          'delivery_fee': order.deliveryFee,
          'discount': order.discount,
          'total_price': order.totalPrice,
          'paid': order.paid,
          'order_date': order.orderDate.toUtc().toIso8601String(),
          'due_date': order.dueDate?.toUtc().toIso8601String(),
          'updated_at': (order.updatedAt ?? DateTime.now()).toUtc().toIso8601String(),
        }
      ]
    };

    return _postJson('$apiBase/api/v1/sync/push', storeKey, payload);
  }

  /// Kirim antrean lokal `sync_queue` ke server. Mengembalikan jumlah item terkirim.
  Future<int> flushSyncQueue() async {
    final settings = await _settingsRepository.getAllSettings();
    final apiBaseRaw = _normalizeBaseUrl(settings[AppConstants.keyApiBaseUrl] ?? '');
    final apiBase = apiBaseRaw.isNotEmpty ? apiBaseRaw : AppConstants.defaultApiBaseUrl;
    final storeKey = (settings[AppConstants.keyStoreKey] ?? '').trim();
    if (storeKey.isEmpty) return 0;

    final db = await _dbHelper.database;
    final rows = await db.query('sync_queue', orderBy: 'id ASC', limit: 50);
    if (rows.isEmpty) return 0;

    final orders = <Map<String, dynamic>>[];
    final customers = <Map<String, dynamic>>[];
    final ids = <int>[];
    for (final row in rows) {
      try {
        final type = row['entity_type'] as String;
        final data = jsonDecode(row['payload_json'] as String) as Map<String, dynamic>;
        if (type == 'orders') {
          orders.add(data);
          ids.add(row['id'] as int);
        } else if (type == 'customers') {
          customers.add(data);
          ids.add(row['id'] as int);
        }
      } catch (_) {
        ids.add(row['id'] as int);
      }
    }

    if (orders.isEmpty && customers.isEmpty) return 0;
    final body = <String, dynamic>{
      if (orders.isNotEmpty) 'orders': orders,
      if (customers.isNotEmpty) 'customers': customers,
    };
    final ok = await _postJson('$apiBase/api/v1/sync/push', storeKey, body);
    if (!ok) return 0;

    for (final id in ids) {
      await db.delete('sync_queue', where: 'id = ?', whereArgs: [id]);
    }
    await _settingsRepository.setSetting(
      AppConstants.keyLastSyncedAt,
      DateTime.now().toUtc().toIso8601String(),
    );
    return ids.length;
  }

  /// Cloud Restore: menarik ulang seluruh data cabang dari GET /api/v1/sync/restore (khusus Pro).
  /// Mengembalikan jumlah record yang berhasil dipulihkan ke SQLite lokal.
  Future<int> restoreFromCloud() async {
    final settings = await _settingsRepository.getAllSettings();
    final apiBaseRaw = _normalizeBaseUrl(settings[AppConstants.keyApiBaseUrl] ?? '');
    final apiBase = apiBaseRaw.isNotEmpty ? apiBaseRaw : AppConstants.defaultApiBaseUrl;
    final storeKey = (settings[AppConstants.keyStoreKey] ?? '').trim();
    if (storeKey.isEmpty) {
      throw Exception('Store Key cabang belum diisi');
    }

    final uri = Uri.parse('$apiBase/api/v1/sync/restore');
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 15);
    try {
      final request = await client.getUrl(uri).timeout(const Duration(seconds: 15));
      request.headers.set('x-store-key', storeKey);
      request.headers.set('Accept', 'application/json');
      final response = await request.close().timeout(const Duration(seconds: 15));
      final body = await response.transform(utf8.decoder).join();

      Map<String, dynamic> data;
      try {
        final decoded = jsonDecode(body);
        data = decoded is Map<String, dynamic> ? decoded : <String, dynamic>{};
      } catch (_) {
        throw Exception('Respons server tidak valid (HTTP ${response.statusCode})');
      }

      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw Exception(data['error'] ?? 'Gagal memulihkan data (${response.statusCode})');
      }

      final db = await _dbHelper.database;
      var restored = 0;

      // 1. Services (cocokkan by entity_uuid, lalu fallback nama+satuan agar tidak duplikat dengan seed default)
      final services = data['services'];
      if (services is List) {
        for (final s in services) {
          if (s is! Map<String, dynamic>) continue;
          final uuid = (s['entity_uuid'] ?? '').toString();
          final sname = (s['name'] ?? '').toString().trim();
          final sunit = (s['unit'] ?? 'kg').toString().trim().toLowerCase();
          if (uuid.isEmpty || sname.isEmpty) continue;
          var existing = await db.query('services', where: 'entity_uuid = ?', whereArgs: [uuid], limit: 1);
          if (existing.isEmpty) {
            existing = await db.query(
              'services',
              where: 'LOWER(TRIM(name)) = ? AND LOWER(TRIM(unit)) = ?',
              whereArgs: [sname.toLowerCase(), sunit],
              limit: 1,
            );
          }
          final row = {
            'entity_uuid': uuid,
            'name': sname,
            'unit': sunit,
            'price': (s['price'] as num?)?.toInt() ?? 0,
            'duration_days': (s['duration_days'] as num?)?.toInt() ?? 3,
            'is_active': (s['is_active'] == false || (s['deleted_at'] != null && s['deleted_at'].toString().isNotEmpty)) ? 0 : 1,
            'last_synced_at': DateTime.now().toUtc().toIso8601String(),
          };
          if (existing.isEmpty) {
            await db.insert('services', row);
          } else {
            await db.update('services', row, where: 'id = ?', whereArgs: [existing.first['id']]);
          }
          restored++;
        }
        await _deduplicateLocalServicesAndInventory(db);
      }

      // 2. Vouchers
      final vouchers = data['vouchers'];
      if (vouchers is List) {
        for (final v in vouchers) {
          if (v is! Map<String, dynamic>) continue;
          final uuid = (v['entity_uuid'] ?? '').toString();
          final code = (v['code'] ?? '').toString();
          if (uuid.isEmpty || code.isEmpty) continue;
          final existing = await db.query('vouchers', where: 'entity_uuid = ? OR code = ?', whereArgs: [uuid, code], limit: 1);
          final row = {
            'entity_uuid': uuid,
            'code': code,
            'discount_type': (v['discount_type'] ?? 'fixed').toString(),
            'value': (v['value'] as num?)?.toInt() ?? 0,
            'min_order': (v['min_order'] as num?)?.toInt() ?? 0,
            'max_discount': (v['max_discount'] as num?)?.toInt(),
            'usage_limit': (v['usage_limit'] as num?)?.toInt(),
            'used_count': (v['used_count'] as num?)?.toInt() ?? 0,
            'valid_until': v['valid_until']?.toString(),
            'is_active': (v['is_active'] == false) ? 0 : 1,
          };
          if (existing.isEmpty) {
            await db.insert('vouchers', row);
          } else {
            await db.update('vouchers', row, where: 'id = ?', whereArgs: [existing.first['id']]);
          }
          restored++;
        }
      }

      // 2b. Customers (termasuk saldo deposit & kuota lintas cabang)
      final customerIdByUuid = <String, int>{};
      final customerPhoneByUuid = <String, String>{};
      final customers = data['customers'];
      if (customers is List) {
        final now = DateTime.now().toUtc().toIso8601String();
        for (final c in customers) {
          if (c is! Map<String, dynamic>) continue;
          final uuid = (c['entity_uuid'] ?? '').toString();
          final name = (c['name'] ?? '').toString().trim();
          if (uuid.isEmpty || name.isEmpty) continue;
          final phone = (c['phone'] ?? '').toString().trim();
          final existing = phone.isNotEmpty
              ? await db.query('customers', where: 'entity_uuid = ? OR phone = ?', whereArgs: [uuid, phone], limit: 1)
              : await db.query('customers', where: 'entity_uuid = ?', whereArgs: [uuid], limit: 1);
          final row = {
            'entity_uuid': uuid,
            'name': name,
            'phone': phone.isNotEmpty ? phone : null,
            'address': (c['address'] ?? '').toString().isNotEmpty ? c['address'].toString() : null,
            'deposit_balance': (c['deposit_balance'] as num?)?.toInt() ?? 0,
            'quota_kg': (c['quota_kg'] as num?)?.toDouble() ?? 0,
            'loyalty_points': (c['loyalty_points'] as num?)?.toInt() ?? 0,
            'preferences': (c['preferences'] ?? '').toString().isNotEmpty ? c['preferences'].toString() : null,
            'total_orders': (c['total_orders'] as num?)?.toInt() ?? 0,
            'total_spent': (c['total_spent'] as num?)?.toInt() ?? 0,
            'last_order_date': _toLocalIsoOrNull(c['last_order_date']),
            'updated_at': _toLocalIso(c['updated_at']),
            'last_synced_at': now,
          };
          int cid;
          if (existing.isEmpty) {
            cid = await db.insert('customers', row);
          } else {
            cid = existing.first['id'] as int;
            await db.update('customers', row, where: 'id = ?', whereArgs: [cid]);
          }
          customerIdByUuid[uuid] = cid;
          if (phone.isNotEmpty) customerPhoneByUuid[uuid] = phone;
          restored++;
        }
      }

      // 2c. Cashiers / Karyawan (Pro lintas cabang — simpan hash PBKDF2, role & tarif komisi untuk login offline)
      final cashiers = data['cashiers'];
      if (cashiers is List) {
        restored += await _upsertSyncedCashiers(db, cashiers);
      }

      // 2d. Laporan Komisi Karyawan
      final commReports = data['commission_reports'];
      if (commReports is List) {
        restored += await _upsertSyncedCommissions(db, commReports);
      }

      // 3. Orders
      final orders = data['orders'];
      final orderIdByUuid = <String, int>{};
      if (orders is List) {
        for (final o in orders) {
          if (o is! Map<String, dynamic>) continue;
          final uuid = (o['entity_uuid'] ?? '').toString();
          final inv = (o['invoice_no'] ?? '').toString();
          if (uuid.isEmpty || inv.isEmpty) continue;
          final existing = await db.query('orders', where: 'entity_uuid = ? OR invoice_no = ?', whereArgs: [uuid, inv], limit: 1);
          final now = DateTime.now().toUtc().toIso8601String();
          final custUuid = (o['customer_uuid'] ?? '').toString();
          final custId = custUuid.isNotEmpty ? customerIdByUuid[custUuid] : null;
          final serverPhone = (o['customer_phone'] ?? '').toString().trim();
          final resolvedPhone = serverPhone.isNotEmpty
              ? serverPhone
              : (custUuid.isNotEmpty ? customerPhoneByUuid[custUuid] : null);
          final row = {
            'entity_uuid': uuid,
            'tracking_token': (o['tracking_token'] ?? '').toString(),
            'invoice_no': inv,
            'customer_id': custId,
            'customer_name': (o['customer_name'] ?? '-').toString(),
            'customer_phone': resolvedPhone,
            'status': (o['status'] ?? 'pending').toString(),
            'rack_location': o['rack_location']?.toString(),
            'is_delivery': (o['is_delivery'] == true) ? 1 : 0,
            'courier_name': (o['courier_name'] ?? '').toString().isNotEmpty
                ? o['courier_name'].toString()
                : null,
            'delivery_fee': (o['delivery_fee'] as num?)?.toInt() ?? 0,
            'discount': (o['discount'] as num?)?.toInt() ?? 0,
            'total_price': (o['total_price'] as num?)?.toInt() ?? 0,
            'paid': (o['paid'] as num?)?.toInt() ?? 0,
            'order_date': _toLocalIso(o['order_date']),
            'due_date': _toLocalIsoOrNull(o['due_date']),
            'updated_at': _toLocalIso(o['updated_at']),
            'last_synced_at': now,
          };
          if (existing.isEmpty) {
            orderIdByUuid[uuid] = await db.insert('orders', row);
          } else {
            final id = existing.first['id'] as int;
            await db.update('orders', row, where: 'id = ?', whereArgs: [id]);
            orderIdByUuid[uuid] = id;
          }
          restored++;
        }
      }

      // 4. Order Items (+ hitung ulang total_items & total_weight pada orders)
      final orderItems = data['order_items'];
      final orderItemCounts = <int, int>{};
      final orderWeights = <int, double>{};
      if (orderItems is List) {
        final syncedNow = DateTime.now().toUtc().toIso8601String();
        for (final it in orderItems) {
          if (it is! Map<String, dynamic>) continue;
          final uuid = (it['entity_uuid'] ?? '').toString();
          final orderUuid = (it['order_uuid'] ?? '').toString();
          final orderId = orderIdByUuid[orderUuid];
          if (uuid.isEmpty || orderId == null) continue;
          final qty = (it['quantity'] as num?)?.toDouble() ?? 1;
          final unit = (it['unit'] ?? 'kg').toString();
          final existing = await db.query('order_items', where: 'entity_uuid = ?', whereArgs: [uuid], limit: 1);
          final row = {
            'entity_uuid': uuid,
            'order_id': orderId,
            'service_name': (it['service_name'] ?? '').toString(),
            'quantity': qty,
            'unit': unit,
            'price_per_unit': (it['unit_price'] as num?)?.toInt() ?? 0,
            'subtotal': (it['subtotal'] as num?)?.toInt() ?? 0,
            'last_synced_at': syncedNow,
          };
          if (existing.isEmpty) {
            await db.insert('order_items', row);
          } else {
            await db.update('order_items', row, where: 'entity_uuid = ?', whereArgs: [uuid]);
          }
          orderItemCounts[orderId] = (orderItemCounts[orderId] ?? 0) + 1;
          if (unit.toLowerCase() == 'kg') {
            orderWeights[orderId] = (orderWeights[orderId] ?? 0) + qty;
          }
          restored++;
        }
        for (final entry in orderItemCounts.entries) {
          await db.update(
            'orders',
            {
              'total_items': entry.value,
              'total_weight': orderWeights[entry.key] ?? 0.0,
            },
            where: 'id = ?',
            whereArgs: [entry.key],
          );
        }
      }

      // 4b. Payments (agar Laporan uang masuk tetap utuh setelah ganti HP)
      final payments = data['payments'];
      if (payments is List) {
        final syncedNow = DateTime.now().toUtc().toIso8601String();
        for (final p in payments) {
          if (p is! Map<String, dynamic>) continue;
          final uuid = (p['entity_uuid'] ?? '').toString();
          final orderUuid = (p['order_uuid'] ?? '').toString();
          final orderId = orderIdByUuid[orderUuid];
          if (uuid.isEmpty || orderId == null) continue;
          final existing = await db.query('payments', where: 'entity_uuid = ?', whereArgs: [uuid], limit: 1);
          final row = {
            'entity_uuid': uuid,
            'order_id': orderId,
            'amount': (p['amount'] as num?)?.toInt() ?? 0,
            'change': (p['change_amount'] as num?)?.toInt() ?? 0,
            'payment_method': (p['payment_method'] ?? 'cash').toString(),
            'payment_date': _toLocalIso(p['payment_date']),
            'last_synced_at': syncedNow,
          };
          if (existing.isEmpty) {
            await db.insert('payments', row);
          } else {
            await db.update('payments', row, where: 'entity_uuid = ?', whereArgs: [uuid]);
          }
          restored++;
        }
      }

      // 4c. Expenses (agar Laporan pengeluaran & laba bersih utuh setelah ganti HP)
      final expenses = data['expenses'];
      if (expenses is List) {
        final syncedNow = DateTime.now().toUtc().toIso8601String();
        for (final e in expenses) {
          if (e is! Map<String, dynamic>) continue;
          final uuid = (e['entity_uuid'] ?? '').toString();
          if (uuid.isEmpty) continue;
          final existing = await db.query('expenses', where: 'entity_uuid = ?', whereArgs: [uuid], limit: 1);
          final row = {
            'entity_uuid': uuid,
            'category': (e['category'] ?? 'Lainnya').toString(),
            'description': (e['description'] ?? '').toString(),
            'amount': (e['amount'] as num?)?.toInt() ?? 0,
            'expense_date': _toLocalIso(e['expense_date']),
            'deleted_at': null,
            'last_synced_at': syncedNow,
          };
          if (existing.isEmpty) {
            await db.insert('expenses', row);
          } else {
            await db.update('expenses', row, where: 'entity_uuid = ?', whereArgs: [uuid]);
          }
          restored++;
        }
      }

      // 5. Inventory Items (cocokkan by entity_uuid, lalu fallback nama+satuan agar tidak duplikat dengan seed default)
      final invItems = data['inventory_items'];
      if (invItems is List) {
        final syncedNow = DateTime.now().toUtc().toIso8601String();
        for (final item in invItems) {
          if (item is! Map<String, dynamic>) continue;
          final uuid = (item['entity_uuid'] ?? '').toString();
          final iname = (item['name'] ?? '').toString().trim();
          final iunit = (item['unit'] ?? 'pcs').toString().trim().toLowerCase();
          if (uuid.isEmpty || iname.isEmpty) continue;
          var existing = await db.query('inventory_items', where: 'entity_uuid = ?', whereArgs: [uuid], limit: 1);
          if (existing.isEmpty) {
            existing = await db.query(
              'inventory_items',
              where: 'LOWER(TRIM(name)) = ? AND LOWER(TRIM(unit)) = ?',
              whereArgs: [iname.toLowerCase(), iunit],
              limit: 1,
            );
          }
          final row = {
            'entity_uuid': uuid,
            'name': iname,
            'unit': iunit,
            'stock': (item['stock'] as num?)?.toDouble() ?? 0,
            'min_stock': (item['min_stock'] as num?)?.toDouble() ?? 0,
            'cost_per_unit': (item['cost_price'] as num?)?.toInt() ?? 0,
            'updated_at': _toLocalIso(item['updated_at']),
            'last_synced_at': syncedNow,
          };
          if (existing.isEmpty) {
            await db.insert('inventory_items', row);
          } else {
            await db.update('inventory_items', row, where: 'id = ?', whereArgs: [existing.first['id']]);
          }
          restored++;
        }
        await _deduplicateLocalServicesAndInventory(db);
      }

      final serverTime = (data['server_time'] ?? '').toString().trim();
      await _settingsRepository.setSetting(
        AppConstants.keyLastSyncedAt,
        serverTime.isNotEmpty ? serverTime : DateTime.now().toUtc().toIso8601String(),
      );
      return restored;
    } finally {
      client.close(force: true);
    }
  }

  /// Sinkronisasi penuh:
  /// 1. Refresh status paket & profil dari `/api/v1/sync/whoami` (agar upgrade Free -> Pro
  ///    atau perpanjangan langsung aktif otomatis di HP tanpa klik manual).
  /// 2. Jika paket Pro: Push (orders/services/cashiers/customers/shifts/audit/deposit) -> Pull.
  Future<Map<String, int>> syncNow() async {
    final settings = await _settingsRepository.getAllSettings();
    final enabled = settings[AppConstants.keySyncEnabled] == '1';
    final storeKey = (settings[AppConstants.keyStoreKey] ?? '').trim();
    if (!enabled || storeKey.isEmpty) {
      _proSyncActive = false;
      return {'pushed': 0, 'pulled': 0};
    }

    try {
      await verifyAndSaveStoreKey(
        storeKey: storeKey,
        overwriteOutletProfile: false,
      );
    } catch (_) {
      // Tetap lanjut memakai status lokal terakhir jika jaringan sementara gagal
    }

    final refreshed = await _settingsRepository.getAllSettings();
    final isPro = (refreshed[AppConstants.keyCloudPlan] ?? 'free') == 'pro';
    _proSyncActive = isPro;
    if (!isPro) {
      return {'pushed': 0, 'pulled': 0};
    }

    final pushed = await pushOperationalUpdates();
    final pulled = await pullFromCloud();
    return {'pushed': pushed, 'pulled': pulled};
  }

  /// Push perubahan penting HP -> Server (Anti-Fraud shift & audit + deposit lintas cabang + antrean orders).
  Future<int> pushOperationalUpdates() async {
    final settings = await _settingsRepository.getAllSettings();
    final enabled = settings[AppConstants.keySyncEnabled] == '1';
    final plan = settings[AppConstants.keyCloudPlan] ?? 'free';
    final apiBaseRaw = _normalizeBaseUrl(settings[AppConstants.keyApiBaseUrl] ?? '');
    final apiBase = apiBaseRaw.isNotEmpty ? apiBaseRaw : AppConstants.defaultApiBaseUrl;
    final storeKey = (settings[AppConstants.keyStoreKey] ?? '').trim();
    if (!enabled || plan != 'pro' || storeKey.isEmpty) return 0;

    final db = await _dbHelper.database;
    await _deduplicateLocalServicesAndInventory(db);
    var pushed = 0;

    // 1. Flush antrean sync_queue (orders)
    pushed += await flushSyncQueue();

    // 1b. Services (2-arah: HP -> Server -> Web & cabang lain)
    final serviceRows = await db.query(
      'services',
      where: 'last_synced_at IS NULL',
      limit: 100,
    );
    final servicePayload = <Map<String, dynamic>>[];
    final serviceIds = <int>[];
    for (final sv in serviceRows) {
      final uuid = (sv['entity_uuid'] as String?)?.isNotEmpty == true
          ? sv['entity_uuid'] as String
          : UuidHelper.generateUuid();
      if ((sv['entity_uuid'] as String?)?.isNotEmpty != true) {
        await db.update('services', {'entity_uuid': uuid}, where: 'id = ?', whereArgs: [sv['id']]);
      }
      serviceIds.add(sv['id'] as int);
      servicePayload.add({
        'entity_uuid': uuid,
        'name': (sv['name'] ?? '').toString(),
        'unit': (sv['unit'] ?? 'kg').toString(),
        'price': (sv['price'] as num?)?.toInt() ?? 0,
        'duration_days': (sv['duration_days'] as num?)?.toInt() ?? 3,
        'is_active': (sv['is_active'] as num?)?.toInt() != 0,
        'updated_at': DateTime.now().toUtc().toIso8601String(),
      });
    }

    // 2. Cashier Shifts (Anti-Fraud selisih kas minus)
    final shiftRows = await db.query(
      'cashier_shifts',
      where: 'last_synced_at IS NULL',
      limit: 50,
    );
    final shiftPayload = <Map<String, dynamic>>[];
    final shiftIds = <int>[];
    for (final s in shiftRows) {
      final uuid = (s['entity_uuid'] as String?)?.isNotEmpty == true
          ? s['entity_uuid'] as String
          : UuidHelper.generateUuid();
      if ((s['entity_uuid'] as String?)?.isNotEmpty != true) {
        await db.update('cashier_shifts', {'entity_uuid': uuid}, where: 'id = ?', whereArgs: [s['id']]);
      }
      shiftIds.add(s['id'] as int);
      shiftPayload.add({
        'entity_uuid': uuid,
        'username': (s['username'] ?? '').toString(),
        'opening_cash': (s['opening_cash'] as num?)?.toInt() ?? 0,
        'expected_cash': (s['expected_cash'] as num?)?.toInt() ?? 0,
        'closing_cash': (s['closing_cash'] as num?)?.toInt(),
        'difference': (s['difference'] as num?)?.toInt(),
        'status': (s['status'] ?? 'open').toString(),
        'opened_at': _toUtcIso(s['opened_at']),
        'closed_at': _toUtcIsoOrNull(s['closed_at']),
      });
    }

    // 3. Audit Logs (Anti-Fraud hapus order / perubahan penting)
    final auditRows = await db.query(
      'audit_logs',
      where: 'last_synced_at IS NULL',
      limit: 100,
    );
    final auditPayload = <Map<String, dynamic>>[];
    final auditIds = <int>[];
    for (final a in auditRows) {
      final uuid = (a['entity_uuid'] as String?)?.isNotEmpty == true
          ? a['entity_uuid'] as String
          : UuidHelper.generateUuid();
      if ((a['entity_uuid'] as String?)?.isNotEmpty != true) {
        await db.update('audit_logs', {'entity_uuid': uuid}, where: 'id = ?', whereArgs: [a['id']]);
      }
      auditIds.add(a['id'] as int);
      auditPayload.add({
        'entity_uuid': uuid,
        'username': (a['username'] ?? '').toString(),
        'action': (a['action'] ?? '').toString(),
        'entity_type': (a['entity_type'] ?? '').toString(),
        'entity_id': (a['entity_id'] ?? '').toString(),
        'details': (a['details'] ?? '').toString(),
        'created_at': _toUtcIso(a['created_at']),
      });
    }

    // 3b. Customers (kirim SEBELUM deposit_transactions agar rekalkulasi saldo di server selalu ketemu)
    final custSyncRows = await db.query(
      'customers',
      where: 'last_synced_at IS NULL',
      limit: 100,
    );
    final custPayload = <Map<String, dynamic>>[];
    final custIds = <int>[];
    for (final c in custSyncRows) {
      final uuid = (c['entity_uuid'] as String?)?.isNotEmpty == true
          ? c['entity_uuid'] as String
          : UuidHelper.generateUuid();
      if ((c['entity_uuid'] as String?)?.isNotEmpty != true) {
        await db.update('customers', {'entity_uuid': uuid}, where: 'id = ?', whereArgs: [c['id']]);
      }
      custIds.add(c['id'] as int);
      custPayload.add({
        'entity_uuid': uuid,
        'name': (c['name'] ?? '').toString(),
        'phone': (c['phone'] ?? '').toString(),
        'address': (c['address'] ?? '').toString(),
        'loyalty_points': (c['loyalty_points'] as num?)?.toInt() ?? 0,
        'preferences': (c['preferences'] ?? '').toString(),
        'total_orders': (c['total_orders'] as num?)?.toInt() ?? 0,
        'total_spent': (c['total_spent'] as num?)?.toInt() ?? 0,
        'last_order_date': _toUtcIsoOrNull(c['last_order_date']),
        'updated_at': _toUtcIso(c['updated_at']),
        'deleted_at': _toUtcIsoOrNull(c['deleted_at']),
      });
    }

    // 4. Deposit Transactions (Lintas Cabang)
    final depRows = await db.query(
      'deposit_transactions',
      where: 'last_synced_at IS NULL',
      limit: 100,
    );
    final depPayload = <Map<String, dynamic>>[];
    final depIds = <int>[];
    for (final d in depRows) {
      final uuid = (d['entity_uuid'] as String?)?.isNotEmpty == true
          ? d['entity_uuid'] as String
          : UuidHelper.generateUuid();
      if ((d['entity_uuid'] as String?)?.isNotEmpty != true) {
        await db.update('deposit_transactions', {'entity_uuid': uuid}, where: 'id = ?', whereArgs: [d['id']]);
      }
      final custRows = await db.query('customers', columns: ['entity_uuid'], where: 'id = ?', whereArgs: [d['customer_id']], limit: 1);
      String custUuid;
      if (custRows.isNotEmpty && (custRows.first['entity_uuid'] as String?)?.isNotEmpty == true) {
        custUuid = custRows.first['entity_uuid'] as String;
      } else {
        custUuid = UuidHelper.generateUuid();
        if (custRows.isNotEmpty) {
          await db.update('customers', {'entity_uuid': custUuid}, where: 'id = ?', whereArgs: [d['customer_id']]);
        }
      }
      depIds.add(d['id'] as int);
      depPayload.add({
        'entity_uuid': uuid,
        'customer_uuid': custUuid,
        'tx_type': (d['type'] ?? 'topup').toString(),
        'amount': (d['amount'] as num?)?.toInt() ?? 0,
        'quota_kg': (d['quota_kg'] as num?)?.toDouble() ?? 0,
        'notes': (d['notes'] ?? '').toString(),
        'created_at': _toUtcIso(d['created_at']),
      });
    }

    // 4b. Orders (kirim otomatis tanpa harus menunggu kasir klik Share WA)
    final orderRows = await db.query(
      'orders',
      where: 'last_synced_at IS NULL',
      limit: 50,
    );
    final orderPayload = <Map<String, dynamic>>[];
    final orderIds = <int>[];
    final orderIdSet = <int>{};
    for (final o in orderRows) {
      final uuid = (o['entity_uuid'] as String?)?.isNotEmpty == true
          ? o['entity_uuid'] as String
          : UuidHelper.generateUuid();
      final tok = (o['tracking_token'] as String?)?.isNotEmpty == true
          ? o['tracking_token'] as String
          : UuidHelper.generateTrackingToken();
      if ((o['entity_uuid'] as String?)?.isNotEmpty != true ||
          (o['tracking_token'] as String?)?.isNotEmpty != true) {
        await db.update(
          'orders',
          {'entity_uuid': uuid, 'tracking_token': tok},
          where: 'id = ?',
          whereArgs: [o['id']],
        );
      }
      final oid = o['id'] as int;
      String? custUuid;
      final cid = (o['customer_id'] as num?)?.toInt();
      if (cid != null) {
        final cRows = await db.query('customers', columns: ['entity_uuid'], where: 'id = ?', whereArgs: [cid], limit: 1);
        if (cRows.isNotEmpty) {
          final existingCuuid = (cRows.first['entity_uuid'] as String?) ?? '';
          if (existingCuuid.isNotEmpty) {
            custUuid = existingCuuid;
          } else {
            custUuid = UuidHelper.generateUuid();
            await db.update('customers', {'entity_uuid': custUuid, 'last_synced_at': null}, where: 'id = ?', whereArgs: [cid]);
          }
        }
      }
      orderIds.add(oid);
      orderIdSet.add(oid);
      orderPayload.add({
        'entity_uuid': uuid,
        'tracking_token': tok,
        'invoice_no': (o['invoice_no'] ?? '').toString(),
        if (custUuid != null) 'customer_uuid': custUuid,
        'customer_name': (o['customer_name'] ?? '-').toString(),
        'status': (o['status'] ?? 'pending').toString(),
        'rack_location': (o['rack_location'] ?? '').toString(),
        'is_delivery': (o['is_delivery'] as num?)?.toInt() == 1,
        'courier_name': (o['courier_name'] ?? '').toString(),
        'delivery_fee': (o['delivery_fee'] as num?)?.toInt() ?? 0,
        'discount': (o['discount'] as num?)?.toInt() ?? 0,
        'total_price': (o['total_price'] as num?)?.toInt() ?? 0,
        'paid': (o['paid'] as num?)?.toInt() ?? 0,
        'order_date': _toUtcIso(o['order_date']),
        'due_date': _toUtcIsoOrNull(o['due_date']),
        'updated_at': _toUtcIso(o['updated_at']),
        'deleted_at': _toUtcIsoOrNull(o['deleted_at']),
      });
    }

    // 4b2. Order Items (hanya kirim item yang parent order-nya sudah tersinkron atau ikut di batch ini)
    final orderItemRows = await db.rawQuery('''
      SELECT oi.id, oi.entity_uuid, oi.order_id, oi.service_name, oi.unit,
             oi.quantity, oi.price_per_unit, oi.subtotal,
             o.entity_uuid AS order_uuid, o.last_synced_at AS order_last_synced_at
      FROM order_items oi
      JOIN orders o ON o.id = oi.order_id
      WHERE oi.last_synced_at IS NULL
      LIMIT 200
    ''');
    final orderItemPayload = <Map<String, dynamic>>[];
    final orderItemIds = <int>[];
    for (final it in orderItemRows) {
      final parentOrderId = (it['order_id'] as num?)?.toInt();
      final parentUuid = (it['order_uuid'] ?? '').toString();
      if (parentOrderId == null || parentUuid.isEmpty) continue;
      if (it['order_last_synced_at'] == null && !orderIdSet.contains(parentOrderId)) {
        continue;
      }
      final uuid = (it['entity_uuid'] as String?)?.isNotEmpty == true
          ? it['entity_uuid'] as String
          : UuidHelper.generateUuid();
      if ((it['entity_uuid'] as String?)?.isNotEmpty != true) {
        await db.update('order_items', {'entity_uuid': uuid}, where: 'id = ?', whereArgs: [it['id']]);
      }
      orderItemIds.add(it['id'] as int);
      orderItemPayload.add({
        'entity_uuid': uuid,
        'order_uuid': parentUuid,
        'service_name': (it['service_name'] ?? '').toString(),
        'unit': (it['unit'] ?? 'kg').toString(),
        'quantity': (it['quantity'] as num?)?.toDouble() ?? 1,
        'unit_price': (it['price_per_unit'] as num?)?.toInt() ?? 0,
        'subtotal': (it['subtotal'] as num?)?.toInt() ?? 0,
        'notes': '',
      });
    }

    // 4b3. Payments (uang masuk & metode bayar untuk Dashboard Owner)
    final payRows = await db.rawQuery('''
      SELECT p.id, p.entity_uuid, p.amount, p.change, p.payment_method, p.payment_date,
             o.entity_uuid AS order_uuid
      FROM payments p
      LEFT JOIN orders o ON o.id = p.order_id
      WHERE p.last_synced_at IS NULL
      LIMIT 100
    ''');
    final payPayload = <Map<String, dynamic>>[];
    final payIds = <int>[];
    for (final p in payRows) {
      final uuid = (p['entity_uuid'] as String?)?.isNotEmpty == true
          ? p['entity_uuid'] as String
          : UuidHelper.generateUuid();
      if ((p['entity_uuid'] as String?)?.isNotEmpty != true) {
        await db.update('payments', {'entity_uuid': uuid}, where: 'id = ?', whereArgs: [p['id']]);
      }
      payIds.add(p['id'] as int);
      final orderUuid = (p['order_uuid'] ?? '').toString();
      payPayload.add({
        'entity_uuid': uuid,
        'order_uuid': orderUuid.isNotEmpty ? orderUuid : null,
        'amount': (p['amount'] as num?)?.toInt() ?? 0,
        'change_amount': (p['change'] as num?)?.toInt() ?? 0,
        'payment_method': (p['payment_method'] ?? 'cash').toString(),
        'payment_date': _toUtcIso(p['payment_date']),
      });
    }

    // 4b4. Expenses (biaya operasional untuk Dashboard Owner)
    final expRows = await db.query(
      'expenses',
      where: 'last_synced_at IS NULL',
      limit: 100,
    );
    final expPayload = <Map<String, dynamic>>[];
    final expIds = <int>[];
    for (final e in expRows) {
      final uuid = (e['entity_uuid'] as String?)?.isNotEmpty == true
          ? e['entity_uuid'] as String
          : UuidHelper.generateUuid();
      if ((e['entity_uuid'] as String?)?.isNotEmpty != true) {
        await db.update('expenses', {'entity_uuid': uuid}, where: 'id = ?', whereArgs: [e['id']]);
      }
      expIds.add(e['id'] as int);
      expPayload.add({
        'entity_uuid': uuid,
        'category': (e['category'] ?? 'Lainnya').toString(),
        'description': (e['description'] ?? '').toString(),
        'amount': (e['amount'] as num?)?.toInt() ?? 0,
        'expense_date': _toUtcIso(e['expense_date']),
        'deleted_at': _toUtcIsoOrNull(e['deleted_at']),
      });
    }

    // 4b5. Inventory Items (stok bahan baku & alert menipis untuk Dashboard Owner + Cloud Restore)
    final invRows = await db.query(
      'inventory_items',
      where: 'last_synced_at IS NULL',
      limit: 100,
    );
    final invPayload = <Map<String, dynamic>>[];
    final invIds = <int>[];
    for (final inv in invRows) {
      final uuid = (inv['entity_uuid'] as String?)?.isNotEmpty == true
          ? inv['entity_uuid'] as String
          : UuidHelper.generateUuid();
      if ((inv['entity_uuid'] as String?)?.isNotEmpty != true) {
        await db.update('inventory_items', {'entity_uuid': uuid}, where: 'id = ?', whereArgs: [inv['id']]);
      }
      invIds.add(inv['id'] as int);
      invPayload.add({
        'entity_uuid': uuid,
        'name': (inv['name'] ?? '').toString(),
        'unit': (inv['unit'] ?? 'pcs').toString(),
        'stock': (inv['stock'] as num?)?.toDouble() ?? 0,
        'min_stock': (inv['min_stock'] as num?)?.toDouble() ?? 0,
        'cost_price': (inv['cost_per_unit'] as num?)?.toInt() ?? 0,
        'updated_at': _toUtcIso(inv['updated_at']),
        'deleted_at': _toUtcIsoOrNull(inv['deleted_at']),
      });
    }

    // 4c. Staff / Karyawan (2-arah HP -> Server -> Web Owner: semua role selain owner)
    final cashierRows = await db.query(
      'users',
      where: 'role <> ? AND last_synced_at IS NULL',
      whereArgs: ['owner'],
      limit: 50,
    );
    final cashierPayload = <Map<String, dynamic>>[];
    final cashierIds = <int>[];
    for (final cs in cashierRows) {
      final uname = (cs['username'] ?? '').toString().trim().toLowerCase();
      final cname = (cs['name'] ?? '').toString().trim();
      final phash = (cs['password_hash'] ?? '').toString();
      final role = (cs['role'] ?? 'kasir').toString().trim().toLowerCase();
      final ctype = (cs['commission_type'] ?? ((role == 'cuci' || role == 'setrika') ? 'per_kg' : 'per_order')).toString();
      final crate = (cs['commission_rate'] as num?)?.toInt() ?? 0;
      if (uname.length < 3 || cname.isEmpty || phash.isEmpty) continue;
      cashierIds.add(cs['id'] as int);
      cashierPayload.add({
        'username': uname,
        'password_hash': phash,
        'name': cname,
        'role': role,
        'commission_rate': crate,
        'commission_type': ctype,
        'is_active': (cs['is_active'] as num?)?.toInt() != 0,
        'updated_at': _toUtcIso(cs['updated_at']),
      });
    }

    // 4d. Laporan Komisi Karyawan (2-arah HP -> Server -> Web Owner)
    final commRows = await db.query(
      'commissions',
      where: 'last_synced_at IS NULL AND username IS NOT NULL AND username <> ?',
      whereArgs: [''],
      limit: 50,
    );
    final commPayload = <Map<String, dynamic>>[];
    final commIds = <int>[];
    for (final cr in commRows) {
      var uuid = (cr['entity_uuid'] ?? '').toString().trim();
      if (uuid.isEmpty) {
        uuid = UuidHelper.generateUuid();
        await db.update('commissions', {'entity_uuid': uuid}, where: 'id = ?', whereArgs: [cr['id']]);
      }
      final uname = (cr['username'] ?? '').toString().trim().toLowerCase();
      final qty = (cr['quantity'] as num?)?.toDouble() ?? 0;
      if (uname.isEmpty || qty <= 0) continue;
      commIds.add(cr['id'] as int);
      commPayload.add({
        'entity_uuid': uuid,
        'username': uname,
        'employee_name': (cr['employee_name'] ?? '').toString(),
        'role': (cr['role'] ?? 'kasir').toString(),
        'quantity': qty,
        'rate_type': (cr['rate_type'] ?? 'per_kg').toString(),
        'commission_rate': (cr['commission_rate'] as num?)?.toInt() ?? 0,
        'amount': (cr['amount'] as num?)?.toInt() ?? 0,
        'invoice_no': (cr['invoice_no'] ?? '').toString(),
        'notes': (cr['notes'] ?? '').toString(),
        'status': (cr['status'] ?? 'pending').toString(),
        'report_date': _toUtcIso(cr['commission_date']),
        'updated_at': _toUtcIso(cr['updated_at'] ?? cr['commission_date']),
      });
    }

    if (servicePayload.isEmpty &&
        custPayload.isEmpty &&
        shiftPayload.isEmpty &&
        auditPayload.isEmpty &&
        depPayload.isEmpty &&
        orderPayload.isEmpty &&
        orderItemPayload.isEmpty &&
        payPayload.isEmpty &&
        expPayload.isEmpty &&
        invPayload.isEmpty &&
        cashierPayload.isEmpty &&
        commPayload.isEmpty) {
      return pushed;
    }

    final resp = await _postJsonWithResponse('$apiBase/api/v1/sync/push', storeKey, {
      if (servicePayload.isNotEmpty) 'services': servicePayload,
      if (cashierPayload.isNotEmpty) 'cashiers': cashierPayload,
      if (commPayload.isNotEmpty) 'commission_reports': commPayload,
      if (custPayload.isNotEmpty) 'customers': custPayload,
      if (orderPayload.isNotEmpty) 'orders': orderPayload,
      if (orderItemPayload.isNotEmpty) 'order_items': orderItemPayload,
      if (payPayload.isNotEmpty) 'payments': payPayload,
      if (expPayload.isNotEmpty) 'expenses': expPayload,
      if (invPayload.isNotEmpty) 'inventory_items': invPayload,
      if (shiftPayload.isNotEmpty) 'cashier_shifts': shiftPayload,
      if (auditPayload.isNotEmpty) 'audit_logs': auditPayload,
      if (depPayload.isNotEmpty) 'deposit_transactions': depPayload,
    });
    if (resp == null) return pushed;

    final now = DateTime.now().toUtc().toIso8601String();
    for (final id in serviceIds) {
      await db.update('services', {'last_synced_at': now}, where: 'id = ?', whereArgs: [id]);
    }
    for (final id in custIds) {
      await db.update('customers', {'last_synced_at': now}, where: 'id = ?', whereArgs: [id]);
    }
    for (final id in orderIds) {
      await db.update('orders', {'last_synced_at': now}, where: 'id = ?', whereArgs: [id]);
    }
    for (final id in orderItemIds) {
      await db.update('order_items', {'last_synced_at': now}, where: 'id = ?', whereArgs: [id]);
    }
    for (final id in payIds) {
      await db.update('payments', {'last_synced_at': now}, where: 'id = ?', whereArgs: [id]);
    }
    for (final id in expIds) {
      await db.update('expenses', {'last_synced_at': now}, where: 'id = ?', whereArgs: [id]);
    }
    for (final id in invIds) {
      await db.update('inventory_items', {'last_synced_at': now}, where: 'id = ?', whereArgs: [id]);
    }
    for (final id in cashierIds) {
      await db.update('users', {'last_synced_at': now}, where: 'id = ?', whereArgs: [id]);
    }
    final skippedCommUuids = <String>{};
    final rawSkipped = resp['skipped_commission_uuids'];
    if (rawSkipped is List) {
      for (final u in rawSkipped) {
        final s = u.toString().trim();
        if (s.isNotEmpty) skippedCommUuids.add(s);
      }
    }
    for (final id in commIds) {
      await db.update('commissions', {'last_synced_at': now}, where: 'id = ?', whereArgs: [id]);
    }
    for (final dupUuid in skippedCommUuids) {
      final rows = await db.query(
        'commissions',
        columns: ['id', 'notes'],
        where: 'entity_uuid = ?',
        whereArgs: [dupUuid],
        limit: 1,
      );
      if (rows.isEmpty) continue;
      final existingNotes = (rows.first['notes'] ?? '').toString().trim();
      const dupTag = '[Ditolak otomatis: duplikat invoice]';
      final newNotes = existingNotes.contains(dupTag)
          ? existingNotes
          : (existingNotes.isEmpty ? dupTag : '$existingNotes $dupTag');
      await db.update(
        'commissions',
        {
          'status': 'rejected',
          'notes': newNotes,
          'last_synced_at': now,
        },
        where: 'id = ?',
        whereArgs: [rows.first['id']],
      );
    }
    for (final id in shiftIds) {
      await db.update('cashier_shifts', {'last_synced_at': now}, where: 'id = ?', whereArgs: [id]);
    }
    for (final id in auditIds) {
      await db.update('audit_logs', {'last_synced_at': now}, where: 'id = ?', whereArgs: [id]);
    }
    for (final id in depIds) {
      await db.update('deposit_transactions', {'last_synced_at': now}, where: 'id = ?', whereArgs: [id]);
    }
    return pushed +
        serviceIds.length +
        custIds.length +
        orderIds.length +
        orderItemIds.length +
        payIds.length +
        expIds.length +
        invIds.length +
        cashierIds.length +
        commIds.length +
        shiftIds.length +
        auditIds.length +
        depIds.length;
  }

  /// Pull pembaruan Server -> HP (Update Harga & Layanan Terpusat, Voucher, Deposit & Saldo Lintas Cabang).
  Future<int> pullFromCloud() async {
    final settings = await _settingsRepository.getAllSettings();
    final enabled = settings[AppConstants.keySyncEnabled] == '1';
    final plan = settings[AppConstants.keyCloudPlan] ?? 'free';
    final apiBaseRaw = _normalizeBaseUrl(settings[AppConstants.keyApiBaseUrl] ?? '');
    final apiBase = apiBaseRaw.isNotEmpty ? apiBaseRaw : AppConstants.defaultApiBaseUrl;
    final storeKey = (settings[AppConstants.keyStoreKey] ?? '').trim();
    final since = (settings[AppConstants.keyLastSyncedAt] ?? '').trim();
    if (!enabled || plan != 'pro' || storeKey.isEmpty) return 0;

    final q = since.isNotEmpty ? '?since=${Uri.encodeQueryComponent(since)}' : '';
    final uri = Uri.parse('$apiBase/api/v1/sync/pull$q');
    final client = HttpClient()..connectionTimeout = _timeout;
    try {
      final request = await client.getUrl(uri).timeout(_timeout);
      request.headers.set('x-store-key', storeKey);
      request.headers.set('Accept', 'application/json');
      final response = await request.close().timeout(_timeout);
      final body = await response.transform(utf8.decoder).join();
      if (response.statusCode < 200 || response.statusCode >= 300) return 0;

      final decoded = jsonDecode(body);
      if (decoded is! Map<String, dynamic>) return 0;
      final db = await _dbHelper.database;
      var pulled = 0;

      // 1. Services (Server Wins + fallback nama+satuan agar tidak duplikat dengan seed default)
      final services = decoded['services'];
      if (services is List) {
        for (final s in services) {
          if (s is! Map<String, dynamic>) continue;
          final uuid = (s['entity_uuid'] ?? '').toString();
          final sname = (s['name'] ?? '').toString().trim();
          final sunit = (s['unit'] ?? 'kg').toString().trim().toLowerCase();
          if (uuid.isEmpty || sname.isEmpty) continue;
          var existing = await db.query('services', where: 'entity_uuid = ?', whereArgs: [uuid], limit: 1);
          if (existing.isEmpty) {
            existing = await db.query(
              'services',
              where: 'LOWER(TRIM(name)) = ? AND LOWER(TRIM(unit)) = ?',
              whereArgs: [sname.toLowerCase(), sunit],
              limit: 1,
            );
          }
          final row = {
            'entity_uuid': uuid,
            'name': sname,
            'unit': sunit,
            'price': (s['price'] as num?)?.toInt() ?? 0,
            'duration_days': (s['duration_days'] as num?)?.toInt() ?? 3,
            'is_active': (s['is_active'] == false || (s['deleted_at'] != null && s['deleted_at'].toString().isNotEmpty)) ? 0 : 1,
            'last_synced_at': DateTime.now().toUtc().toIso8601String(),
          };
          if (existing.isEmpty) {
            await db.insert('services', row);
          } else {
            await db.update('services', row, where: 'id = ?', whereArgs: [existing.first['id']]);
          }
          pulled++;
        }
      }
      await _deduplicateLocalServicesAndInventory(db);

      // 2. Vouchers (Server Wins)
      final vouchers = decoded['vouchers'];
      if (vouchers is List) {
        for (final v in vouchers) {
          if (v is! Map<String, dynamic>) continue;
          final uuid = (v['entity_uuid'] ?? '').toString();
          final code = (v['code'] ?? '').toString();
          if (uuid.isEmpty || code.isEmpty) continue;
          final existing = await db.query('vouchers', where: 'entity_uuid = ? OR code = ?', whereArgs: [uuid, code], limit: 1);
          final row = {
            'entity_uuid': uuid,
            'code': code,
            'discount_type': (v['discount_type'] ?? 'fixed').toString(),
            'value': (v['value'] as num?)?.toInt() ?? 0,
            'min_order': (v['min_order'] as num?)?.toInt() ?? 0,
            'max_discount': (v['max_discount'] as num?)?.toInt(),
            'usage_limit': (v['usage_limit'] as num?)?.toInt(),
            'used_count': (v['used_count'] as num?)?.toInt() ?? 0,
            'valid_until': v['valid_until']?.toString(),
            'is_active': (v['is_active'] == false) ? 0 : 1,
          };
          if (existing.isEmpty) {
            await db.insert('vouchers', row);
          } else {
            await db.update('vouchers', row, where: 'id = ?', whereArgs: [existing.first['id']]);
          }
          pulled++;
        }
      }

      // 3. Customers (sinkron lintas cabang: insert pelanggan cabang lain & update saldo deposit)
      final customers = decoded['customers'];
      if (customers is List) {
        final now = DateTime.now().toUtc().toIso8601String();
        for (final c in customers) {
          if (c is! Map<String, dynamic>) continue;
          final uuid = (c['entity_uuid'] ?? '').toString();
          final name = (c['name'] ?? '').toString().trim();
          if (uuid.isEmpty) continue;
          final phone = (c['phone'] ?? '').toString().trim();
          final cleanedPhone = phone.replaceAll(RegExp(r'[^0-9]'), '');
          final isDeleted = c['deleted_at'] != null && c['deleted_at'].toString().isNotEmpty;

          List<Map<String, Object?>> existing = await db.query(
            'customers',
            where: 'entity_uuid = ?',
            whereArgs: [uuid],
            limit: 1,
          );
          if (existing.isEmpty && cleanedPhone.isNotEmpty) {
            existing = await db.query(
              'customers',
              where: "REPLACE(REPLACE(REPLACE(phone, '-', ''), ' ', ''), '+', '') = ?",
              whereArgs: [cleanedPhone],
              limit: 1,
            );
          }

          if (isDeleted) {
            if (existing.isNotEmpty) {
              final dep = (existing.first['deposit_balance'] as num?)?.toInt() ?? 0;
              if (dep <= 0) {
                await db.delete('customers', where: 'id = ?', whereArgs: [existing.first['id']]);
              }
            }
            continue;
          }

          if (existing.isEmpty) {
            if (name.isEmpty) continue;
            await db.insert('customers', {
              'entity_uuid': uuid,
              'name': name,
              'phone': phone.isNotEmpty ? phone : null,
              'address': (c['address'] ?? '').toString().isNotEmpty ? c['address'].toString() : null,
              'deposit_balance': (c['deposit_balance'] as num?)?.toInt() ?? 0,
              'quota_kg': (c['quota_kg'] as num?)?.toDouble() ?? 0,
              'loyalty_points': (c['loyalty_points'] as num?)?.toInt() ?? 0,
              'preferences': (c['preferences'] ?? '').toString().isNotEmpty ? c['preferences'].toString() : null,
              'total_orders': (c['total_orders'] as num?)?.toInt() ?? 0,
              'total_spent': (c['total_spent'] as num?)?.toInt() ?? 0,
              'updated_at': (c['updated_at'] ?? now).toString(),
              'last_synced_at': now,
            });
            pulled++;
          } else {
            await db.update(
              'customers',
              {
                'entity_uuid': uuid,
                'deposit_balance': (c['deposit_balance'] as num?)?.toInt() ?? 0,
                'quota_kg': (c['quota_kg'] as num?)?.toDouble() ?? 0,
                'loyalty_points': (c['loyalty_points'] as num?)?.toInt() ?? 0,
                if (name.isNotEmpty) 'name': name,
                if ((c['preferences'] ?? '').toString().isNotEmpty)
                  'preferences': c['preferences'].toString(),
                'last_synced_at': now,
              },
              where: 'id = ?',
              whereArgs: [existing.first['id']],
            );
            pulled++;
          }
        }
      }

      // 4. Cashiers / Karyawan (Pro lintas cabang — login tetap 100% offline)
      final cashiers = decoded['cashiers'];
      if (cashiers is List) {
        pulled += await _upsertSyncedCashiers(db, cashiers);
      }

      // 5. Laporan Komisi Karyawan (tarik status Verifikasi Approved/Rejected dari Web Owner)
      final commReports = decoded['commission_reports'];
      if (commReports is List) {
        pulled += await _upsertSyncedCommissions(db, commReports);
      }

      // Simpan server_time dari server (bukan jam lokal HP) agar delta sync kebal clock skew.
      final serverTime = (decoded['server_time'] ?? '').toString().trim();
      if (serverTime.isNotEmpty) {
        await _settingsRepository.setSetting(
          AppConstants.keyLastSyncedAt,
          serverTime,
        );
      }

      return pulled;
    } catch (_) {
      return 0;
    } finally {
      client.close(force: true);
    }
  }

  /// Tarik daftar antrean permintaan jemput pelanggan dari GET /api/v1/sync/pickup-requests.
  /// Melempar Exception jika cloud belum aktif atau gagal terhubung.
  Future<List<Map<String, dynamic>>> fetchPickupRequests() async {
    final settings = await _settingsRepository.getAllSettings();
    final enabled = settings[AppConstants.keySyncEnabled] == '1';
    final apiBaseRaw = _normalizeBaseUrl(settings[AppConstants.keyApiBaseUrl] ?? '');
    final apiBase = apiBaseRaw.isNotEmpty ? apiBaseRaw : AppConstants.defaultApiBaseUrl;
    final storeKey = (settings[AppConstants.keyStoreKey] ?? '').trim();
    if (!enabled || storeKey.isEmpty) {
      throw Exception('Hubungkan Store Key cabang di menu Koneksi Cabang (Cloud) terlebih dahulu.');
    }

    final uri = Uri.parse('$apiBase/api/v1/sync/pickup-requests');
    final client = HttpClient()..connectionTimeout = _timeout;
    try {
      final request = await client.getUrl(uri).timeout(_timeout);
      request.headers.set('x-store-key', storeKey);
      request.headers.set('Accept', 'application/json');

      final response = await request.close().timeout(_timeout);
      final body = await response.transform(utf8.decoder).join();
      final decoded = jsonDecode(body);
      if (response.statusCode < 200 || response.statusCode >= 300) {
        final errMsg = decoded is Map ? (decoded['error'] ?? 'HTTP ${response.statusCode}') : 'HTTP ${response.statusCode}';
        throw Exception(errMsg.toString());
      }
      if (decoded is Map && decoded['pickup_requests'] is List) {
        return (decoded['pickup_requests'] as List)
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList();
      }
      return <Map<String, dynamic>>[];
    } finally {
      client.close(force: true);
    }
  }

  /// Perbarui status permintaan jemput (misal: 'picked_up' setelah diproses jadi Order, atau 'cancelled').
  Future<bool> updatePickupRequestStatus(int id, String status) async {
    final settings = await _settingsRepository.getAllSettings();
    final enabled = settings[AppConstants.keySyncEnabled] == '1';
    final apiBaseRaw = _normalizeBaseUrl(settings[AppConstants.keyApiBaseUrl] ?? '');
    final apiBase = apiBaseRaw.isNotEmpty ? apiBaseRaw : AppConstants.defaultApiBaseUrl;
    final storeKey = (settings[AppConstants.keyStoreKey] ?? '').trim();
    if (!enabled || storeKey.isEmpty) return false;
    return _postJson(
      '$apiBase/api/v1/sync/pickup-requests/status',
      storeKey,
      {'id': id, 'status': status},
    );
  }

  Future<int> _upsertSyncedCashiers(dynamic db, List cashiers) async {
    var count = 0;
    final now = DateTime.now().toUtc().toIso8601String();
    for (final c in cashiers) {
      if (c is! Map<String, dynamic>) continue;
      final username = (c['username'] ?? '').toString().trim().toLowerCase();
      final passwordHash = (c['password_hash'] ?? '').toString();
      final name = (c['name'] ?? '').toString().trim();
      final rawRole = (c['role'] ?? 'kasir').toString().trim().toLowerCase();
      final role = (rawRole == 'cuci' || rawRole == 'setrika' || rawRole == 'kurir' || rawRole == 'kasir') ? rawRole : 'kasir';
      final rawType = (c['commission_type'] ?? '').toString().trim().toLowerCase();
      final commType = (rawType == 'per_kg' || rawType == 'per_order') ? rawType : ((role == 'cuci' || role == 'setrika') ? 'per_kg' : 'per_order');
      final commRate = (c['commission_rate'] as num?)?.toInt() ?? 0;
      final isActive = (c['is_active'] == false) ? 0 : 1;
      final serverUpdatedAt = (c['updated_at'] ?? now).toString();
      if (username.isEmpty || passwordHash.isEmpty || name.isEmpty) continue;

      final existing = await db.query('users', where: 'username = ?', whereArgs: [username], limit: 1);
      if (existing.isEmpty) {
        // Jangan masukkan karyawan yang tidak ditugaskan ke cabang ini
        if (isActive == 0) continue;
        await db.insert('users', {
          'username': username,
          'password_hash': passwordHash,
          'name': name,
          'role': role,
          'commission_rate': commRate,
          'commission_type': commType,
          'is_active': 1,
          'created_at': now,
          'updated_at': serverUpdatedAt,
          'last_synced_at': now,
        });
      } else {
        // Jangan pernah menimpa akun owner lokal perangkat
        if ((existing.first['role'] ?? '').toString() == 'owner') continue;
        // Jangan timpa perubahan lokal yang belum sempat ter-push, kecuali server menonaktifkan/memindahkan cabang.
        final localSyncedAt = (existing.first['last_synced_at'] ?? '').toString().trim();
        if (localSyncedAt.isEmpty && isActive == 1) continue;
        await db.update(
          'users',
          {
            'password_hash': passwordHash,
            'name': name,
            'role': role,
            'commission_rate': commRate,
            'commission_type': commType,
            'is_active': isActive,
            'updated_at': serverUpdatedAt,
            'last_synced_at': now,
          },
          where: 'id = ?',
          whereArgs: [existing.first['id']],
        );
      }
      count++;
    }
    return count;
  }

  Future<int> _upsertSyncedCommissions(dynamic db, List reports) async {
    var count = 0;
    final now = DateTime.now().toUtc().toIso8601String();
    for (final r in reports) {
      if (r is! Map<String, dynamic>) continue;
      final uuid = (r['entity_uuid'] ?? '').toString().trim();
      final uname = (r['username'] ?? '').toString().trim().toLowerCase();
      final ename = (r['employee_name'] ?? uname).toString().trim();
      final role = (r['role'] ?? 'kasir').toString().trim().toLowerCase();
      final qty = (r['quantity'] as num?)?.toDouble() ?? 1;
      final rtype = (r['rate_type'] ?? 'per_kg').toString();
      final rate = (r['commission_rate'] as num?)?.toInt() ?? 0;
      final amt = (r['amount'] as num?)?.toInt() ?? 0;
      final inv = (r['invoice_no'] ?? '').toString().trim();
      final notes = (r['notes'] ?? '').toString().trim();
      final status = (r['status'] ?? 'pending').toString().trim().toLowerCase();
      final reportDate = _toLocalIso(r['report_date'] ?? now);
      final updatedAt = (r['updated_at'] ?? now).toString();
      if (uuid.isEmpty || uname.isEmpty) continue;

      final existing = await db.query('commissions', where: 'entity_uuid = ?', whereArgs: [uuid], limit: 1);
      if (existing.isEmpty) {
        // Pastikan ada baris employees pendamping untuk FK.
        int empId;
        final empRows = await db.query('employees', where: 'LOWER(name) = ?', whereArgs: [ename.toLowerCase()], limit: 1);
        if (empRows.isNotEmpty) {
          empId = empRows.first['id'] as int;
        } else {
          empId = await db.insert('employees', {
            'name': ename.isEmpty ? uname : ename,
            'role': role,
            'commission_rate': rate,
            'rate_type': rtype,
            'is_active': 1,
            'created_at': now,
          });
        }
        await db.insert('commissions', {
          'entity_uuid': uuid,
          'employee_id': empId,
          'username': uname,
          'employee_name': ename,
          'role': role,
          'invoice_no': inv.isEmpty ? null : inv,
          'quantity': qty,
          'rate_type': rtype,
          'commission_rate': rate,
          'amount': amt,
          'notes': notes.isEmpty ? null : notes,
          'status': status,
          'commission_date': reportDate,
          'created_at': now,
          'updated_at': updatedAt,
          'last_synced_at': now,
        });
      } else {
        final localSyncedAt = (existing.first['last_synced_at'] ?? '').toString().trim();
        final localStatus = (existing.first['status'] ?? 'pending').toString().trim().toLowerCase();
        // Jangan timpa keputusan approve/reject lokal yang belum sempat ter-push ke server.
        if (localSyncedAt.isEmpty && localStatus != 'pending' && status == 'pending') {
          continue;
        }
        await db.update(
          'commissions',
          {
            'quantity': qty,
            'rate_type': rtype,
            'commission_rate': rate,
            'amount': amt,
            'invoice_no': inv.isEmpty ? null : inv,
            'notes': notes.isEmpty ? null : notes,
            'status': status,
            'updated_at': updatedAt,
            'last_synced_at': now,
          },
          where: 'id = ?',
          whereArgs: [existing.first['id']],
        );
      }
      count++;
    }
    return count;
  }

  /// Menghapus baris duplikat lokal services & inventory_items (berdasarkan nama+satuan,
  /// mempertahankan baris terbaru / yang sudah tersinkron).
  Future<void> _deduplicateLocalServicesAndInventory(dynamic db) async {
    try {
      final svcRows = await db.query('services', orderBy: 'is_active DESC, last_synced_at DESC, id DESC');
      final seenSvc = <String>{};
      for (final row in svcRows) {
        final key = '${(row['name'] ?? '').toString().trim().toLowerCase()}|${(row['unit'] ?? 'kg').toString().trim().toLowerCase()}';
        if (seenSvc.contains(key)) {
          await db.update('services', {'is_active': 0}, where: 'id = ?', whereArgs: [row['id']]);
        } else {
          seenSvc.add(key);
        }
      }
      final invRows = await db.query('inventory_items', orderBy: 'last_synced_at DESC, id DESC');
      final seenInv = <String>{};
      for (final row in invRows) {
        final key = '${(row['name'] ?? '').toString().trim().toLowerCase()}|${(row['unit'] ?? 'pcs').toString().trim().toLowerCase()}';
        if (seenInv.contains(key)) {
          await db.delete('inventory_items', where: 'id = ?', whereArgs: [row['id']]);
        } else {
          seenInv.add(key);
        }
      }
    } catch (_) {
      // Aman diabaikan bila skema lama belum memiliki salah satu kolom.
    }
  }

  Future<Map<String, dynamic>?> _postJsonWithResponse(
    String url,
    String storeKey,
    Map<String, dynamic> body,
  ) async {
    final client = HttpClient()..connectionTimeout = _timeout;
    try {
      final request = await client.postUrl(Uri.parse(url)).timeout(_timeout);
      request.headers.set('x-store-key', storeKey);
      request.headers.set('Content-Type', 'application/json');
      request.add(utf8.encode(jsonEncode(body)));
      final response = await request.close().timeout(_timeout);
      final raw = await utf8.decoder.bind(response).join();
      if (response.statusCode < 200 || response.statusCode >= 300) {
        return null;
      }
      if (raw.trim().isEmpty) return <String, dynamic>{};
      final decoded = jsonDecode(raw);
      return decoded is Map<String, dynamic> ? decoded : <String, dynamic>{};
    } catch (_) {
      return null;
    } finally {
      client.close(force: true);
    }
  }

  Future<bool> _postJson(String url, String storeKey, Map<String, dynamic> body) async {
    return (await _postJsonWithResponse(url, storeKey, body)) != null;
  }
}
