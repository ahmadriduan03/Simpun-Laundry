import 'package:flutter/material.dart';
import 'package:flutter_laundry_offline_app/core/constants/app_constants.dart';
import 'package:flutter_laundry_offline_app/core/services/app_update_service.dart';
import 'package:flutter_laundry_offline_app/core/services/tracking_sync_service.dart';
import 'package:flutter_laundry_offline_app/core/theme/app_theme.dart';
import 'package:flutter_laundry_offline_app/data/repositories/settings_repository.dart';
import 'package:flutter_laundry_offline_app/presentation/screens/onboarding/store_key_onboarding_screen.dart';

/// Menu Koneksi Cabang (Cloud) minimalis:
/// Store Key, Pulihkan dari Cloud (Pro), dan Cek Pembaruan Aplikasi.
class CloudConnectionScreen extends StatefulWidget {
  const CloudConnectionScreen({super.key});

  @override
  State<CloudConnectionScreen> createState() => _CloudConnectionScreenState();
}

class _CloudConnectionScreenState extends State<CloudConnectionScreen> {
  final _settingsRepo = SettingsRepository();
  final _syncService = TrackingSyncService();

  bool _loading = true;
  bool _busy = false;

  String _storeKey = '';
  String _plan = 'free';
  bool _enabled = false;

  @override
  void initState() {
    super.initState();
    _loadCurrent();
  }

  Future<void> _loadCurrent() async {
    final s = await _settingsRepo.getAllSettings();
    if (!mounted) return;
    setState(() {
      _storeKey = s[AppConstants.keyStoreKey] ?? '';
      _plan = s[AppConstants.keyCloudPlan] ?? 'free';
      _enabled = s[AppConstants.keySyncEnabled] == '1';
      _loading = false;
    });
  }

  Future<void> _openOnboardingConnect() async {
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (ctx) => StoreKeyOnboardingScreen(
          createOwnerAccount: false,
          onComplete: () => Navigator.pop(ctx),
        ),
      ),
    );
    if (mounted) {
      await _loadCurrent();
    }
  }

  Future<void> _syncNow() async {
    setState(() => _busy = true);
    try {
      final res = await _syncService.syncNow();
      await _loadCurrent();
      if (!mounted) return;
      final pushed = res['pushed'] ?? 0;
      final pulled = res['pulled'] ?? 0;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            _plan == 'pro'
                ? 'Sinkronisasi selesai (Kirim: $pushed, Tarik: $pulled • Paket PRO)'
                : 'Status paket diperbarui (${_plan.toUpperCase()})',
          ),
          backgroundColor: AppThemeColors.success,
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Gagal sinkronisasi: ${e.toString().replaceFirst('Exception: ', '')}',
          ),
          backgroundColor: AppThemeColors.error,
        ),
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _restoreFromCloud() async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: AppRadius.lgRadius),
        title: const Text('Pulihkan Data dari Cloud?'),
        content: const Text(
          'Seluruh data cabang (layanan, voucher, pelanggan & saldo deposit, order, item, & stok) akan ditarik dari server ke HP ini.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Batal')),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: ElevatedButton.styleFrom(
              backgroundColor: AppThemeColors.primary,
              foregroundColor: Colors.white,
            ),
            child: const Text('Pulihkan'),
          ),
        ],
      ),
    );
    if (confirm != true) return;

    setState(() => _busy = true);
    try {
      final count = await _syncService.restoreFromCloud();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Berhasil memulihkan $count data dari cloud'),
          backgroundColor: AppThemeColors.success,
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Gagal restore: ${e.toString().replaceFirst('Exception: ', '')}'),
          backgroundColor: AppThemeColors.error,
        ),
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String _maskKey(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return 'Belum terhubung';
    if (trimmed.length <= 4) return trimmed;
    return '${trimmed.substring(0, 2)}••••${trimmed.substring(trimmed.length - 2)}';
  }

  @override
  Widget build(BuildContext context) {
    final isPro = _enabled && _plan == 'pro';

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
                // 1. Store Key
                Container(
                  padding: const EdgeInsets.all(AppSpacing.lg),
                  decoration: BoxDecoration(
                    color: isPro ? AppThemeColors.primarySurface : Colors.white,
                    borderRadius: AppRadius.lgRadius,
                    border: Border.all(
                      color: isPro ? AppThemeColors.primary : AppThemeColors.border,
                    ),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        Icons.vpn_key_outlined,
                        color: isPro ? AppThemeColors.primary : AppThemeColors.textSecondary,
                      ),
                      const SizedBox(width: AppSpacing.md),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Store Key',
                              style: AppTypography.bodySmall.copyWith(
                                color: AppThemeColors.textSecondary,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              _maskKey(_storeKey),
                              style: AppTypography.titleMedium.copyWith(
                                fontWeight: FontWeight.w700,
                                letterSpacing: 1.2,
                              ),
                            ),
                          ],
                        ),
                      ),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                        decoration: BoxDecoration(
                          color: isPro ? AppThemeColors.primary : AppThemeColors.background,
                          borderRadius: BorderRadius.circular(20),
                        ),
                        child: Text(
                          _enabled ? _plan.toUpperCase() : 'OFFLINE',
                          style: AppTypography.labelSmall.copyWith(
                            color: isPro ? Colors.white : AppThemeColors.textSecondary,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: AppSpacing.lg),

                // Jika belum terhubung, buka onboarding Store Key; jika sudah terhubung, sediakan sync & ganti Store Key
                if (!_enabled) ...[
                  ElevatedButton.icon(
                    onPressed: _busy ? null : _openOnboardingConnect,
                    icon: const Icon(Icons.vpn_key_outlined),
                    label: const Text('Masukkan Store Key'),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppThemeColors.primary,
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(vertical: 14),
                      shape: RoundedRectangleBorder(borderRadius: AppRadius.mdRadius),
                    ),
                  ),
                  const SizedBox(height: AppSpacing.md),
                ] else ...[
                  ElevatedButton.icon(
                    onPressed: _busy ? null : _syncNow,
                    icon: _busy
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Colors.white,
                            ),
                          )
                        : const Icon(Icons.sync),
                    label: const Text('Sinkronkan & Cek Status Paket'),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppThemeColors.primary,
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(vertical: 14),
                      shape: RoundedRectangleBorder(borderRadius: AppRadius.mdRadius),
                    ),
                  ),
                  const SizedBox(height: AppSpacing.md),
                  OutlinedButton.icon(
                    onPressed: _busy ? null : _openOnboardingConnect,
                    icon: const Icon(Icons.vpn_key_outlined),
                    label: const Text('Ganti Store Key'),
                    style: OutlinedButton.styleFrom(
                      padding: const EdgeInsets.symmetric(vertical: 14),
                      shape: RoundedRectangleBorder(borderRadius: AppRadius.mdRadius),
                    ),
                  ),
                  const SizedBox(height: AppSpacing.md),
                ],

                // 2. Pulihkan dari Cloud (muncul saat Pro aktif)
                if (isPro) ...[
                  OutlinedButton.icon(
                    onPressed: _busy ? null : _restoreFromCloud,
                    icon: _busy
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.cloud_download_outlined),
                    label: const Text('Pulihkan dari Cloud'),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: AppThemeColors.primary,
                      side: const BorderSide(color: AppThemeColors.primary),
                      padding: const EdgeInsets.symmetric(vertical: 14),
                      shape: RoundedRectangleBorder(borderRadius: AppRadius.mdRadius),
                    ),
                  ),
                  const SizedBox(height: AppSpacing.md),
                ],

                // 3. Cek Pembaruan Aplikasi
                OutlinedButton.icon(
                  onPressed: _busy
                      ? null
                      : () => AppUpdateService().checkAndPromptUpdate(context, silent: false),
                  icon: const Icon(Icons.system_update_outlined),
                  label: const Text('Cek Pembaruan Aplikasi (v${AppConstants.appVersion})'),
                  style: OutlinedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(vertical: 14),
                    shape: RoundedRectangleBorder(borderRadius: AppRadius.mdRadius),
                  ),
                ),
              ],
            ),
    );
  }
}
