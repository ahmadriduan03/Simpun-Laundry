import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter_laundry_offline_app/core/services/tracking_sync_service.dart';
import 'package:flutter_laundry_offline_app/core/theme/app_theme.dart';
import 'package:flutter_laundry_offline_app/core/utils/password_helper.dart';
import 'package:flutter_laundry_offline_app/data/database/database_helper.dart';
import 'package:flutter_laundry_offline_app/data/models/user.dart';
import 'package:flutter_laundry_offline_app/data/repositories/user_repository.dart';
import 'package:flutter_laundry_offline_app/logic/cubits/auth/auth_cubit.dart';
import 'package:flutter_laundry_offline_app/logic/cubits/auth/auth_state.dart';

/// Onboarding 2 langkah (Solusi 2 — tanpa password default owner/admin123):
/// 1. Hubungkan Cabang via Store Key 8 karakter (atau lewati untuk mode offline).
/// 2. Buat sendiri Username & Password Owner untuk HP ini (saat setup pertama kali),
///    lalu langsung auto-login ke Dashboard.
class StoreKeyOnboardingScreen extends StatefulWidget {
  final VoidCallback onComplete;
  final bool createOwnerAccount;

  const StoreKeyOnboardingScreen({
    super.key,
    required this.onComplete,
    this.createOwnerAccount = false,
  });

  static const String prefKeyDone = 'store_key_onboarding_done';

  @override
  State<StoreKeyOnboardingScreen> createState() => _StoreKeyOnboardingScreenState();
}

class _StoreKeyOnboardingScreenState extends State<StoreKeyOnboardingScreen> {
  final _keyController = TextEditingController();
  final _nameController = TextEditingController();
  final _usernameController = TextEditingController();
  final _passwordController = TextEditingController();
  final _syncService = TrackingSyncService();

  bool _loading = false;
  bool _savingOwner = false;
  bool _obscurePassword = true;
  bool _showOwnerStep = false;
  bool _skippedStoreKey = false;

  double _progress = 0.0;
  String _stepText = '';
  String? _error;
  String? _ownerError;
  Map<String, dynamic>? _fetchedData;

  @override
  void dispose() {
    _keyController.dispose();
    _nameController.dispose();
    _usernameController.dispose();
    _passwordController.dispose();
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
      await Future.delayed(const Duration(milliseconds: 220));
      if (!mounted) return;
      setState(() {
        _progress = 0.42;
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
          // Jangan blokir onboarding jika jaringan sempat terkendala.
        }
      } else {
        await Future.delayed(const Duration(milliseconds: 200));
      }

      if (!widget.createOwnerAccount) {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setBool(StoreKeyOnboardingScreen.prefKeyDone, true);
      }

      final ownerName = (data['owner_name'] ?? '').toString().trim();
      if (ownerName.isNotEmpty && _nameController.text.isEmpty) {
        _nameController.text = ownerName;
      }

      if (!mounted) return;
      setState(() {
        _progress = 1.0;
        _stepText = 'Data cabang berhasil dimuat!';
        _fetchedData = data;
        _skippedStoreKey = false;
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

  Future<void> _skipStoreKey() async {
    if (!widget.createOwnerAccount) {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(StoreKeyOnboardingScreen.prefKeyDone, true);
      widget.onComplete();
      return;
    }
    setState(() {
      _skippedStoreKey = true;
      _showOwnerStep = true;
      _error = null;
    });
  }

  Future<void> _proceedFromStoreKey() async {
    if (widget.createOwnerAccount) {
      setState(() => _showOwnerStep = true);
      return;
    }
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(StoreKeyOnboardingScreen.prefKeyDone, true);
    widget.onComplete();
  }

  Future<void> _proceedAsEmployee() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(StoreKeyOnboardingScreen.prefKeyDone, true);
    if (!mounted) return;
    widget.onComplete();
  }

  Future<void> _createOwnerAndEnter() async {
    final name = _nameController.text.trim();
    final username = _usernameController.text.trim().toLowerCase();
    final password = _passwordController.text;

    if (name.isEmpty) {
      setState(() => _ownerError = 'Nama lengkap wajib diisi.');
      return;
    }
    final uErr = PasswordHelper.validateUsername(username);
    if (uErr != null) {
      setState(() => _ownerError = uErr);
      return;
    }
    final pErr = PasswordHelper.validatePassword(password);
    if (pErr != null) {
      setState(() => _ownerError = pErr);
      return;
    }

    setState(() {
      _savingOwner = true;
      _ownerError = null;
    });

    try {
      final db = await DatabaseHelper.instance.database;
      final hash = PasswordHelper.hashPassword(password);
      final now = DateTime.now().toIso8601String();

      // Ganti akun owner bawaan (jika masih ada) agar tidak ada password default
      // yang tersisa di perangkat.
      final existingOwners = await db.query(
        'users',
        where: 'role = ?',
        whereArgs: ['owner'],
        orderBy: 'id ASC',
        limit: 1,
      );
      if (existingOwners.isNotEmpty) {
        final ownerId = existingOwners.first['id'] as int;
        final conflict = await db.query(
          'users',
          columns: ['id'],
          where: 'username = ? AND id != ?',
          whereArgs: [username, ownerId],
          limit: 1,
        );
        if (conflict.isNotEmpty) {
          throw Exception(
            'Username "$username" sudah dipakai akun lain di cabang ini. Gunakan username berbeda.',
          );
        }
        await db.update(
          'users',
          {
            'username': username,
            'password_hash': hash,
            'name': name,
            'is_active': 1,
            'updated_at': now,
          },
          where: 'id = ?',
          whereArgs: [ownerId],
        );
      } else {
        await UserRepository().createUser(
          username: username,
          password: password,
          name: name,
          role: UserRole.owner,
        );
      }

      if (!mounted) return;
      final authCubit = context.read<AuthCubit>();
      await authCubit.login(username, password);
      if (!mounted) return;
      final authState = authCubit.state;
      if (authState is! AuthAuthenticated) {
        final msg = authState is AuthError
            ? authState.message
            : 'Gagal masuk otomatis dengan akun Owner baru. Silakan coba lagi.';
        setState(() {
          _savingOwner = false;
          _ownerError = msg;
        });
        return;
      }

      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(StoreKeyOnboardingScreen.prefKeyDone, true);

      if (!mounted) return;
      widget.onComplete();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _savingOwner = false;
        _ownerError = e.toString().replaceFirst('Exception: ', '');
      });
    }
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
                        _showOwnerStep
                            ? Icons.person_add_alt_1_rounded
                            : (data != null ? Icons.verified_rounded : Icons.vpn_key_rounded),
                        color: AppThemeColors.primary,
                        size: 28,
                      ),
                    ),
                    const SizedBox(height: AppSpacing.lg),
                    Text(
                      _showOwnerStep
                          ? 'Buat Akun Owner HP Ini'
                          : (data != null ? 'Cabang Terhubung' : 'Hubungkan Cabang (Store Key)'),
                      style: AppTypography.headlineMedium.copyWith(
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(height: AppSpacing.xs),
                    Text(
                      _showOwnerStep
                          ? (_skippedStoreKey
                              ? 'Mode offline aktif. Buat username & password Anda sendiri untuk mulai menggunakan aplikasi.'
                              : 'Buat username & password pribadi untuk HP cabang ini. Tidak memengaruhi password HP cabang lain.')
                          : (data != null
                              ? 'Profil usaha dan status paket telah diambil otomatis dari server.'
                              : 'Masukkan Store Key 8 karakter dari email atau Dashboard Owner (utama maupun cabang lain).'),
                      style: AppTypography.bodySmall.copyWith(
                        color: AppThemeColors.textSecondary,
                      ),
                    ),
                    const SizedBox(height: AppSpacing.lg),

                    // STEP 2: Buat Akun Owner Pribadi
                    if (_showOwnerStep) ...[
                      TextField(
                        controller: _nameController,
                        enabled: !_savingOwner,
                        textCapitalization: TextCapitalization.words,
                        decoration: InputDecoration(
                          labelText: 'Nama Lengkap',
                          hintText: 'Contoh: Budi Santoso',
                          prefixIcon: const Icon(Icons.badge_outlined),
                          border: OutlineInputBorder(borderRadius: AppRadius.mdRadius),
                          filled: true,
                          fillColor: AppThemeColors.background,
                        ),
                      ),
                      const SizedBox(height: AppSpacing.md),
                      TextField(
                        controller: _usernameController,
                        enabled: !_savingOwner,
                        decoration: InputDecoration(
                          labelText: 'Username Login',
                          hintText: 'Contoh: budi atau kasirutama',
                          prefixIcon: const Icon(Icons.person_outline),
                          border: OutlineInputBorder(borderRadius: AppRadius.mdRadius),
                          filled: true,
                          fillColor: AppThemeColors.background,
                        ),
                      ),
                      const SizedBox(height: AppSpacing.md),
                      TextField(
                        controller: _passwordController,
                        enabled: !_savingOwner,
                        obscureText: _obscurePassword,
                        decoration: InputDecoration(
                          labelText: 'Password',
                          hintText: 'Minimal 6 karakter',
                          prefixIcon: const Icon(Icons.lock_outline),
                          suffixIcon: IconButton(
                            icon: Icon(_obscurePassword ? Icons.visibility : Icons.visibility_off),
                            onPressed: () => setState(() => _obscurePassword = !_obscurePassword),
                          ),
                          border: OutlineInputBorder(borderRadius: AppRadius.mdRadius),
                          filled: true,
                          fillColor: AppThemeColors.background,
                        ),
                      ),
                      if (_ownerError != null) ...[
                        const SizedBox(height: AppSpacing.sm),
                        Text(
                          _ownerError!,
                          style: AppTypography.bodySmall.copyWith(color: AppThemeColors.error),
                        ),
                      ],
                      const SizedBox(height: AppSpacing.lg),
                      ElevatedButton.icon(
                        onPressed: _savingOwner ? null : _createOwnerAndEnter,
                        icon: _savingOwner
                            ? const SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                              )
                            : const Icon(Icons.check_circle_outline),
                        label: Text(_savingOwner ? 'Menyimpan...' : 'Simpan & Masuk Aplikasi'),
                        style: ElevatedButton.styleFrom(
                          backgroundColor: AppThemeColors.primary,
                          foregroundColor: Colors.white,
                          padding: const EdgeInsets.symmetric(vertical: 14),
                          shape: RoundedRectangleBorder(borderRadius: AppRadius.mdRadius),
                        ),
                      ),
                      const SizedBox(height: AppSpacing.xs),
                      TextButton(
                        onPressed: _savingOwner
                            ? null
                            : () => setState(() {
                                  _showOwnerStep = false;
                                  _ownerError = null;
                                }),
                        child: Text(
                          'Kembali ke Store Key',
                          style: AppTypography.bodySmall.copyWith(color: AppThemeColors.textSecondary),
                        ),
                      ),
                    ]
                    // STEP 1A: Input Store Key
                    else if (data == null) ...[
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
                        onPressed: _loading ? null : _skipStoreKey,
                        child: Text(
                          'Lewati (Mode Offline Murni)',
                          style: AppTypography.bodySmall.copyWith(
                            color: AppThemeColors.textSecondary,
                          ),
                        ),
                      ),
                    ]
                    // STEP 1B: Ringkasan Data Cabang
                    else ...[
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
                      if (widget.createOwnerAccount) ...[
                        ElevatedButton.icon(
                          onPressed: _proceedFromStoreKey,
                          icon: const Icon(Icons.admin_panel_settings_outlined),
                          label: const Text('Saya Owner (Buat Akun Owner)'),
                          style: ElevatedButton.styleFrom(
                            backgroundColor: AppThemeColors.primary,
                            foregroundColor: Colors.white,
                            padding: const EdgeInsets.symmetric(vertical: 14),
                            shape: RoundedRectangleBorder(borderRadius: AppRadius.mdRadius),
                          ),
                        ),
                        const SizedBox(height: AppSpacing.sm),
                        OutlinedButton.icon(
                          onPressed: _proceedAsEmployee,
                          icon: const Icon(Icons.badge_outlined),
                          label: const Text('Saya Karyawan (Langsung Login)'),
                          style: OutlinedButton.styleFrom(
                            foregroundColor: AppThemeColors.primary,
                            side: const BorderSide(color: AppThemeColors.primary),
                            padding: const EdgeInsets.symmetric(vertical: 14),
                            shape: RoundedRectangleBorder(borderRadius: AppRadius.mdRadius),
                          ),
                        ),
                      ] else
                        ElevatedButton(
                          onPressed: _proceedFromStoreKey,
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
