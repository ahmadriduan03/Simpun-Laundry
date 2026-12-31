import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:flutter_laundry_offline_app/core/constants/app_constants.dart';
import 'package:flutter_laundry_offline_app/core/theme/app_theme.dart';
import 'package:flutter_laundry_offline_app/data/repositories/settings_repository.dart';

/// Pengecekan update APK eksternal dari server Go (`GET /api/v1/app/version`).
/// Tanpa dependensi pub baru (pure dart:io HttpClient + url_launcher).
class AppUpdateService {
  static final AppUpdateService _instance = AppUpdateService._internal();
  factory AppUpdateService() => _instance;
  AppUpdateService._internal();

  final SettingsRepository _settingsRepository = SettingsRepository();
  static const Duration _timeout = Duration(seconds: 5);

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

  /// Cek update ke server. Jika `silent == true`, error/offline diabaikan diam-diam.
  Future<void> checkAndPromptUpdate(BuildContext context, {bool silent = true}) async {
    final rawBase = (await _settingsRepository.getSetting(AppConstants.keyApiBaseUrl) ?? '').trim();
    final effectiveBase = rawBase.isNotEmpty ? rawBase : AppConstants.defaultApiBaseUrl;
    final base = effectiveBase.endsWith('/') ? effectiveBase.substring(0, effectiveBase.length - 1) : effectiveBase;
    final client = HttpClient()..connectionTimeout = _timeout;
    try {
      final req = await client.getUrl(Uri.parse('$base/api/v1/app/version')).timeout(_timeout);
      req.headers.set('Accept', 'application/json');
      final res = await req.close().timeout(_timeout);
      final body = await res.transform(utf8.decoder).join();
      if (res.statusCode < 200 || res.statusCode >= 300) return;

      final decoded = jsonDecode(body);
      if (decoded is! Map<String, dynamic>) return;

      final latestVersion = (decoded['latest_version'] ?? '1.0.0').toString();
      final buildNumber = int.tryParse((decoded['build_number'] ?? '1').toString()) ?? 1;
      final downloadUrl = (decoded['download_url'] ?? '').toString().trim();
      final changelog = (decoded['changelog'] ?? '').toString().trim();
      final forceUpdate = decoded['force_update'] == true;

      if (!_isNewerVersion(latestVersion, buildNumber) || downloadUrl.isEmpty) {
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

      if (!context.mounted) return;
      await showDialog<void>(
        context: context,
        barrierDismissible: !forceUpdate,
        builder: (dialogCtx) => PopScope(
          canPop: !forceUpdate,
          child: AlertDialog(
            shape: RoundedRectangleBorder(borderRadius: AppRadius.lgRadius),
            title: Row(
              children: [
                const Icon(Icons.system_update, color: AppThemeColors.primary),
                const SizedBox(width: AppSpacing.sm),
                Expanded(child: Text('Update Tersedia v$latestVersion', style: AppTypography.titleMedium)),
              ],
            ),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Versi Anda: v${AppConstants.appVersion} (build ${AppConstants.appBuildNumber})\nVersi terbaru: v$latestVersion (build $buildNumber)',
                  style: AppTypography.bodySmall.copyWith(color: AppThemeColors.textSecondary),
                ),
                if (changelog.isNotEmpty) ...[
                  const SizedBox(height: AppSpacing.md),
                  Text('Catatan Perubahan:', style: AppTypography.labelMedium),
                  const SizedBox(height: AppSpacing.xs),
                  Text(changelog, style: AppTypography.bodySmall),
                ],
              ],
            ),
            actions: [
              if (!forceUpdate)
                TextButton(
                  onPressed: () => Navigator.pop(dialogCtx),
                  child: const Text('Nanti'),
                ),
              ElevatedButton.icon(
                onPressed: () async {
                  final uri = Uri.tryParse(downloadUrl);
                  if (uri != null &&
                      (uri.scheme == 'https' || uri.scheme == 'http') &&
                      uri.host.isNotEmpty) {
                    await launchUrl(uri, mode: LaunchMode.externalApplication);
                  }
                  if (!forceUpdate && dialogCtx.mounted) Navigator.pop(dialogCtx);
                },
                icon: const Icon(Icons.download, size: 18),
                label: const Text('Download Update'),
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppThemeColors.primary,
                  foregroundColor: Colors.white,
                ),
              ),
            ],
          ),
        ),
      );
    } catch (_) {
      if (!silent && context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Gagal mengecek pembaruan. Periksa koneksi internet.')),
        );
      }
    } finally {
      client.close(force: true);
    }
  }
}
