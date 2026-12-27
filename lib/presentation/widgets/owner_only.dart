import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_laundry_offline_app/core/theme/app_theme.dart';
import 'package:flutter_laundry_offline_app/data/models/user.dart';
import 'package:flutter_laundry_offline_app/logic/cubits/auth/auth_cubit.dart';
import 'package:flutter_laundry_offline_app/logic/cubits/auth/auth_state.dart';

/// True bila user yang sedang login adalah owner.
bool isOwnerOf(BuildContext context) {
  final state = context.read<AuthCubit>().state;
  return state is AuthAuthenticated && state.user.role == UserRole.owner;
}

/// Pembungkus layar khusus owner. Dipasang di layar tujuan (bukan hanya
/// menyembunyikan menu), jadi layar tetap terkunci walau dibuka dari jalur lain.
class OwnerOnly extends StatelessWidget {
  final Widget child;
  final String title;

  const OwnerOnly({super.key, required this.child, this.title = 'Akses Ditolak'});

  @override
  Widget build(BuildContext context) {
    if (isOwnerOf(context)) return child;

    return Scaffold(
      appBar: Navigator.of(context).canPop() ? AppBar(title: Text(title)) : null,
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(AppSpacing.xl),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.lock_outline, size: 56, color: AppThemeColors.textSecondary),
              const SizedBox(height: AppSpacing.md),
              Text(
                'Khusus Owner',
                style: AppTypography.titleLarge,
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: AppSpacing.sm),
              Text(
                'Halaman ini hanya bisa dibuka oleh akun owner.',
                style: AppTypography.bodyMedium.copyWith(
                  color: AppThemeColors.textSecondary,
                ),
                textAlign: TextAlign.center,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
