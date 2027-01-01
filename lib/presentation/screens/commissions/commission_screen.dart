import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_laundry_offline_app/core/constants/app_constants.dart';
import 'package:flutter_laundry_offline_app/core/theme/app_theme.dart';
import 'package:flutter_laundry_offline_app/core/utils/currency_formatter.dart';
import 'package:flutter_laundry_offline_app/core/utils/date_formatter.dart';
import 'package:flutter_laundry_offline_app/data/models/commission.dart';
import 'package:flutter_laundry_offline_app/data/models/user.dart';
import 'package:flutter_laundry_offline_app/data/repositories/commission_repository.dart';
import 'package:flutter_laundry_offline_app/data/repositories/settings_repository.dart';
import 'package:flutter_laundry_offline_app/data/repositories/user_repository.dart';
import 'package:flutter_laundry_offline_app/logic/cubits/auth/auth_cubit.dart';

/// Halaman Komisi Karyawan / Borongan terpadu:
/// - Mode Owner (`currentUser == null` atau `owner`): memilih user dari `Tambah User`, mencatat
///   komisi langsung (`approved`), serta memverifikasi laporan harian karyawan (`pending` -> `approved`/`rejected`).
/// - Mode Karyawan (`currentUser != null` non-owner): menampilkan nama cabang, aturan komisi,
///   form Lapor Kerja Hari Ini (`pending`), estimasi hari ini, dan rekap gaji komisi 1 bulan.
class CommissionScreen extends StatefulWidget {
  final User? currentUser;
  final bool showLogoutButton;

  const CommissionScreen({
    super.key,
    this.currentUser,
    this.showLogoutButton = false,
  });

  @override
  State<CommissionScreen> createState() => _CommissionScreenState();
}

class _CommissionScreenState extends State<CommissionScreen> {
  final CommissionRepository _repo = CommissionRepository();
  final UserRepository _userRepo = UserRepository();
  final SettingsRepository _settingsRepo = SettingsRepository();

  bool _isLoading = true;
  String _branchName = '';
  List<User> _staffUsers = [];
  List<CommissionEntry> _entries = [];
  Map<String, dynamic> _comparison = const {
    'total_orders': 0,
    'delivery_orders': 0,
    'total_kg': 0.0,
  };

  bool get _isEmployeeMode =>
      widget.currentUser != null && widget.currentUser!.role.isEmployee;

  @override
  void initState() {
    super.initState();
    _loadData();
  }

  Future<void> _loadData() async {
    setState(() => _isLoading = true);
    try {
      final settings = await _settingsRepo.getAllSettings();
      final branch = (settings[AppConstants.keyLaundryName] ?? '').trim();
      final now = DateTime.now();

      if (_isEmployeeMode) {
        final entries = await _repo.getCommissionsByMonth(
          now,
          username: widget.currentUser!.username,
        );
        if (!mounted) return;
        setState(() {
          _branchName = branch;
          _entries = entries;
          _isLoading = false;
        });
      } else {
        final allUsers = await _userRepo.getActiveUsers();
        final staff = allUsers.where((u) => u.role.isEmployee).toList();
        final entries = await _repo.getCommissionsByMonth(now);
        final comparison = await _repo.getPeriodComparison(now);
        if (!mounted) return;
        setState(() {
          _branchName = branch;
          _staffUsers = staff;
          _entries = entries;
          _comparison = comparison;
          _isLoading = false;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  void _showRecordCommissionDialog(User targetUser, {required bool isOwnerEntry}) {
    final qtyCtrl = TextEditingController(text: '1');
    final invCtrl = TextEditingController();
    final notesCtrl = TextEditingController();
    final isPerKg = targetUser.commissionType == 'per_kg';
    final requireInvoice = !isOwnerEntry &&
        (targetUser.role == UserRole.cuci || targetUser.role == UserRole.setrika);
    String? lookupMsg;
    bool lookupIsError = false;
    bool isCheckingInvoice = false;

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (dlgCtx, setDlg) => AlertDialog(
          shape: RoundedRectangleBorder(borderRadius: AppRadius.lgRadius),
          title: Text(
            isOwnerEntry
                ? 'Catat Komisi: ${targetUser.name}'
                : 'Lapor Kerja Hari Ini',
          ),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: AppThemeColors.primarySurface,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    '${targetUser.name} (${targetUser.role.displayName})\nTarif: ${CurrencyFormatter.format(targetUser.commissionRate)} / ${isPerKg ? 'kg' : 'order'}',
                    style: AppTypography.bodySmall.copyWith(
                      color: AppThemeColors.primary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                const SizedBox(height: AppSpacing.md),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: TextField(
                        controller: invCtrl,
                        textCapitalization: TextCapitalization.characters,
                        decoration: InputDecoration(
                          labelText: requireInvoice ? 'No. Invoice (Wajib)' : 'No. Invoice (Opsional)',
                          hintText: 'LNDR-...',
                          border: OutlineInputBorder(borderRadius: AppRadius.mdRadius),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    SizedBox(
                      height: 52,
                      child: OutlinedButton(
                        onPressed: isCheckingInvoice
                            ? null
                            : () async {
                                final raw = invCtrl.text.trim();
                                if (raw.isEmpty) {
                                  setDlg(() {
                                    lookupMsg = 'Isi No. Invoice terlebih dahulu.';
                                    lookupIsError = true;
                                  });
                                  return;
                                }
                                setDlg(() => isCheckingInvoice = true);
                                final isDup = await _repo.hasDuplicateInvoiceClaim(
                                  invoiceNo: raw,
                                  role: targetUser.role.value,
                                );
                                if (!dlgCtx.mounted) return;
                                if (isDup) {
                                  setDlg(() {
                                    isCheckingInvoice = false;
                                    lookupMsg = 'Invoice sudah pernah diklaim untuk role ${targetUser.role.displayName}!';
                                    lookupIsError = true;
                                  });
                                  return;
                                }
                                final found = await _repo.findOrderForClaim(raw);
                                if (!dlgCtx.mounted) return;
                                if (found == null) {
                                  setDlg(() {
                                    isCheckingInvoice = false;
                                    lookupMsg = 'Nota belum ditemukan di HP ini (pastikan sudah sync).';
                                    lookupIsError = true;
                                  });
                                  return;
                                }
                                final totalKg = (found['total_kg'] as num?)?.toDouble() ?? 0;
                                if (isPerKg && totalKg > 0) {
                                  qtyCtrl.text = totalKg.toStringAsFixed(1);
                                }
                                setDlg(() {
                                  isCheckingInvoice = false;
                                  lookupMsg = 'Ditemukan: ${found['customer_name']} • ${totalKg.toStringAsFixed(1)} kg';
                                  lookupIsError = false;
                                });
                              },
                        child: const Text('Cek Nota'),
                      ),
                    ),
                  ],
                ),
                if (lookupMsg != null) ...[
                  const SizedBox(height: 6),
                  Text(
                    lookupMsg!,
                    style: AppTypography.bodySmall.copyWith(
                      color: lookupIsError ? AppThemeColors.error : AppThemeColors.success,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ],
                const SizedBox(height: AppSpacing.sm),
                TextField(
                  controller: qtyCtrl,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  decoration: InputDecoration(
                    labelText: isPerKg ? 'Jumlah Berat (kg)' : 'Jumlah Order',
                    border: OutlineInputBorder(borderRadius: AppRadius.mdRadius),
                  ),
                ),
                const SizedBox(height: AppSpacing.sm),
                TextField(
                  controller: notesCtrl,
                  decoration: InputDecoration(
                    labelText: 'Catatan (Opsional)',
                    border: OutlineInputBorder(borderRadius: AppRadius.mdRadius),
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Batal')),
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: AppThemeColors.primary,
                foregroundColor: Colors.white,
              ),
              onPressed: () async {
                final messenger = ScaffoldMessenger.of(context);
                final invText = invCtrl.text.trim();
                if (requireInvoice && invText.isEmpty) {
                  setDlg(() {
                    lookupMsg = 'No. Invoice wajib diisi untuk role ${targetUser.role.displayName}.';
                    lookupIsError = true;
                  });
                  return;
                }
                final qty = double.tryParse(qtyCtrl.text.trim().replaceAll(',', '.')) ?? 0;
                if (qty <= 0) {
                  messenger.showSnackBar(
                    const SnackBar(
                      content: Text('Jumlah harus lebih dari 0'),
                      backgroundColor: AppThemeColors.error,
                    ),
                  );
                  return;
                }
                final nav = Navigator.of(ctx);
                try {
                  await _repo.addUserCommission(
                    user: targetUser,
                    quantity: qty,
                    invoiceNo: invText.isEmpty ? null : invText,
                    notes: notesCtrl.text.trim().isEmpty ? null : notesCtrl.text,
                    autoApproved: isOwnerEntry,
                  );
                  nav.pop();
                  messenger.showSnackBar(
                    SnackBar(
                      content: Text(
                        isOwnerEntry
                            ? 'Komisi dicatat & langsung disetujui'
                            : 'Laporan terkirim (Menunggu verifikasi Owner)',
                      ),
                      backgroundColor: AppThemeColors.success,
                    ),
                  );
                  await _loadData();
                } catch (e) {
                  if (!dlgCtx.mounted) return;
                  setDlg(() {
                    lookupMsg = e.toString().replaceFirst('Exception: ', '');
                    lookupIsError = true;
                  });
                }
              },
              child: Text(isOwnerEntry ? 'Catat' : 'Kirim Laporan'),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _setStatus(CommissionEntry entry, String status) async {
    if (entry.id == null) return;
    try {
      await _repo.updateCommissionStatus(entry.id!, status);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(status == 'approved' ? 'Laporan disetujui' : 'Laporan ditolak'),
          backgroundColor: status == 'approved' ? AppThemeColors.success : AppThemeColors.error,
        ),
      );
      await _loadData();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(e.toString().replaceFirst('Exception: ', '')),
          backgroundColor: AppThemeColors.error,
        ),
      );
    }
  }

  Widget _buildStatusBadge(String status) {
    Color bg;
    Color fg;
    String label;
    switch (status) {
      case 'approved':
        bg = AppThemeColors.success.withValues(alpha: 0.12);
        fg = AppThemeColors.success;
        label = 'Disetujui';
        break;
      case 'rejected':
        bg = AppThemeColors.error.withValues(alpha: 0.12);
        fg = AppThemeColors.error;
        label = 'Ditolak';
        break;
      default:
        bg = AppThemeColors.warning.withValues(alpha: 0.14);
        fg = AppThemeColors.warning;
        label = 'Menunggu';
    }
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(6)),
      child: Text(label, style: AppTypography.labelSmall.copyWith(color: fg, fontWeight: FontWeight.w600)),
    );
  }

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    final approvedTotal = _entries
        .where((e) => e.status == 'approved')
        .fold<int>(0, (sum, e) => sum + e.amount);
    final pendingTotal = _entries
        .where((e) => e.status == 'pending')
        .fold<int>(0, (sum, e) => sum + e.amount);
    final todayTotal = _entries
        .where((e) =>
            e.status != 'rejected' &&
            e.commissionDate.year == now.year &&
            e.commissionDate.month == now.month &&
            e.commissionDate.day == now.day)
        .fold<int>(0, (sum, e) => sum + e.amount);

    return Scaffold(
      backgroundColor: AppThemeColors.background,
      appBar: AppBar(
        title: Text(_isEmployeeMode ? 'Komisi & Laporan Saya' : 'Komisi Karyawan / Borongan'),
        backgroundColor: AppThemeColors.primary,
        foregroundColor: Colors.white,
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh),
            tooltip: 'Muat ulang',
            onPressed: _loadData,
          ),
          if (widget.showLogoutButton)
            IconButton(
              icon: const Icon(Icons.logout),
              tooltip: 'Keluar',
              onPressed: () => context.read<AuthCubit>().logout(),
            ),
        ],
      ),
      floatingActionButton: _isEmployeeMode
          ? FloatingActionButton.extended(
              onPressed: () => _showRecordCommissionDialog(widget.currentUser!, isOwnerEntry: false),
              backgroundColor: AppThemeColors.primary,
              foregroundColor: Colors.white,
              icon: const Icon(Icons.add_task),
              label: const Text('Lapor Kerja'),
            )
          : null,
      body: _isLoading
          ? const Center(child: CircularProgressIndicator())
          : RefreshIndicator(
              onRefresh: _loadData,
              child: ListView(
                padding: const EdgeInsets.all(AppSpacing.lg),
                children: [
                  if (_isEmployeeMode) ...[
                    Container(
                      padding: const EdgeInsets.all(AppSpacing.lg),
                      decoration: BoxDecoration(
                        gradient: AppThemeColors.primaryGradient,
                        borderRadius: AppRadius.lgRadius,
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            widget.currentUser!.name,
                            style: AppTypography.titleLarge.copyWith(color: Colors.white, fontWeight: FontWeight.bold),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            '${widget.currentUser!.role.displayName}${_branchName.isNotEmpty ? ' • $_branchName' : ''}',
                            style: AppTypography.bodySmall.copyWith(color: Colors.white70),
                          ),
                          const SizedBox(height: AppSpacing.sm),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                            decoration: BoxDecoration(
                              color: Colors.white.withValues(alpha: 0.2),
                              borderRadius: BorderRadius.circular(20),
                            ),
                            child: Text(
                              'Tarif: ${CurrencyFormatter.format(widget.currentUser!.commissionRate)} / ${widget.currentUser!.commissionType == 'per_kg' ? 'kg' : 'order'}',
                              style: AppTypography.labelSmall.copyWith(color: Colors.white, fontWeight: FontWeight.w600),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: AppSpacing.md),
                  ],

                  // Summary Cards
                  Row(
                    children: [
                      Expanded(
                        child: Container(
                          padding: const EdgeInsets.all(AppSpacing.md),
                          decoration: BoxDecoration(
                            color: Colors.white,
                            borderRadius: AppRadius.mdRadius,
                            boxShadow: AppShadows.small,
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text('Disetujui Bulan Ini', style: AppTypography.labelSmall.copyWith(color: AppThemeColors.textSecondary)),
                              const SizedBox(height: 4),
                              Text(
                                CurrencyFormatter.format(approvedTotal),
                                style: AppTypography.titleMedium.copyWith(color: AppThemeColors.success, fontWeight: FontWeight.bold),
                              ),
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(width: AppSpacing.sm),
                      Expanded(
                        child: Container(
                          padding: const EdgeInsets.all(AppSpacing.md),
                          decoration: BoxDecoration(
                            color: Colors.white,
                            borderRadius: AppRadius.mdRadius,
                            boxShadow: AppShadows.small,
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(_isEmployeeMode ? 'Estimasi Hari Ini' : 'Menunggu Cek', style: AppTypography.labelSmall.copyWith(color: AppThemeColors.textSecondary)),
                              const SizedBox(height: 4),
                              Text(
                                CurrencyFormatter.format(_isEmployeeMode ? todayTotal : pendingTotal),
                                style: AppTypography.titleMedium.copyWith(color: AppThemeColors.warning, fontWeight: FontWeight.bold),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: AppSpacing.lg),

                  if (!_isEmployeeMode) ...[
                    Container(
                      padding: const EdgeInsets.all(AppSpacing.md),
                      margin: const EdgeInsets.only(bottom: AppSpacing.md),
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: AppRadius.mdRadius,
                        border: Border.all(color: AppThemeColors.border),
                      ),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.spaceAround,
                        children: [
                          Column(
                            children: [
                              Text('${_comparison['total_orders'] ?? 0}', style: AppTypography.titleMedium.copyWith(fontWeight: FontWeight.bold, color: AppThemeColors.primary)),
                              Text('Order Masuk', style: AppTypography.labelSmall.copyWith(color: AppThemeColors.textSecondary)),
                            ],
                          ),
                          Column(
                            children: [
                              Text('${_comparison['delivery_orders'] ?? 0}', style: AppTypography.titleMedium.copyWith(fontWeight: FontWeight.bold, color: AppThemeColors.success)),
                              Text('Antar-Jemput', style: AppTypography.labelSmall.copyWith(color: AppThemeColors.textSecondary)),
                            ],
                          ),
                          Column(
                            children: [
                              Text('${((_comparison['total_kg'] as num?)?.toDouble() ?? 0).toStringAsFixed(1)} kg', style: AppTypography.titleMedium.copyWith(fontWeight: FontWeight.bold, color: AppThemeColors.warning)),
                              Text('Total Kiloan', style: AppTypography.labelSmall.copyWith(color: AppThemeColors.textSecondary)),
                            ],
                          ),
                        ],
                      ),
                    ),
                    Text('Daftar Karyawan (${_staffUsers.length})', style: AppTypography.titleMedium),
                    const SizedBox(height: AppSpacing.xs),
                    Text(
                      'Tambah/edit nama, role & tarif karyawan lewat menu Settings → Kelola User (atau dari Dashboard Web Pro).',
                      style: AppTypography.bodySmall.copyWith(color: AppThemeColors.textSecondary),
                    ),
                    const SizedBox(height: AppSpacing.sm),
                    if (_staffUsers.isEmpty)
                      Container(
                        padding: const EdgeInsets.all(AppSpacing.lg),
                        decoration: BoxDecoration(
                          color: Colors.white,
                          borderRadius: AppRadius.mdRadius,
                          border: Border.all(color: AppThemeColors.border),
                        ),
                        child: const Text('Belum ada akun karyawan (kasir/cuci/setrika/kurir). Tambahkan lewat menu Kelola User.'),
                      )
                    else
                      ..._staffUsers.map((u) => Container(
                            margin: const EdgeInsets.only(bottom: AppSpacing.sm),
                            decoration: BoxDecoration(
                              color: Colors.white,
                              borderRadius: AppRadius.mdRadius,
                              boxShadow: AppShadows.small,
                            ),
                            child: ListTile(
                              title: Text(u.name, style: AppTypography.titleSmall.copyWith(fontWeight: FontWeight.w600)),
                              subtitle: Text(
                                '${u.role.displayName} • ${CurrencyFormatter.format(u.commissionRate)}/${u.commissionType == 'per_kg' ? 'kg' : 'order'}',
                              ),
                              trailing: ElevatedButton(
                                onPressed: () => _showRecordCommissionDialog(u, isOwnerEntry: true),
                                style: ElevatedButton.styleFrom(
                                  backgroundColor: AppThemeColors.primary,
                                  foregroundColor: Colors.white,
                                ),
                                child: const Text('Catat'),
                              ),
                            ),
                          )),
                    const SizedBox(height: AppSpacing.lg),
                  ],

                  Text('Riwayat Komisi Bulan Ini (${_entries.length})', style: AppTypography.titleMedium),
                  const SizedBox(height: AppSpacing.sm),
                  if (_entries.isEmpty)
                    const Text('Belum ada laporan komisi bulan ini.')
                  else
                    ..._entries.map((e) => Container(
                          margin: const EdgeInsets.only(bottom: AppSpacing.sm),
                          padding: const EdgeInsets.all(AppSpacing.md),
                          decoration: BoxDecoration(
                            color: Colors.white,
                            borderRadius: AppRadius.mdRadius,
                            boxShadow: AppShadows.small,
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Expanded(
                                    child: Text(
                                      e.employeeName ?? e.username ?? 'Karyawan',
                                      style: AppTypography.titleSmall.copyWith(fontWeight: FontWeight.w600),
                                    ),
                                  ),
                                  _buildStatusBadge(e.status),
                                ],
                              ),
                              const SizedBox(height: 4),
                              Text(
                                '${DateFormatter.formatDateTime(e.commissionDate)} • ${e.quantity.toStringAsFixed(1)} ${e.rateType == 'per_kg' ? 'kg' : 'order'}${e.invoiceNo != null && e.invoiceNo!.isNotEmpty ? ' • ${e.invoiceNo}' : ''}',
                                style: AppTypography.bodySmall.copyWith(color: AppThemeColors.textSecondary),
                              ),
                              if (e.notes != null && e.notes!.isNotEmpty) ...[
                                const SizedBox(height: 2),
                                Text(e.notes!, style: AppTypography.bodySmall),
                              ],
                              const SizedBox(height: 6),
                              Row(
                                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                children: [
                                  Text(
                                    CurrencyFormatter.format(e.amount),
                                    style: AppTypography.titleSmall.copyWith(
                                      color: AppThemeColors.primary,
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                  if (!_isEmployeeMode && e.status == 'pending')
                                    Row(
                                      children: [
                                        TextButton(
                                          onPressed: () => _setStatus(e, 'rejected'),
                                          child: Text('Tolak', style: TextStyle(color: AppThemeColors.error)),
                                        ),
                                        ElevatedButton(
                                          onPressed: () => _setStatus(e, 'approved'),
                                          style: ElevatedButton.styleFrom(
                                            backgroundColor: AppThemeColors.success,
                                            foregroundColor: Colors.white,
                                            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                                          ),
                                          child: const Text('Setujui'),
                                        ),
                                      ],
                                    ),
                                ],
                              ),
                            ],
                          ),
                        )),
                  const SizedBox(height: 72),
                ],
              ),
            ),
    );
  }
}
