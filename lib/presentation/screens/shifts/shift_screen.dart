import 'package:flutter/material.dart';
import 'package:flutter_laundry_offline_app/core/theme/app_theme.dart';
import 'package:flutter_laundry_offline_app/core/utils/currency_formatter.dart';
import 'package:flutter_laundry_offline_app/core/utils/date_formatter.dart';
import 'package:flutter_laundry_offline_app/data/models/cashier_shift.dart';
import 'package:flutter_laundry_offline_app/data/repositories/shift_repository.dart';

class ShiftScreen extends StatefulWidget {
  const ShiftScreen({super.key});

  @override
  State<ShiftScreen> createState() => _ShiftScreenState();
}

class _ShiftScreenState extends State<ShiftScreen> {
  final ShiftRepository _repo = ShiftRepository();
  bool _isLoading = true;
  CashierShift? _activeShift;
  int _cashSales = 0;
  List<CashierShift> _history = [];

  @override
  void initState() {
    super.initState();
    _loadData();
  }

  Future<void> _loadData() async {
    setState(() => _isLoading = true);
    try {
      final active = await _repo.getActiveShift();
      final sales = active != null
          ? await _repo.getCashPaymentsSince(active.openedAt)
          : 0;
      final history = await _repo.getShiftHistory();
      if (mounted) {
        setState(() {
          _activeShift = active;
          _cashSales = sales;
          _history = history;
          _isLoading = false;
        });
      }
    } catch (e) {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  void _showOpenShiftDialog() {
    final cashCtrl = TextEditingController(text: '0');
    final notesCtrl = TextEditingController();

    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: AppRadius.lgRadius),
        title: const Text('Buka Shift Kasir'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: cashCtrl,
              keyboardType: TextInputType.number,
              decoration: InputDecoration(
                labelText: 'Kas Awal di Laci (Rp)',
                border: OutlineInputBorder(borderRadius: AppRadius.mdRadius),
              ),
            ),
            const SizedBox(height: AppSpacing.md),
            TextField(
              controller: notesCtrl,
              decoration: InputDecoration(
                labelText: 'Catatan (Opsional)',
                border: OutlineInputBorder(borderRadius: AppRadius.mdRadius),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Batal')),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: AppThemeColors.primary,
              foregroundColor: Colors.white,
            ),
            onPressed: () async {
              final opening = int.tryParse(cashCtrl.text.trim()) ?? 0;
              final nav = Navigator.of(ctx);
              final messenger = ScaffoldMessenger.of(context);
              try {
                await _repo.openShift(
                  openingCash: opening,
                  notes: notesCtrl.text.trim().isEmpty ? null : notesCtrl.text,
                );
                nav.pop();
                await _loadData();
              } catch (e) {
                messenger.showSnackBar(
                  SnackBar(content: Text('$e'), backgroundColor: AppThemeColors.error),
                );
              }
            },
            child: const Text('Buka Shift'),
          ),
        ],
      ),
    );
  }

  void _showCloseShiftDialog(CashierShift shift) {
    final expected = shift.openingCash + _cashSales;
    final cashCtrl = TextEditingController(text: expected.toString());
    final notesCtrl = TextEditingController();

    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: AppRadius.lgRadius),
        title: const Text('Tutup Shift (Rekonsiliasi)'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Kas Awal: ${CurrencyFormatter.format(shift.openingCash)}'),
            Text('Tunai Masuk: ${CurrencyFormatter.format(_cashSales)}'),
            Text(
              'Seharusnya di Laci: ${CurrencyFormatter.format(expected)}',
              style: const TextStyle(fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: AppSpacing.md),
            TextField(
              controller: cashCtrl,
              keyboardType: TextInputType.number,
              decoration: InputDecoration(
                labelText: 'Uang Fisik di Laci (Rp)',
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
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Batal')),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: AppThemeColors.error,
              foregroundColor: Colors.white,
            ),
            onPressed: () async {
              final messenger = ScaffoldMessenger.of(context);
              final closing = int.tryParse(cashCtrl.text.trim());
              if (closing == null || closing < 0) {
                messenger.showSnackBar(
                  const SnackBar(
                    content: Text('Uang fisik di laci harus angka >= 0'),
                    backgroundColor: AppThemeColors.error,
                  ),
                );
                return;
              }
              final nav = Navigator.of(ctx);
              try {
                await _repo.closeShift(
                  shiftId: shift.id!,
                  closingCash: closing,
                  notes: notesCtrl.text.trim().isEmpty ? null : notesCtrl.text,
                );
                nav.pop();
                await _loadData();
              } catch (e) {
                messenger.showSnackBar(
                  SnackBar(
                    content: Text(e.toString().replaceFirst('Exception: ', '')),
                    backgroundColor: AppThemeColors.error,
                  ),
                );
              }
            },
            child: const Text('Tutup Shift'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final active = _activeShift;
    return Scaffold(
      backgroundColor: AppThemeColors.background,
      appBar: AppBar(
        title: const Text('Shift Kasir & Tutup Buku'),
        backgroundColor: AppThemeColors.primary,
        foregroundColor: Colors.white,
      ),
      body: _isLoading
          ? const Center(child: CircularProgressIndicator())
          : RefreshIndicator(
              onRefresh: _loadData,
              child: ListView(
                padding: const EdgeInsets.all(AppSpacing.lg),
                children: [
                  Container(
                    padding: const EdgeInsets.all(AppSpacing.lg),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: AppRadius.lgRadius,
                      boxShadow: AppShadows.small,
                    ),
                    child: active == null
                        ? Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text('Belum Ada Shift Aktif', style: AppTypography.titleMedium),
                              const SizedBox(height: AppSpacing.xs),
                              Text(
                                'Buka shift untuk mencatat kas awal dan menghitung selisih laci otomatis saat tutup buku.',
                                style: AppTypography.bodySmall,
                              ),
                              const SizedBox(height: AppSpacing.md),
                              SizedBox(
                                width: double.infinity,
                                child: ElevatedButton.icon(
                                  onPressed: _showOpenShiftDialog,
                                  style: ElevatedButton.styleFrom(
                                    backgroundColor: AppThemeColors.primary,
                                    foregroundColor: Colors.white,
                                  ),
                                  icon: const Icon(Icons.play_arrow),
                                  label: const Text('Buka Shift Baru'),
                                ),
                              ),
                            ],
                          )
                        : Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'Shift Aktif (@${active.username})',
                                style: AppTypography.titleMedium.copyWith(
                                  color: AppThemeColors.success,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                              const SizedBox(height: AppSpacing.xs),
                              Text('Dibuka: ${DateFormatter.formatDateTime(active.openedAt)}', style: AppTypography.bodySmall),
                              const Divider(height: AppSpacing.lg),
                              Text('Kas Awal: ${CurrencyFormatter.format(active.openingCash)}'),
                              Text('Transaksi Tunai: ${CurrencyFormatter.format(_cashSales)}'),
                              Text(
                                'Estimasi di Laci: ${CurrencyFormatter.format(active.openingCash + _cashSales)}',
                                style: AppTypography.titleMedium.copyWith(
                                  color: AppThemeColors.primary,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                              const SizedBox(height: AppSpacing.md),
                              SizedBox(
                                width: double.infinity,
                                child: ElevatedButton.icon(
                                  onPressed: () => _showCloseShiftDialog(active),
                                  style: ElevatedButton.styleFrom(
                                    backgroundColor: AppThemeColors.error,
                                    foregroundColor: Colors.white,
                                  ),
                                  icon: const Icon(Icons.lock),
                                  label: const Text('Tutup Shift & Hitung Selisih'),
                                ),
                              ),
                            ],
                          ),
                  ),
                  const SizedBox(height: AppSpacing.lg),
                  Text('Riwayat Shift (${_history.length})', style: AppTypography.titleMedium),
                  const SizedBox(height: AppSpacing.sm),
                  ..._history.map((s) {
                    final diff = s.difference ?? 0;
                    final diffColor = diff == 0
                        ? AppThemeColors.success
                        : (diff < 0 ? AppThemeColors.error : AppThemeColors.warning);
                    return Container(
                      margin: const EdgeInsets.only(bottom: AppSpacing.sm),
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: AppRadius.mdRadius,
                        boxShadow: AppShadows.small,
                      ),
                      child: ListTile(
                        title: Text(
                          '@${s.username} • ${s.isOpen ? 'AKTIF' : 'SELESAI'}',
                          style: AppTypography.labelMedium.copyWith(fontWeight: FontWeight.bold),
                        ),
                        subtitle: Text(
                          '${DateFormatter.formatDateTime(s.openedAt)}\nAwal: ${CurrencyFormatter.format(s.openingCash)} | Harap: ${CurrencyFormatter.format(s.expectedCash)}${s.closingCash != null ? ' | Fisik: ${CurrencyFormatter.format(s.closingCash!)}' : ''}',
                          style: AppTypography.bodySmall,
                        ),
                        trailing: s.isOpen
                            ? null
                            : Text(
                                diff == 0 ? 'Pas' : CurrencyFormatter.format(diff),
                                style: TextStyle(fontWeight: FontWeight.bold, color: diffColor),
                              ),
                      ),
                    );
                  }),
                ],
              ),
            ),
    );
  }
}
