import 'package:flutter/material.dart';
import 'package:flutter_laundry_offline_app/core/theme/app_theme.dart';
import 'package:flutter_laundry_offline_app/core/utils/currency_formatter.dart';
import 'package:flutter_laundry_offline_app/core/utils/date_formatter.dart';
import 'package:flutter_laundry_offline_app/data/models/machine.dart';
import 'package:flutter_laundry_offline_app/data/repositories/machine_repository.dart';

class MachineScreen extends StatefulWidget {
  const MachineScreen({super.key});

  @override
  State<MachineScreen> createState() => _MachineScreenState();
}

class _MachineScreenState extends State<MachineScreen> {
  final MachineRepository _repo = MachineRepository();
  bool _isLoading = true;
  List<LaundryMachine> _machines = [];

  @override
  void initState() {
    super.initState();
    _loadData();
  }

  Future<void> _loadData() async {
    setState(() => _isLoading = true);
    try {
      final list = await _repo.getAllMachines();
      if (mounted) {
        setState(() {
          _machines = list;
          _isLoading = false;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  void _showAddMachineDialog() {
    final nameCtrl = TextEditingController();
    String type = LaundryMachine.types.first;
    final notesCtrl = TextEditingController();

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (_, setDlg) => AlertDialog(
          shape: RoundedRectangleBorder(borderRadius: AppRadius.lgRadius),
          title: const Text('Tambah Aset Mesin'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: nameCtrl,
                decoration: InputDecoration(
                  labelText: 'Nama Mesin',
                  hintText: 'Misal: Front Loading #1',
                  border: OutlineInputBorder(borderRadius: AppRadius.mdRadius),
                ),
              ),
              const SizedBox(height: AppSpacing.sm),
              DropdownButtonFormField<String>(
                initialValue: type,
                decoration: InputDecoration(
                  labelText: 'Jenis',
                  border: OutlineInputBorder(borderRadius: AppRadius.mdRadius),
                ),
                items: LaundryMachine.types
                    .map((t) => DropdownMenuItem(value: t, child: Text(t)))
                    .toList(),
                onChanged: (v) {
                  if (v != null) setDlg(() => type = v);
                },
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
                backgroundColor: AppThemeColors.primary,
                foregroundColor: Colors.white,
              ),
              onPressed: () async {
                final messenger = ScaffoldMessenger.of(context);
                if (nameCtrl.text.trim().isEmpty) {
                  messenger.showSnackBar(
                    const SnackBar(
                      content: Text('Nama mesin wajib diisi'),
                      backgroundColor: AppThemeColors.error,
                    ),
                  );
                  return;
                }
                final nav = Navigator.of(ctx);
                try {
                  await _repo.addMachine(
                    name: nameCtrl.text,
                    type: type,
                    nextServiceDate: DateTime.now().add(const Duration(days: 90)),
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
              child: const Text('Simpan'),
            ),
          ],
        ),
      ),
    );
  }

  void _showRecordServiceDialog(LaundryMachine m) {
    final descCtrl = TextEditingController();
    final costCtrl = TextEditingController(text: '0');

    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: AppRadius.lgRadius),
        title: Text('Catat Servis: ${m.name}'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: descCtrl,
              decoration: InputDecoration(
                labelText: 'Tindakan Servis',
                hintText: 'Misal: Ganti vanbelt / bersihkan filter',
                border: OutlineInputBorder(borderRadius: AppRadius.mdRadius),
              ),
            ),
            const SizedBox(height: AppSpacing.sm),
            TextField(
              controller: costCtrl,
              keyboardType: TextInputType.number,
              decoration: InputDecoration(
                labelText: 'Biaya Servis (Rp)',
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
              final messenger = ScaffoldMessenger.of(context);
              if (descCtrl.text.trim().isEmpty || m.id == null) {
                messenger.showSnackBar(
                  const SnackBar(
                    content: Text('Tindakan servis wajib diisi'),
                    backgroundColor: AppThemeColors.error,
                  ),
                );
                return;
              }
              final cost = int.tryParse(costCtrl.text.trim());
              if (cost == null || cost < 0) {
                messenger.showSnackBar(
                  const SnackBar(
                    content: Text('Biaya servis harus angka >= 0'),
                    backgroundColor: AppThemeColors.error,
                  ),
                );
                return;
              }
              final nav = Navigator.of(ctx);
              try {
                await _repo.recordService(
                  machineId: m.id!,
                  description: descCtrl.text,
                  cost: cost,
                  nextServiceDate: DateTime.now().add(const Duration(days: 90)),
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
            child: const Text('Simpan'),
          ),
        ],
      ),
    );
  }

  Future<void> _showLogs(LaundryMachine m) async {
    if (m.id == null) return;
    final logs = await _repo.getServiceLogs(m.id!);
    if (!mounted) return;
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: AppRadius.lgRadius),
        title: Text('Riwayat Servis: ${m.name}'),
        content: SizedBox(
          width: double.maxFinite,
          child: logs.isEmpty
              ? const Text('Belum ada riwayat servis.')
              : ListView.builder(
                  shrinkWrap: true,
                  itemCount: logs.length,
                  itemBuilder: (_, i) {
                    final l = logs[i];
                    return ListTile(
                      dense: true,
                      title: Text(l.description),
                      subtitle: Text(DateFormatter.formatDate(l.serviceDate)),
                      trailing: Text(CurrencyFormatter.format(l.cost)),
                    );
                  },
                ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Tutup')),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppThemeColors.background,
      appBar: AppBar(
        title: const Text('Aset & Jadwal Servis Mesin'),
        backgroundColor: AppThemeColors.primary,
        foregroundColor: Colors.white,
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _showAddMachineDialog,
        backgroundColor: AppThemeColors.primary,
        foregroundColor: Colors.white,
        icon: const Icon(Icons.add),
        label: const Text('Mesin'),
      ),
      body: _isLoading
          ? const Center(child: CircularProgressIndicator())
          : _machines.isEmpty
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(AppSpacing.xl),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          width: 72,
                          height: 72,
                          decoration: const BoxDecoration(
                            color: AppThemeColors.primarySurface,
                            shape: BoxShape.circle,
                          ),
                          child: const Icon(
                            Icons.local_laundry_service_outlined,
                            size: 36,
                            color: AppThemeColors.primary,
                          ),
                        ),
                        const SizedBox(height: AppSpacing.md),
                        Text(
                          'Belum ada data mesin',
                          textAlign: TextAlign.center,
                          style: AppTypography.titleMedium.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: AppSpacing.xs),
                        Text(
                          'Tap tombol + Mesin untuk menambahkan aset & jadwal servis.',
                          textAlign: TextAlign.center,
                          style: AppTypography.bodySmall.copyWith(
                            color: AppThemeColors.textSecondary,
                          ),
                        ),
                      ],
                    ),
                  ),
                )
              : ListView.builder(
                  padding: const EdgeInsets.all(AppSpacing.lg),
                  itemCount: _machines.length,
                  itemBuilder: (_, idx) {
                    final m = _machines[idx];
                    return Container(
                      margin: const EdgeInsets.only(bottom: AppSpacing.sm),
                      padding: const EdgeInsets.all(AppSpacing.md),
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: AppRadius.mdRadius,
                        border: m.isServiceDue
                            ? Border.all(color: AppThemeColors.warning, width: 1.5)
                            : null,
                        boxShadow: AppShadows.small,
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(m.name, style: AppTypography.titleMedium),
                          Text(
                            '${m.type} • Servis berikutnya: ${m.nextServiceDate != null ? DateFormatter.formatDate(m.nextServiceDate!) : '-'}',
                            style: AppTypography.bodySmall,
                          ),
                          const SizedBox(height: AppSpacing.sm),
                          Row(
                            children: [
                              Expanded(
                                child: OutlinedButton(
                                  onPressed: () => _showLogs(m),
                                  child: const Text('Riwayat'),
                                ),
                              ),
                              const SizedBox(width: AppSpacing.sm),
                              Expanded(
                                child: ElevatedButton(
                                  onPressed: () => _showRecordServiceDialog(m),
                                  style: ElevatedButton.styleFrom(
                                    backgroundColor: AppThemeColors.primary,
                                    foregroundColor: Colors.white,
                                  ),
                                  child: const Text('Catat Servis'),
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    );
                  },
                ),
    );
  }
}
