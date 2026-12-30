import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter_laundry_offline_app/core/services/tracking_sync_service.dart';
import 'package:flutter_laundry_offline_app/core/theme/app_theme.dart';

/// Onboarding setelah login pertama untuk menghubungkan Store Key cabang
/// (utama maupun cabang lain) dan mengambil profil usaha + status paket Pro/Free.
class StoreKeyOnboardingScreen extends StatefulWidget {
  final VoidCallback onComplete;

  const StoreKeyOnboardingScreen({
    super.key,
    required this.onComplete,
  });

  static const String prefKeyDone = 'store_key_onboarding_done';

  @override
  State<StoreKeyOnboardingScreen> createState() => _StoreKeyOnboardingScreenState();
}

class _StoreKeyOnboardingScreenState extends State<StoreKeyOnboardingScreen> {
  final _keyController = TextEditingController();
  final _syncService = TrackingSyncService();

  bool _loading = false;
  double _progress = 0.0;
  String _stepText = '';
  String? _error;
  Map<String, dynamic>? _fetchedData;

  @override
  void dispose() {
    _keyController.dispose();
    super.dispose();
  }

  Future<void> _connect() async {
    final key = _keyController.text.trim().toUpperCase();
    if (key.isEmpty) {
      setState(() => _error = 'Masukkan Store Key cabang terlebih dahulu.');
      return;
    }

    setState(() {
      _loading = true;
      _error = null;
      _progress = 0.15;
      _stepText = 'Memverifikasi Store Key ke server...';
    });

    try {
      await Future.delayed(const Duration(milliseconds: 250));
      if (!mounted) return;
      setState(() {
        _progress = 0.40;
        _stepText = 'Mengambil Nama Usaha, No. HP & Nama Owner...';
      });

      final data = await _syncService.verifyAndSaveStoreKey(storeKey: key);

      if (!mounted) return;
      setState(() {
        _progress = 0.72;
        _stepText = 'Memeriksa jenis paket (Pro / Free)...';
      });

      final isPro = (data['plan'] ?? 'free').toString() == 'pro';
      if (isPro) {
        await Future.delayed(const Duration(milliseconds: 200));
        if (!mounted) return;
        setState(() {
          _progress = 0.86;
          _stepText = 'Menyinkronkan data awal...';
        });
        try {
          await _syncService.syncNow();
        } catch (_) {
          // Jangan blokir onboarding jika sync awal terkendala jaringan;
          // auto-sync akan mencoba ulang di MainScreen.
        }
      } else {
        await Future.delayed(const Duration(milliseconds: 200));
      }

      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(StoreKeyOnboardingScreen.prefKeyDone, true);

      if (!mounted) return;
      setState(() {
        _progress = 1.0;
        _stepText = 'Data cabang berhasil dimuat!';
        _fetchedData = data;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _progress = 0.0;
        _stepText = '';
        _error = e.toString().replaceFirst('Exception: ', '');
      });
    }
  }

  Future<void> _skipOffline() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(StoreKeyOnboardingScreen.prefKeyDone, true);
    widget.onComplete();
  }

  @override
  Widget build(BuildContext context) {
    final data = _fetchedData;
    final isPro = data != null && (data['plan'] ?? 'free').toString() == 'pro';

    return Scaffold(
      backgroundColor: AppThemeColors.background,
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(AppSpacing.xl),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 440),
              child: Container(
                padding: const EdgeInsets.all(AppSpacing.xl),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: AppRadius.lgRadius,
                  border: Border.all(color: AppThemeColors.border),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Container(
                      width: 56,
                      height: 56,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: AppThemeColors.primarySurface,
                        borderRadius: AppRadius.mdRadius,
                      ),
                      child: Icon(
                        data != null ? Icons.verified_rounded : Icons.vpn_key_rounded,
                        color: AppThemeColors.primary,
                        size: 28,
                      ),
                    ),
                    const SizedBox(height: AppSpacing.lg),
                    Text(
                      data != null ? 'Cabang Terhubung' : 'Hubungkan Cabang (Store Key)',
                      style: AppTypography.headlineMedium.copyWith(
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(height: AppSpacing.xs),
                    Text(
                      data != null
                          ? 'Profil usaha dan status paket telah diambil otomatis dari server.'
                          : 'Masukkan Store Key 8 karakter milik cabang utama atau cabang lain dari email / Dashboard Owner.',
                      style: AppTypography.bodySmall.copyWith(
                        color: AppThemeColors.textSecondary,
                      ),
                    ),
                    const SizedBox(height: AppSpacing.lg),
                    if (data == null) ...[
                      TextField(
                        controller: _keyController,
                        enabled: !_loading,
                        textCapitalization: TextCapitalization.characters,
                        style: AppTypography.titleMedium.copyWith(
                          letterSpacing: 1.8,
                          fontWeight: FontWeight.w600,
                        ),
                        decoration: InputDecoration(
                          labelText: 'Store Key Cabang',
                          hintText: 'Contoh: A7K9M2P4',
                          prefixIcon: const Icon(Icons.vpn_key_outlined),
                          border: OutlineInputBorder(borderRadius: AppRadius.mdRadius),
                          filled: true,
                          fillColor: AppThemeColors.background,
                        ),
                        onSubmitted: (_) {
                          if (!_loading) _connect();
                        },
                      ),
                      if (_error != null) ...[
                        const SizedBox(height: AppSpacing.sm),
                        Text(
                          _error!,
                          style: AppTypography.bodySmall.copyWith(
                            color: AppThemeColors.error,
                          ),
                        ),
                      ],
                      if (_loading) ...[
                        const SizedBox(height: AppSpacing.lg),
                        ClipRRect(
                          borderRadius: BorderRadius.circular(8),
                          child: LinearProgressIndicator(
                            value: _progress > 0 ? _progress : null,
                            minHeight: 8,
                            color: AppThemeColors.primary,
                            backgroundColor: AppThemeColors.primarySurface,
                          ),
                        ),
                        const SizedBox(height: AppSpacing.xs),
                        Text(
                          _stepText,
                          textAlign: TextAlign.center,
                          style: AppTypography.bodySmall.copyWith(
                            color: AppThemeColors.primary,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ],
                      const SizedBox(height: AppSpacing.lg),
                      ElevatedButton.icon(
                        onPressed: _loading ? null : _connect,
                        icon: const Icon(Icons.cloud_download_outlined),
                        label: Text(_loading ? 'Mengambil Data...' : 'Hubungkan & Ambil Data'),
                        style: ElevatedButton.styleFrom(
                          backgroundColor: AppThemeColors.primary,
                          foregroundColor: Colors.white,
                          padding: const EdgeInsets.symmetric(vertical: 14),
                          shape: RoundedRectangleBorder(borderRadius: AppRadius.mdRadius),
                        ),
                      ),
                      const SizedBox(height: AppSpacing.sm),
                      TextButton(
                        onPressed: _loading ? null : _skipOffline,
                        child: Text(
                          'Lewati (Mode Offline Murni)',
                          style: AppTypography.bodySmall.copyWith(
                            color: AppThemeColors.textSecondary,
                          ),
                        ),
                      ),
                    ] else ...[
                      Container(
                        padding: const EdgeInsets.all(AppSpacing.md),
                        decoration: BoxDecoration(
                          color: AppThemeColors.background,
                          borderRadius: AppRadius.mdRadius,
                          border: Border.all(color: AppThemeColors.border),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            _infoRow('Nama Usaha', (data['tenant_name'] ?? '-').toString()),
                            _infoRow('Cabang', (data['outlet_name'] ?? '-').toString()),
                            _infoRow('Nama Owner', (data['owner_name'] ?? '-').toString().isEmpty ? '-' : data['owner_name'].toString()),
                            _infoRow('No. HP', (data['phone'] ?? '-').toString().isEmpty ? '-' : data['phone'].toString()),
                            const SizedBox(height: AppSpacing.xs),
                            Row(
                              children: [
                                Text(
                                  'Jenis Paket',
                                  style: AppTypography.bodySmall.copyWith(
                                    color: AppThemeColors.textSecondary,
                                  ),
                                ),
                                const Spacer(),
                                Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                                  decoration: BoxDecoration(
                                    color: isPro
                                        ? AppThemeColors.primarySurface
                                        : AppThemeColors.background,
                                    borderRadius: BorderRadius.circular(20),
                                    border: Border.all(
                                      color: isPro ? AppThemeColors.primary : AppThemeColors.border,
                                    ),
                                  ),
                                  child: Text(
                                    isPro ? 'PRO AKTIF' : 'FREE (OFFLINE)',
                                    style: AppTypography.labelSmall.copyWith(
                                      color: isPro ? AppThemeColors.primary : AppThemeColors.textSecondary,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: AppSpacing.sm),
                      Text(
                        isPro
                            ? 'Seluruh fitur Pro terbuka: sinkronisasi 2 arah, link tracking, antrean jemput, & cloud restore.'
                            : 'Fitur kasir offline aktif penuh. Fitur cloud & multi-cabang terkunci hingga upgrade ke Pro.',
                        style: AppTypography.bodySmall.copyWith(
                          color: AppThemeColors.textSecondary,
                        ),
                      ),
                      const SizedBox(height: AppSpacing.lg),
                      ElevatedButton(
                        onPressed: widget.onComplete,
                        style: ElevatedButton.styleFrom(
                          backgroundColor: AppThemeColors.primary,
                          foregroundColor: Colors.white,
                          padding: const EdgeInsets.symmetric(vertical: 14),
                          shape: RoundedRectangleBorder(borderRadius: AppRadius.mdRadius),
                        ),
                        child: const Text('Mulai Gunakan Aplikasi'),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _infoRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 96,
            child: Text(
              label,
              style: AppTypography.bodySmall.copyWith(color: AppThemeColors.textSecondary),
            ),
          ),
          Expanded(
            child: Text(
              value,
              textAlign: TextAlign.right,
              style: AppTypography.bodySmall.copyWith(fontWeight: FontWeight.w600),
            ),
          ),
        ],
      ),
    );
  }
}
