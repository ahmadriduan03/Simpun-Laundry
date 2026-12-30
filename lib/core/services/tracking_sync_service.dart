import 'dart:convert';
import 'dart:io';

import 'package:flutter_laundry_offline_app/core/constants/app_constants.dart';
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

      final outletName = (data['outlet_name'] ?? '').toString();
      final address = (data['address'] ?? '').toString();
      final phone = (data['phone'] ?? '').toString();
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
          'is_delivery': order.isDelivery,
          'courier_name': order.courierName ?? '',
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
