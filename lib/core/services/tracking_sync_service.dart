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

  String _normalizeBaseUrl(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return '';
    return trimmed.endsWith('/') ? trimmed.substring(0, trimmed.length - 1) : trimmed;
  }

  /// Validasi store_key ke GET /api/v1/sync/whoami dan simpan identitas cabang + status paket.
  Future<Map<String, dynamic>> verifyAndSaveStoreKey({
    String? apiBaseUrl,
    String? trackBaseUrl,
    required String storeKey,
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
      if (outletName.isNotEmpty) {
        await _settingsRepository.setSetting(AppConstants.keyLaundryName, outletName);
      }
      if (address.isNotEmpty) {
        await _settingsRepository.setSetting(AppConstants.keyLaundryAddress, address);
      }
      if (phone.isNotEmpty) {
        await _settingsRepository.setSetting(AppConstants.keyLaundryPhone, phone);
      }

      return data;
    } finally {
      client.close(force: true);
    }
  }

  /// Putuskan koneksi cloud lokal. Seluruh data SQLite tetap aman 100%.
  Future<void> disconnectCloud() async {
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
    final ids = <int>[];
    for (final row in rows) {
      try {
        final type = row['entity_type'] as String;
        final data = jsonDecode(row['payload_json'] as String) as Map<String, dynamic>;
        if (type == 'orders') {
          orders.add(data);
          ids.add(row['id'] as int);
        }
      } catch (_) {
        ids.add(row['id'] as int);
      }
    }

    if (orders.isEmpty) return 0;
    final ok = await _postJson('$apiBase/api/v1/sync/push', storeKey, {'orders': orders});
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

      // 1. Services
      final services = data['services'];
      if (services is List) {
        for (final s in services) {
          if (s is! Map<String, dynamic>) continue;
          final uuid = (s['entity_uuid'] ?? '').toString();
          if (uuid.isEmpty) continue;
          final existing = await db.query('services', where: 'entity_uuid = ?', whereArgs: [uuid], limit: 1);
          final row = {
            'entity_uuid': uuid,
            'name': (s['name'] ?? '').toString(),
            'unit': (s['unit'] ?? 'kg').toString(),
            'price': (s['price'] as num?)?.toInt() ?? 0,
            'duration_days': (s['duration_days'] as num?)?.toInt() ?? 3,
            'is_active': (s['is_active'] == false) ? 0 : 1,
            'last_synced_at': DateTime.now().toUtc().toIso8601String(),
          };
          if (existing.isEmpty) {
            await db.insert('services', row);
          } else {
            await db.update('services', row, where: 'entity_uuid = ?', whereArgs: [uuid]);
          }
          restored++;
        }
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
            'last_order_date': c['last_order_date']?.toString(),
            'updated_at': (c['updated_at'] ?? now).toString(),
            'last_synced_at': now,
          };
          if (existing.isEmpty) {
            await db.insert('customers', row);
          } else {
            await db.update('customers', row, where: 'id = ?', whereArgs: [existing.first['id']]);
          }
          restored++;
        }
      }

      // 2c. Cashiers (Pro lintas cabang — simpan hash PBKDF2 untuk login offline)
      final cashiers = data['cashiers'];
      if (cashiers is List) {
        restored += await _upsertSyncedCashiers(db, cashiers);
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
          final now = DateTime.now().toIso8601String();
          final row = {
            'entity_uuid': uuid,
            'tracking_token': (o['tracking_token'] ?? '').toString(),
            'invoice_no': inv,
            'customer_name': (o['customer_name'] ?? '-').toString(),
            'status': (o['status'] ?? 'pending').toString(),
            'rack_location': o['rack_location']?.toString(),
            'discount': (o['discount'] as num?)?.toInt() ?? 0,
            'total_price': (o['total_price'] as num?)?.toInt() ?? 0,
            'paid': (o['paid'] as num?)?.toInt() ?? 0,
            'order_date': (o['order_date'] ?? now).toString(),
            'due_date': o['due_date']?.toString(),
            'updated_at': (o['updated_at'] ?? now).toString(),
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

      // 4. Order Items
      final orderItems = data['order_items'];
      if (orderItems is List) {
        for (final it in orderItems) {
          if (it is! Map<String, dynamic>) continue;
          final uuid = (it['entity_uuid'] ?? '').toString();
          final orderUuid = (it['order_uuid'] ?? '').toString();
          final orderId = orderIdByUuid[orderUuid];
          if (uuid.isEmpty || orderId == null) continue;
          final existing = await db.query('order_items', where: 'entity_uuid = ?', whereArgs: [uuid], limit: 1);
          final row = {
            'entity_uuid': uuid,
            'order_id': orderId,
            'service_name': (it['service_name'] ?? '').toString(),
            'quantity': (it['quantity'] as num?)?.toDouble() ?? 1,
            'unit': (it['unit'] ?? 'kg').toString(),
            'price_per_unit': (it['unit_price'] as num?)?.toInt() ?? 0,
            'subtotal': (it['subtotal'] as num?)?.toInt() ?? 0,
          };
          if (existing.isEmpty) {
            await db.insert('order_items', row);
          } else {
            await db.update('order_items', row, where: 'entity_uuid = ?', whereArgs: [uuid]);
          }
          restored++;
        }
      }

      // 5. Inventory Items
      final invItems = data['inventory_items'];
      if (invItems is List) {
        for (final item in invItems) {
          if (item is! Map<String, dynamic>) continue;
          final uuid = (item['entity_uuid'] ?? '').toString();
          if (uuid.isEmpty) continue;
          final existing = await db.query('inventory_items', where: 'entity_uuid = ?', whereArgs: [uuid], limit: 1);
          final row = {
            'entity_uuid': uuid,
            'name': (item['name'] ?? '').toString(),
            'unit': (item['unit'] ?? 'pcs').toString(),
            'stock': (item['stock'] as num?)?.toDouble() ?? 0,
            'min_stock': (item['min_stock'] as num?)?.toDouble() ?? 0,
            'cost_per_unit': (item['cost_price'] as num?)?.toInt() ?? 0,
            'updated_at': (item['updated_at'] ?? DateTime.now().toIso8601String()).toString(),
          };
          if (existing.isEmpty) {
            await db.insert('inventory_items', row);
          } else {
            await db.update('inventory_items', row, where: 'entity_uuid = ?', whereArgs: [uuid]);
          }
          restored++;
        }
      }

      await _settingsRepository.setSetting(
        AppConstants.keyLastSyncedAt,
        DateTime.now().toUtc().toIso8601String(),
      );
      return restored;
    } finally {
      client.close(force: true);
    }
  }

  /// Sinkronisasi penuh (Push shift/audit/deposit/orders -> Pull services/vouchers/deposit/customers).
  Future<Map<String, int>> syncNow() async {
    final pushed = await pushOperationalUpdates();
    final pulled = await pullFromCloud();
    await _settingsRepository.setSetting(
      AppConstants.keyLastSyncedAt,
      DateTime.now().toUtc().toIso8601String(),
    );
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
        'opened_at': (s['opened_at'] ?? DateTime.now().toUtc().toIso8601String()).toString(),
        'closed_at': s['closed_at']?.toString(),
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
        'created_at': (a['created_at'] ?? DateTime.now().toUtc().toIso8601String()).toString(),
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
        'last_order_date': c['last_order_date']?.toString(),
        'updated_at': (c['updated_at'] ?? DateTime.now().toUtc().toIso8601String()).toString(),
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
        'created_at': (d['created_at'] ?? DateTime.now().toUtc().toIso8601String()).toString(),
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
      orderIds.add(o['id'] as int);
      orderPayload.add({
        'entity_uuid': uuid,
        'tracking_token': tok,
        'invoice_no': (o['invoice_no'] ?? '').toString(),
        'customer_name': (o['customer_name'] ?? '-').toString(),
        'status': (o['status'] ?? 'pending').toString(),
        'rack_location': (o['rack_location'] ?? '').toString(),
        'delivery_fee': (o['delivery_fee'] as num?)?.toInt() ?? 0,
        'discount': (o['discount'] as num?)?.toInt() ?? 0,
        'total_price': (o['total_price'] as num?)?.toInt() ?? 0,
        'paid': (o['paid'] as num?)?.toInt() ?? 0,
        'order_date': (o['order_date'] ?? DateTime.now().toUtc().toIso8601String()).toString(),
        'due_date': o['due_date']?.toString(),
        'updated_at': (o['updated_at'] ?? DateTime.now().toUtc().toIso8601String()).toString(),
      });
    }

    if (servicePayload.isEmpty && custPayload.isEmpty && shiftPayload.isEmpty && auditPayload.isEmpty && depPayload.isEmpty && orderPayload.isEmpty) {
      return pushed;
    }

    final ok = await _postJson('$apiBase/api/v1/sync/push', storeKey, {
      if (servicePayload.isNotEmpty) 'services': servicePayload,
      if (custPayload.isNotEmpty) 'customers': custPayload,
      if (orderPayload.isNotEmpty) 'orders': orderPayload,
      if (shiftPayload.isNotEmpty) 'cashier_shifts': shiftPayload,
      if (auditPayload.isNotEmpty) 'audit_logs': auditPayload,
      if (depPayload.isNotEmpty) 'deposit_transactions': depPayload,
    });
    if (!ok) return pushed;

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
    for (final id in shiftIds) {
      await db.update('cashier_shifts', {'last_synced_at': now}, where: 'id = ?', whereArgs: [id]);
    }
    for (final id in auditIds) {
      await db.update('audit_logs', {'last_synced_at': now}, where: 'id = ?', whereArgs: [id]);
    }
    for (final id in depIds) {
      await db.update('deposit_transactions', {'last_synced_at': now}, where: 'id = ?', whereArgs: [id]);
    }
    return pushed + serviceIds.length + custIds.length + orderIds.length + shiftIds.length + auditIds.length + depIds.length;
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

      // 1. Services (Server Wins)
      final services = decoded['services'];
      if (services is List) {
        for (final s in services) {
          if (s is! Map<String, dynamic>) continue;
          final uuid = (s['entity_uuid'] ?? '').toString();
          if (uuid.isEmpty) continue;
          final existing = await db.query('services', where: 'entity_uuid = ?', whereArgs: [uuid], limit: 1);
          final row = {
            'entity_uuid': uuid,
            'name': (s['name'] ?? '').toString(),
            'unit': (s['unit'] ?? 'kg').toString(),
            'price': (s['price'] as num?)?.toInt() ?? 0,
            'duration_days': (s['duration_days'] as num?)?.toInt() ?? 3,
            'is_active': (s['is_active'] == false) ? 0 : 1,
            'last_synced_at': DateTime.now().toUtc().toIso8601String(),
          };
          if (existing.isEmpty) {
            await db.insert('services', row);
          } else {
            await db.update('services', row, where: 'entity_uuid = ?', whereArgs: [uuid]);
          }
          pulled++;
        }
      }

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

      // 3. Customers (update saldo deposit & kuota hasil rekalkulasi SUM di server)
      final customers = decoded['customers'];
      if (customers is List) {
        for (final c in customers) {
          if (c is! Map<String, dynamic>) continue;
          final uuid = (c['entity_uuid'] ?? '').toString();
          if (uuid.isEmpty) continue;
          final existing = await db.query('customers', where: 'entity_uuid = ?', whereArgs: [uuid], limit: 1);
          if (existing.isNotEmpty) {
            await db.update(
              'customers',
              {
                'deposit_balance': (c['deposit_balance'] as num?)?.toInt() ?? 0,
                'quota_kg': (c['quota_kg'] as num?)?.toDouble() ?? 0,
                'loyalty_points': (c['loyalty_points'] as num?)?.toInt() ?? 0,
                'last_synced_at': DateTime.now().toUtc().toIso8601String(),
              },
              where: 'entity_uuid = ?',
              whereArgs: [uuid],
            );
            pulled++;
          }
        }
      }

      // 4. Cashiers (Pro lintas cabang — login tetap 100% offline)
      final cashiers = decoded['cashiers'];
      if (cashiers is List) {
        pulled += await _upsertSyncedCashiers(db, cashiers);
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
    final now = DateTime.now().toIso8601String();
    for (final c in cashiers) {
      if (c is! Map<String, dynamic>) continue;
      final username = (c['username'] ?? '').toString().trim().toLowerCase();
      final passwordHash = (c['password_hash'] ?? '').toString();
      final name = (c['name'] ?? '').toString().trim();
      final isActive = (c['is_active'] == false) ? 0 : 1;
      if (username.isEmpty || passwordHash.isEmpty || name.isEmpty) continue;

      final existing = await db.query('users', where: 'username = ?', whereArgs: [username], limit: 1);
      if (existing.isEmpty) {
        await db.insert('users', {
          'username': username,
          'password_hash': passwordHash,
          'name': name,
          'role': 'kasir',
          'is_active': isActive,
          'created_at': now,
          'updated_at': now,
        });
      } else {
        // Jangan pernah menimpa akun owner lokal perangkat
        if ((existing.first['role'] ?? '').toString() == 'owner') continue;
        await db.update(
          'users',
          {
            'password_hash': passwordHash,
            'name': name,
            'is_active': isActive,
            'updated_at': now,
          },
          where: 'id = ?',
          whereArgs: [existing.first['id']],
        );
      }
      count++;
    }
    return count;
  }

  Future<bool> _postJson(String url, String storeKey, Map<String, dynamic> body) async {
    final client = HttpClient()..connectionTimeout = _timeout;
    try {
      final request = await client.postUrl(Uri.parse(url)).timeout(_timeout);
      request.headers.set('x-store-key', storeKey);
      request.headers.set('Content-Type', 'application/json');
      request.add(utf8.encode(jsonEncode(body)));
      final response = await request.close().timeout(_timeout);
      await response.drain();
      return response.statusCode >= 200 && response.statusCode < 300;
    } catch (_) {
      return false;
    } finally {
      client.close(force: true);
    }
  }
}
