import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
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

  /// Kunci unik rilis untuk menyimpan status sudah ditutup / diklik update.
  String get releaseKey => '${latestVersion.trim()}+$buildNumber';
}

/// Pengecekan update APK eksternal dari server Go (`GET /api/v1/app/version`).
/// Tanpa dependensi pub baru (pure dart:io HttpClient + url_launcher + shared_preferences).
class AppUpdateService {
  static final AppUpdateService _instance = AppUpdateService._internal();
  factory AppUpdateService() => _instance;
  AppUpdateService._internal();

  final SettingsRepository _settingsRepository = SettingsRepository();
  static const Duration _timeout = Duration(seconds: 10);
  static const String _prefDismissedKey = 'simpun_dismissed_update_key';

  /// State reaktif agar banner di Halaman Depan langsung sinkron saat pop-up ditutup / diklik update.
  final ValueNotifier<AppUpdateInfo?> availableUpdateNotifier = ValueNotifier<AppUpdateInfo?>(null);

  bool _isDialogOpen = false;
  bool _isChecking = false;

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

  /// Mengecek apakah versi pembaruan ini sudah pernah ditutup atau diklik update oleh pengguna.
  Future<bool> isUpdateDismissed(AppUpdateInfo info) async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(_prefDismissedKey) == info.releaseKey;
  }

  /// Menyimpan bahwa versi pembaruan ini sudah ditutup/direspon,
  /// sehingga tidak muncul lagi di Halaman Depan maupun Koneksi Cabang sampai ada versi baru.
  Future<void> dismissUpdate(AppUpdateInfo info) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_prefDismissedKey, info.releaseKey);
    if (availableUpdateNotifier.value?.releaseKey == info.releaseKey) {
      availableUpdateNotifier.value = null;
    }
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

      final latestVersion = (decoded['latest_version'] ?? '1.0.0').toString().trim();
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

  /// Menampilkan pop-up pembaruan aplikasi dengan daftar Changelog yang bisa digulir
  /// dan tombol Close (X) + Tutup yang selalu tersedia.
  Future<void> showUpdateDialog(BuildContext context, AppUpdateInfo info) async {
    if (_isDialogOpen || !context.mounted) return;
    _isDialogOpen = true;
    final scrollController = ScrollController();

    Future<void> closeAndDismiss(BuildContext dialogCtx) async {
      await dismissUpdate(info);
      if (dialogCtx.mounted) Navigator.pop(dialogCtx);
    }

    try {
      await showDialog<void>(
        context: context,
        barrierDismissible: true,
        builder: (dialogCtx) => PopScope(
          canPop: true,
          onPopInvokedWithResult: (didPop, _) {
            if (didPop) {
              dismissUpdate(info);
            }
          },
          child: AlertDialog(
            shape: RoundedRectangleBorder(borderRadius: AppRadius.lgRadius),
            titlePadding: const EdgeInsets.fromLTRB(20, 14, 8, 0),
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
                IconButton(
                  icon: const Icon(Icons.close, color: AppThemeColors.textSecondary),
                  tooltip: 'Tutup',
                  onPressed: () => closeAndDismiss(dialogCtx),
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
                  if (info.forceUpdate) ...[
                    const SizedBox(height: AppSpacing.sm),
                    Text(
                      'Pembaruan ini sangat disarankan untuk kestabilan & keamanan.',
                      style: AppTypography.labelSmall.copyWith(
                        color: AppThemeColors.warning,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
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
              TextButton(
                onPressed: () => closeAndDismiss(dialogCtx),
                child: const Text('Tutup'),
              ),
              ElevatedButton.icon(
                onPressed: () async {
                  await dismissUpdate(info);
                  final uri = Uri.tryParse(info.downloadUrl);
                  if (uri != null &&
                      (uri.scheme == 'https' || uri.scheme == 'http') &&
                      uri.host.isNotEmpty) {
                    await launchUrl(uri, mode: LaunchMode.externalApplication);
                  }
                  if (dialogCtx.mounted) Navigator.pop(dialogCtx);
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

  /// Cek update ke server.
  /// - Jika versi sudah pernah ditutup / diklik update, pop-up & banner tidak muncul lagi
  ///   di Halaman Depan maupun Koneksi Cabang sampai ada update yang lebih baru.
  /// - Saat dipanggil diam-diam (`silent: true`) ketika aplikasi dibuka/reload, mencoba 1x ulang
  ///   jika koneksi awal belum siap.
  Future<void> checkAndPromptUpdate(BuildContext context, {bool silent = true}) async {
    if (_isChecking || _isDialogOpen) return;
    _isChecking = true;
    try {
      AppUpdateInfo? info;
      try {
        info = await fetchAvailableUpdate();
      } catch (_) {
        if (!silent) rethrow;
        // Coba sekali lagi saat cold-start / jaringan baru aktif.
        await Future.delayed(const Duration(seconds: 2));
        info = await fetchAvailableUpdate();
      }

      if (info == null) {
        availableUpdateNotifier.value = null;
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

      if (await isUpdateDismissed(info)) {
        availableUpdateNotifier.value = null;
        if (!silent && context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                'Info update v${info.latestVersion} sudah pernah ditutup/dibuka. Anda akan diberi tahu saat ada update baru.',
              ),
            ),
          );
        }
        return;
      }

      availableUpdateNotifier.value = info;
      if (!context.mounted) return;
      await showUpdateDialog(context, info);
    } catch (_) {
      if (!silent && context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Gagal mengecek pembaruan. Periksa koneksi internet.')),
        );
      }
    } finally {
      _isChecking = false;
    }
  }
}
