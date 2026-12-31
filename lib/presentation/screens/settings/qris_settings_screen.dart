import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:flutter_laundry_offline_app/core/constants/app_constants.dart';
import 'package:flutter_laundry_offline_app/core/theme/app_theme.dart';
import 'package:flutter_laundry_offline_app/core/utils/qris_helper.dart';
import 'package:flutter_laundry_offline_app/data/repositories/audit_repository.dart';
import 'package:flutter_laundry_offline_app/data/repositories/settings_repository.dart';

class QrisSettingsScreen extends StatefulWidget {
  const QrisSettingsScreen({super.key});

  @override
  State<QrisSettingsScreen> createState() => _QrisSettingsScreenState();
}

class _QrisSettingsScreenState extends State<QrisSettingsScreen> {
  final SettingsRepository _settingsRepo = SettingsRepository();
  final AuditRepository _auditRepo = AuditRepository();

  final TextEditingController _staticQrisController = TextEditingController();
  final TextEditingController _amountController = TextEditingController();

  bool _isLoading = true;
  String? _generatedDynamicQris;

  @override
  void initState() {
    super.initState();
    _loadQris();
  }

  @override
  void dispose() {
    _staticQrisController.dispose();
    _amountController.dispose();
    super.dispose();
  }

  Future<void> _loadQris() async {
    final value = await _settingsRepo.getSetting(AppConstants.keyQrisPayload);
    if (mounted) {
      setState(() {
        _staticQrisController.text = value ?? '';
        _isLoading = false;
      });
    }
  }

  Future<void> _saveStaticQris() async {
    final payload = _staticQrisController.text.trim();
    if (payload.isNotEmpty && !QrisHelper.isValidQris(payload)) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Format atau checksum CRC-16 QRIS tidak valid. Periksa kembali teks QRIS Anda.',
          ),
          backgroundColor: AppThemeColors.error,
        ),
      );
      return;
    }

    await _settingsRepo.setSetting(AppConstants.keyQrisPayload, payload);
    await _auditRepo.log(
      action: 'UPDATE_QRIS_SETTING',
      entityType: 'settings',
      details: payload.isEmpty ? 'QRIS dikosongkan' : 'QRIS statis diperbarui',
    );

    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Payload QRIS berhasil disimpan'),
          backgroundColor: AppThemeColors.success,
        ),
      );
    }
  }

  Future<void> _scanQrisFromCamera() async {
    final scanned = await Navigator.push<String>(
      context,
      MaterialPageRoute(builder: (_) => const _QrisScannerPage()),
    );
    if (!mounted || scanned == null || scanned.trim().isEmpty) return;

    final payload = scanned.trim();
    setState(() {
      _staticQrisController.text = payload;
    });

    final valid = QrisHelper.isValidQris(payload);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          valid
              ? 'QRIS berhasil di-scan dan valid! Tekan "Simpan QRIS Statis".'
              : 'QR terbaca, tetapi checksum CRC-16 bukan QRIS valid. Periksa kembali.',
        ),
        backgroundColor: valid ? AppThemeColors.success : AppThemeColors.error,
      ),
    );
  }

  void _generateDynamic() {
    final staticPayload = _staticQrisController.text.trim();
    final amount = int.tryParse(_amountController.text.trim());

    if (amount == null || amount <= 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Masukkan nominal yang valid (> 0)'),
          backgroundColor: AppThemeColors.error,
        ),
      );
      return;
    }

    try {
      final result = QrisHelper.generateDynamicQris(
        staticQris: staticPayload,
        amount: amount,
      );
      setState(() => _generatedDynamicQris = result);
    } catch (e) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(e.toString().replaceFirst('Exception: ', '')),
          backgroundColor: AppThemeColors.error,
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppThemeColors.background,
      appBar: AppBar(
        title: const Text('Pengaturan QRIS Offline'),
        backgroundColor: AppThemeColors.primary,
        foregroundColor: Colors.white,
      ),
      body: _isLoading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.all(AppSpacing.lg),
              children: [
                Container(
                  padding: const EdgeInsets.all(AppSpacing.lg),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: AppRadius.lgRadius,
                    boxShadow: AppShadows.small,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Payload QRIS Statis Toko',
                        style: AppTypography.titleMedium.copyWith(
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(height: AppSpacing.xs),
                      Text(
                        'Tempel isi teks hasil scan QRIS statis toko Anda (dimulai dengan 000201...). Sistem memvalidasi checksum CRC-16 secara offline.',
                        style: AppTypography.bodySmall,
                      ),
                      const SizedBox(height: AppSpacing.md),
                      TextField(
                        controller: _staticQrisController,
                        maxLines: 4,
                        decoration: InputDecoration(
                          hintText: '00020101021126...',
                          border: OutlineInputBorder(
                            borderRadius: AppRadius.mdRadius,
                          ),
                        ),
                      ),
                      const SizedBox(height: AppSpacing.md),
                      SizedBox(
                        width: double.infinity,
                        child: OutlinedButton.icon(
                          onPressed: _scanQrisFromCamera,
                          icon: const Icon(Icons.qr_code_scanner, size: 18),
                          label: const Text('Scan QRIS Kamera'),
                          style: OutlinedButton.styleFrom(
                            foregroundColor: AppThemeColors.primary,
                            side: const BorderSide(color: AppThemeColors.primary),
                          ),
                        ),
                      ),
                      const SizedBox(height: AppSpacing.sm),
                      SizedBox(
                        width: double.infinity,
                        child: ElevatedButton.icon(
                          onPressed: _saveStaticQris,
                          style: ElevatedButton.styleFrom(
                            backgroundColor: AppThemeColors.primary,
                            foregroundColor: Colors.white,
                          ),
                          icon: const Icon(Icons.save, size: 18),
                          label: const Text('Simpan QRIS Statis'),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: AppSpacing.lg),
                Container(
                  padding: const EdgeInsets.all(AppSpacing.lg),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: AppRadius.lgRadius,
                    boxShadow: AppShadows.small,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Generator QRIS Dinamis Lokal',
                        style: AppTypography.titleMedium.copyWith(
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(height: AppSpacing.xs),
                      Text(
                        'Ubah QRIS statis menjadi QRIS bernominal otomatis (EMVCo Tag 54 + CRC-16) tanpa koneksi internet.',
                        style: AppTypography.bodySmall,
                      ),
                      const SizedBox(height: AppSpacing.md),
                      TextField(
                        controller: _amountController,
                        keyboardType: TextInputType.number,
                        decoration: InputDecoration(
                          labelText: 'Nominal Pembayaran (Rp)',
                          border: OutlineInputBorder(
                            borderRadius: AppRadius.mdRadius,
                          ),
                        ),
                      ),
                      const SizedBox(height: AppSpacing.md),
                      SizedBox(
                        width: double.infinity,
                        child: OutlinedButton.icon(
                          onPressed: _generateDynamic,
                          icon: const Icon(Icons.qr_code_2, size: 20),
                          label: const Text('Generate Payload Dinamis'),
                        ),
                      ),
                      if (_generatedDynamicQris != null) ...[
                        const SizedBox(height: AppSpacing.md),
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
                              SelectableText(
                                _generatedDynamicQris!,
                                style: AppTypography.bodySmall,
                              ),
                              const SizedBox(height: AppSpacing.sm),
                              Align(
                                alignment: Alignment.centerRight,
                                child: TextButton.icon(
                                  onPressed: () {
                                    Clipboard.setData(
                                      ClipboardData(
                                        text: _generatedDynamicQris!,
                                      ),
                                    );
                                    ScaffoldMessenger.of(context).showSnackBar(
                                      const SnackBar(
                                        content: Text(
                                          'Payload QRIS dinamis disalin',
                                        ),
                                      ),
                                    );
                                  },
                                  icon: const Icon(Icons.copy, size: 16),
                                  label: const Text('Salin Payload'),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
    );
  }
}

class _QrisScannerPage extends StatefulWidget {
  const _QrisScannerPage();

  @override
  State<_QrisScannerPage> createState() => _QrisScannerPageState();
}

class _QrisScannerPageState extends State<_QrisScannerPage> {
  final MobileScannerController _controller = MobileScannerController();
  bool _handled = false;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Scan QRIS Statis'),
        backgroundColor: AppThemeColors.primary,
        foregroundColor: Colors.white,
        actions: [
          IconButton(
            icon: const Icon(Icons.flash_on),
            tooltip: 'Senter',
            onPressed: () => _controller.toggleTorch(),
          ),
        ],
      ),
      body: Stack(
        children: [
          MobileScanner(
            controller: _controller,
            onDetect: (capture) {
              if (_handled) return;
              for (final barcode in capture.barcodes) {
                final raw = barcode.rawValue;
                if (raw != null && raw.trim().isNotEmpty) {
                  _handled = true;
                  Navigator.pop(context, raw.trim());
                  return;
                }
              }
            },
          ),
          Align(
            alignment: Alignment.bottomCenter,
            child: Container(
              width: double.infinity,
              padding: const EdgeInsets.all(AppSpacing.lg),
              color: Colors.black54,
              child: const Text(
                'Arahkan kamera ke kode QRIS statis toko Anda.',
                textAlign: TextAlign.center,
                style: TextStyle(color: Colors.white, fontSize: 13),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
