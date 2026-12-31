import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:path/path.dart' as p;
import 'package:flutter_laundry_offline_app/core/services/backup_service.dart';
import 'package:flutter_laundry_offline_app/core/theme/app_theme.dart';
import 'package:flutter_laundry_offline_app/core/utils/date_formatter.dart';
import 'package:flutter_laundry_offline_app/logic/cubits/auth/auth_cubit.dart';
import 'package:flutter_laundry_offline_app/logic/cubits/backup/backup_cubit.dart';
import 'package:flutter_laundry_offline_app/logic/cubits/backup/backup_state.dart';

/// Backup & pulihkan data (khusus owner, dibungkus OwnerOnly saat dibuka).
class BackupScreen extends StatefulWidget {
  const BackupScreen({super.key});

  @override
  State<BackupScreen> createState() => _BackupScreenState();
}

class _BackupScreenState extends State<BackupScreen> {
  List<File> _files = [];

  @override
  void initState() {
    super.initState();
    context.read<BackupCubit>().loadBackups();
  }

  String _size(int bytes) {
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(0)} KB';
    return '${(bytes / 1024 / 1024).toStringAsFixed(1)} MB';
  }

  Future<void> _confirmRestore(File file) async {
    final cubit = context.read<BackupCubit>();
    final info = await cubit.inspect(file);
    if (info == null || !mounted) return;

    final ok = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Pulihkan Data?'),
        content: Text(
          'Data sekarang akan DIGANTI dengan isi backup:\n\n'
          '${info.name}\n'
          '${info.orders} order · ${info.customers} pelanggan · ${info.users} user\n\n'
          'Setelah dipulihkan Anda akan keluar dan perlu login ulang.',
          style: AppTypography.bodyMedium,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Batal'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            style: ElevatedButton.styleFrom(backgroundColor: AppThemeColors.error),
            child: const Text('Pulihkan', style: TextStyle(color: Colors.white)),
          ),
        ],
      ),
    );
    if (ok == true) cubit.restore(file);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Backup & Pulihkan Data')),
      body: BlocConsumer<BackupCubit, BackupState>(
        listener: (context, state) async {
          if (state is BackupListLoaded) {
            setState(() => _files = state.files);
          } else if (state is BackupCreated) {
            ScaffoldMessenger.of(context).showSnackBar(SnackBar(
              content: Text(
                  'Backup dibuat: ${state.info.orders} order, ${state.info.customers} pelanggan'),
              backgroundColor: AppThemeColors.success,
            ));
          } else if (state is BackupFailure) {
            ScaffoldMessenger.of(context).showSnackBar(SnackBar(
              content: Text(state.message),
              backgroundColor: AppThemeColors.error,
            ));
          } else if (state is BackupRestored) {
            await showDialog<void>(
              context: context,
              barrierDismissible: false,
              builder: (dialogContext) => AlertDialog(
                title: const Text('Data Dipulihkan'),
                content: Text(
                  '${state.info.orders} order dan ${state.info.customers} pelanggan '
                  'berhasil dipulihkan. Silakan login ulang.',
                ),
                actions: [
                  ElevatedButton(
                    onPressed: () => Navigator.pop(dialogContext),
                    child: const Text('Login Ulang'),
                  ),
                ],
              ),
            );
            if (!context.mounted) return;
            Navigator.of(context).popUntil((route) => route.isFirst);
            context.read<AuthCubit>().logout();
          }
        },
        builder: (context, state) {
          final busy = state is BackupBusy;
          return ListView(
            padding: const EdgeInsets.all(AppSpacing.lg),
            children: [
              Container(
                padding: const EdgeInsets.all(AppSpacing.md),
                decoration: BoxDecoration(
                  color: AppThemeColors.primarySurface,
                  borderRadius: AppRadius.mdRadius,
                ),
                child: Text(
                  'Backup menyimpan seluruh data (order, pelanggan, layanan, user, '
                  'pengaturan) di HP ini. Setelah membuat backup, tekan "Bagikan" '
                  'untuk menyimpannya ke Google Drive atau WhatsApp supaya data '
                  'aman bila HP hilang/rusak.',
                  style: AppTypography.bodySmall,
                ),
              ),
              const SizedBox(height: AppSpacing.md),
              SizedBox(
                height: 52,
                child: ElevatedButton.icon(
                  onPressed: busy ? null : () => context.read<BackupCubit>().createBackup(),
                  icon: busy
                      ? const SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                        )
                      : const Icon(Icons.backup),
                  label: Text(state is BackupBusy ? state.message : 'Buat Backup Sekarang'),
                ),
              ),
              const SizedBox(height: AppSpacing.lg),
              Text('Daftar Backup', style: AppTypography.titleMedium),
              const SizedBox(height: AppSpacing.sm),
              if (_files.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: AppSpacing.lg),
                  child: Text(
                    'Belum ada backup.',
                    style: AppTypography.bodyMedium
                        .copyWith(color: AppThemeColors.textSecondary),
                  ),
                ),
              ..._files.map((file) {
                FileStat? stat;
                try {
                  if (file.existsSync()) {
                    stat = file.statSync();
                  }
                } catch (_) {
                  stat = null;
                }
                if (stat == null) {
                  return const SizedBox.shrink();
                }
                return Card(
                  margin: const EdgeInsets.only(bottom: AppSpacing.sm),
                  child: Padding(
                    padding: const EdgeInsets.all(AppSpacing.md),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          p.basename(file.path).replaceFirst(BackupService.filePrefix, ''),
                          style: AppTypography.titleSmall,
                          overflow: TextOverflow.ellipsis,
                        ),
                        const SizedBox(height: 2),
                        Text(
                          '${DateFormatter.formatDateTime(stat.modified)} · ${_size(stat.size)}',
                          style: AppTypography.bodySmall
                              .copyWith(color: AppThemeColors.textSecondary),
                        ),
                        const SizedBox(height: AppSpacing.sm),
                        Wrap(
                          spacing: AppSpacing.sm,
                          children: [
                            OutlinedButton.icon(
                              onPressed: busy
                                  ? null
                                  : () => context.read<BackupCubit>().share(file),
                              icon: const Icon(Icons.share, size: 18),
                              label: const Text('Bagikan'),
                            ),
                            OutlinedButton.icon(
                              onPressed: busy ? null : () => _confirmRestore(file),
                              icon: const Icon(Icons.restore, size: 18),
                              label: const Text('Pulihkan'),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                );
              }),
            ],
          );
        },
      ),
    );
  }
}
