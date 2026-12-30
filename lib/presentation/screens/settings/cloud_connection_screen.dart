import 'package:flutter/material.dart';
import 'package:flutter_laundry_offline_app/core/constants/app_constants.dart';
import 'package:flutter_laundry_offline_app/core/services/app_update_service.dart';
import 'package:flutter_laundry_offline_app/core/services/tracking_sync_service.dart';
import 'package:flutter_laundry_offline_app/core/theme/app_theme.dart';
import 'package:flutter_laundry_offline_app/data/repositories/settings_repository.dart';

/// Pengaturan Koneksi Cabang (Cloud Sync & Link Tracking Publik).
/// Netral tanpa tombol beli/checkout agar sesuai kebijakan Google Play Billing.
class CloudConnectionScreen extends StatefulWidget {
  const CloudConnectionScreen({super.key});

  @override
  State<CloudConnectionScreen> createState() => _CloudConnectionScreenState();
}

class _CloudConnectionScreenState extends State<CloudConnectionScreen> {
  final _apiController = TextEditingController();
  final _trackController = TextEditingController();
  final _storeKeyController = TextEditingController();
  final _settingsRepo = SettingsRepository();
  final _syncService = TrackingSyncService();

  bool _loading = true;
  bool _busy = false;
  bool _obscureKey = true;

  String _plan = 'free';
  String _status = 'offline';
  String _expiresAt = '';
  String _lastSyncedAt = '';
  bool _enabled = false;

  @override
  void initState() {
    super.initState();
    _loadCurrent();
  }

  @override
  void dispose() {
    _apiController.dispose();
    _trackController.dispose();
    _storeKeyController.dispose();
    super.dispose();
  }

  Future<void> _loadCurrent() async {
    final s = await _settingsRepo.getAllSettings();
    if (!mounted) return;
    setState(() {
      _apiController.text = s[AppConstants.keyApiBaseUrl] ?? '';
      _trackController.text = s[AppConstants.keyTrackBaseUrl] ?? '';
      _storeKeyController.text = s[AppConstants.keyStoreKey] ?? '';
      _plan = s[AppConstants.keyCloudPlan] ?? 'free';
      _status = s[AppConstants.keyCloudStatus] ?? 'offline';
      _expiresAt = s[AppConstants.keyCloudExpiresAt] ?? '';
      _lastSyncedAt = s[AppConstants.keyLastSyncedAt] ?? '';
      _enabled = s[AppConstants.keySyncEnabled] == '1';
      _loading = false;
    });
  }

  Future<void> _connectAndVerify() async {
    setState(() => _busy = true);
    try {
      final data = await _syncService.verifyAndSaveStoreKey(
        apiBaseUrl: _apiController.text,
        trackBaseUrl: _trackController.text,
        storeKey: _storeKeyController.text,
      );
      await _loadCurrent();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Terhubung ke ${data['outlet_name'] ?? 'cabang'} (${(data['plan'] ?? 'free').toString().toUpperCase()})',
          ),
          backgroundColor: AppThemeColors.success,
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Gagal menghubungkan: ${e.toString().replaceFirst('Exception: ', '')}'),
          backgroundColor: AppThemeColors.error,
        ),
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _flushQueue() async {
    setState(() => _busy = true);
    try {
      final count = await _syncService.flushSyncQueue();
      await _loadCurrent();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(count > 0 ? '$count data berhasil dikirim ke server' : 'Antrean sync kosong atau server belum terjangkau'),
          backgroundColor: count > 0 ? AppThemeColors.success : AppThemeColors.primary,
        ),
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _disconnect() async {
    await _syncService.disconnectCloud();
    await _loadCurrent();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('Koneksi cloud diputuskan. Seluruh data lokal tetap aman.'),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppThemeColors.background,
      appBar: AppBar(
        title: const Text('Koneksi Cabang (Cloud)'),
        backgroundColor: AppThemeColors.primary,
        foregroundColor: Colors.white,
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.all(AppSpacing.lg),
              children: [
                Container(
                  padding: const EdgeInsets.all(AppSpacing.lg),
                  decoration: BoxDecoration(
                    color: _enabled && _plan == 'pro'
                        ? AppThemeColors.primarySurface
                        : Colors.white,
                    borderRadius: AppRadius.lgRadius,
                    border: Border.all(
                      color: _enabled && _plan == 'pro'
                          ? AppThemeColors.primary
                          : AppThemeColors.border,
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Icon(
                            _enabled ? Icons.cloud_done : Icons.cloud_off,
                            color: _enabled && _plan == 'pro'
                                ? AppThemeColors.primary
                                : AppThemeColors.textSecondary,
                          ),
                          const SizedBox(width: AppSpacing.sm),
                          Text(
                            _enabled ? 'Status: $_status (${_plan.toUpperCase()})' : 'Mode Offline Murni',
                            style: AppTypography.titleMedium,
                          ),
                        ],
                      ),
                      const SizedBox(height: AppSpacing.xs),
                      Text(
                        _enabled
                            ? 'Masa aktif: ${_expiresAt.isEmpty ? '-' : _expiresAt}\nSync terakhir: ${_lastSyncedAt.isEmpty ? 'Belum pernah' : _lastSyncedAt}'
                            : 'Biarkan kosong jika Anda hanya menggunakan aplikasi secara offline. Semua data tersimpan di HP ini.',
                        style: AppTypography.bodySmall.copyWith(
                          color: AppThemeColors.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: AppSpacing.lg),
                TextField(
                  controller: _apiController,
                  keyboardType: TextInputType.url,
                  decoration: InputDecoration(
                    labelText: 'URL API Server',
                    hintText: 'https://api.domainmu.id',
                    prefixIcon: const Icon(Icons.dns_outlined),
                    border: OutlineInputBorder(borderRadius: AppRadius.mdRadius),
                    filled: true,
                    fillColor: Colors.white,
                  ),
                ),
                const SizedBox(height: AppSpacing.md),
                TextField(
                  controller: _trackController,
                  keyboardType: TextInputType.url,
                  decoration: InputDecoration(
                    labelText: 'URL Tracking Publik',
                    hintText: 'https://track.domainmu.id',
                    prefixIcon: const Icon(Icons.track_changes_outlined),
                    border: OutlineInputBorder(borderRadius: AppRadius.mdRadius),
                    filled: true,
                    fillColor: Colors.white,
                  ),
                ),
                const SizedBox(height: AppSpacing.md),
                TextField(
                  controller: _storeKeyController,
                  obscureText: _obscureKey,
                  decoration: InputDecoration(
                    labelText: 'Store Key Cabang',
                    hintText: 'smp_xxxxxxxx...',
                    prefixIcon: const Icon(Icons.vpn_key_outlined),
                    suffixIcon: IconButton(
                      icon: Icon(_obscureKey ? Icons.visibility : Icons.visibility_off),
                      onPressed: () => setState(() => _obscureKey = !_obscureKey),
                    ),
                    border: OutlineInputBorder(borderRadius: AppRadius.mdRadius),
                    filled: true,
                    fillColor: Colors.white,
                  ),
                ),
                const SizedBox(height: AppSpacing.lg),
                ElevatedButton.icon(
                  onPressed: _busy ? null : _connectAndVerify,
                  icon: _busy
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                        )
                      : const Icon(Icons.sync),
                  label: Text(_enabled ? 'Perbarui Status Koneksi' : 'Hubungkan Cabang'),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppThemeColors.primary,
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(vertical: 14),
                    shape: RoundedRectangleBorder(borderRadius: AppRadius.mdRadius),
                  ),
                ),
                if (_enabled) ...[
                  const SizedBox(height: AppSpacing.md),
                  OutlinedButton.icon(
                    onPressed: _busy ? null : _flushQueue,
                    icon: const Icon(Icons.cloud_upload_outlined),
                    label: const Text('Kirim Antrean Sync Sekarang'),
                    style: OutlinedButton.styleFrom(
                      padding: const EdgeInsets.symmetric(vertical: 13),
                      shape: RoundedRectangleBorder(borderRadius: AppRadius.mdRadius),
                    ),
                  ),
                  const SizedBox(height: AppSpacing.sm),
                  TextButton.icon(
                    onPressed: _busy ? null : _disconnect,
                    icon: const Icon(Icons.link_off, color: AppThemeColors.error),
                    label: const Text(
                      'Putuskan Koneksi Cloud',
                      style: TextStyle(color: AppThemeColors.error),
                    ),
                  ),
                ],
                const SizedBox(height: AppSpacing.md),
                OutlinedButton.icon(
                  onPressed: _busy
                      ? null
                      : () => AppUpdateService().checkAndPromptUpdate(context, silent: false),
                  icon: const Icon(Icons.system_update_outlined),
                  label: const Text('Cek Pembaruan Aplikasi (v${AppConstants.appVersion})'),
                  style: OutlinedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(vertical: 13),
                    shape: RoundedRectangleBorder(borderRadius: AppRadius.mdRadius),
                  ),
                ),
              ],
            ),
    );
  }
}
