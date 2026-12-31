import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:flutter_laundry_offline_app/core/constants/app_constants.dart';
import 'package:flutter_laundry_offline_app/core/theme/app_theme.dart';
import 'package:flutter_laundry_offline_app/data/repositories/settings_repository.dart';

/// Informasi pembaruan aplikasi dari endpoint `GET /api/v1/app/version`.
class AppUpdateInfo {
  final String latestVersion;
  final int buildNumber;
  final String downloadUrl;
  final String changelog;
  final bool forceUpdate;

  const AppUpdateInfo({
    required this.latestVersion,
    required this.buildNumber,
    required this.downloadUrl,
    required this.changelog,
    required this.forceUpdate,
  });
}

/// Pengecekan update APK eksternal dari server Go (`GET /api/v1/app/version`).
/// Tanpa dependensi pub baru (pure dart:io HttpClient + url_launcher).
class AppUpdateService {
  static final AppUpdateService _instance = AppUpdateService._internal();
  factory AppUpdateService() => _instance;
  AppUpdateService._internal();

  final SettingsRepository _settingsRepository = SettingsRepository();
  static const Duration _timeout = Duration(seconds: 5);
  bool _isDialogOpen = false;
  int? _dismissedBuildNumber;

  /// Mengecek apakah versi server lebih baru dari versi aplikasi saat ini.
  bool _isNewerVersion(String remoteVersion, int remoteBuild) {
    if (remoteBuild > AppConstants.appBuildNumber) return true;
    final remoteParts = remoteVersion.split('.').map((e) => int.tryParse(e) ?? 0).toList();
    final localParts = AppConstants.appVersion.split('.').map((e) => int.tryParse(e) ?? 0).toList();
    for (var i = 0; i < 3; i++) {
      final r = i < remoteParts.length ? remoteParts[i] : 0;
      final l = i < localParts.length ? localParts[i] : 0;
      if (r > l) return true;
      if (r < l) return false;
    }
    return false;
  }

  /// Mengambil info update terbaru bila versi server lebih baru; null jika sudah terbaru/offline.
  Future<AppUpdateInfo?> fetchAvailableUpdate() async {
    final rawBase = (await _settingsRepository.getSetting(AppConstants.keyApiBaseUrl) ?? '').trim();
    final effectiveBase = rawBase.isNotEmpty ? rawBase : AppConstants.defaultApiBaseUrl;
    final base = effectiveBase.endsWith('/') ? effectiveBase.substring(0, effectiveBase.length - 1) : effectiveBase;
    final client = HttpClient()..connectionTimeout = _timeout;
    try {
      final req = await client.getUrl(Uri.parse('$base/api/v1/app/version')).timeout(_timeout);
      req.headers.set('Accept', 'application/json');
      final res = await req.close().timeout(_timeout);
      final body = await res.transform(utf8.decoder).join();
      if (res.statusCode < 200 || res.statusCode >= 300) return null;

      final decoded = jsonDecode(body);
      if (decoded is! Map<String, dynamic>) return null;

      final latestVersion = (decoded['latest_version'] ?? '1.0.0').toString();
      final buildNumber = int.tryParse((decoded['build_number'] ?? '1').toString()) ?? 1;
      final downloadUrl = (decoded['download_url'] ?? '').toString().trim();
      final changelog = (decoded['changelog'] ?? '').toString().trim();
      final forceUpdate = decoded['force_update'] == true;

      if (!_isNewerVersion(latestVersion, buildNumber) || downloadUrl.isEmpty) {
        return null;
      }
      return AppUpdateInfo(
        latestVersion: latestVersion,
        buildNumber: buildNumber,
        downloadUrl: downloadUrl,
        changelog: changelog,
        forceUpdate: forceUpdate,
      );
    } finally {
      client.close(force: true);
    }
  }

  /// Menampilkan pop-up pembaruan aplikasi dengan daftar Changelog yang bisa digulir.
  Future<void> showUpdateDialog(BuildContext context, AppUpdateInfo info) async {
    if (_isDialogOpen || !context.mounted) return;
    _isDialogOpen = true;
    final scrollController = ScrollController();
    try {
      await showDialog<void>(
        context: context,
        barrierDismissible: !info.forceUpdate,
        builder: (dialogCtx) => PopScope(
          canPop: !info.forceUpdate,
          child: AlertDialog(
            shape: RoundedRectangleBorder(borderRadius: AppRadius.lgRadius),
            title: Row(
              children: [
                const Icon(Icons.system_update, color: AppThemeColors.primary),
                const SizedBox(width: AppSpacing.sm),
                Expanded(
                  child: Text(
                    'Update Tersedia v${info.latestVersion}',
                    style: AppTypography.titleMedium.copyWith(fontWeight: FontWeight.w700),
                  ),
                ),
              ],
            ),
            content: SizedBox(
              width: double.maxFinite,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                    decoration: BoxDecoration(
                      color: AppThemeColors.primarySurface,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      'Versi Anda: v${AppConstants.appVersion} (build ${AppConstants.appBuildNumber})\nVersi terbaru: v${info.latestVersion} (build ${info.buildNumber})',
                      style: AppTypography.bodySmall.copyWith(
                        color: AppThemeColors.primary,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                  if (info.changelog.isNotEmpty) ...[
                    const SizedBox(height: AppSpacing.md),
                    Text(
                      'Catatan Perubahan (Changelog):',
                      style: AppTypography.labelMedium.copyWith(fontWeight: FontWeight.w600),
                    ),
                    const SizedBox(height: AppSpacing.xs),
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxHeight: 220),
                      child: Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: AppThemeColors.background,
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: AppThemeColors.border),
                        ),
                        child: Scrollbar(
                          controller: scrollController,
                          thumbVisibility: true,
                          child: SingleChildScrollView(
                            controller: scrollController,
                            child: Text(
                              info.changelog,
                              style: AppTypography.bodySmall.copyWith(height: 1.5),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
            actions: [
              if (!info.forceUpdate)
                TextButton(
                  onPressed: () {
                    _dismissedBuildNumber = info.buildNumber;
                    Navigator.pop(dialogCtx);
                  },
                  child: const Text('Nanti'),
                ),
              ElevatedButton.icon(
                onPressed: () async {
                  final uri = Uri.tryParse(info.downloadUrl);
                  if (uri != null &&
                      (uri.scheme == 'https' || uri.scheme == 'http') &&
                      uri.host.isNotEmpty) {
                    await launchUrl(uri, mode: LaunchMode.externalApplication);
                  }
                  if (!info.forceUpdate && dialogCtx.mounted) Navigator.pop(dialogCtx);
                },
                icon: const Icon(Icons.download, size: 18),
                label: const Text('Update Aplikasi'),
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppThemeColors.primary,
                  foregroundColor: Colors.white,
                ),
              ),
            ],
          ),
        ),
      );
    } finally {
      scrollController.dispose();
      _isDialogOpen = false;
    }
  }

  /// Cek update ke server. Jika `silent == true`, error/offline diabaikan diam-diam
  /// dan tidak memunculkan pop-up berulang jika build sudah ditekan "Nanti" pada sesi ini.
  Future<void> checkAndPromptUpdate(BuildContext context, {bool silent = true}) async {
    try {
      final info = await fetchAvailableUpdate();
      if (info == null) {
        if (!silent && context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('Aplikasi sudah menggunakan versi terbaru.'),
              backgroundColor: AppThemeColors.success,
            ),
          );
        }
        return;
      }
      if (silent && !info.forceUpdate && _dismissedBuildNumber == info.buildNumber) {
        return;
      }
      if (!context.mounted) return;
      await showUpdateDialog(context, info);
    } catch (_) {
      if (!silent && context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Gagal mengecek pembaruan. Periksa koneksi internet.')),
        );
      }
    }
  }
}
