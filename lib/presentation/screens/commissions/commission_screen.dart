import 'package:flutter/material.dart';
import 'package:flutter_laundry_offline_app/core/theme/app_theme.dart';
import 'package:flutter_laundry_offline_app/core/utils/currency_formatter.dart';
import 'package:flutter_laundry_offline_app/core/utils/date_formatter.dart';
import 'package:flutter_laundry_offline_app/data/models/commission.dart';
import 'package:flutter_laundry_offline_app/data/repositories/commission_repository.dart';

class CommissionScreen extends StatefulWidget {
  const CommissionScreen({super.key});

  @override
  State<CommissionScreen> createState() => _CommissionScreenState();
}

class _CommissionScreenState extends State<CommissionScreen> {
  final CommissionRepository _repo = CommissionRepository();
  bool _isLoading = true;
  List<Employee> _employees = [];
  List<CommissionEntry> _entries = [];

  @override
  void initState() {
    super.initState();
    _loadData();
  }

  Future<void> _loadData() async {
    setState(() => _isLoading = true);
    try {
      final emps = await _repo.getEmployees();
      final entries = await _repo.getCommissionsByMonth(DateTime.now());
      if (mounted) {
        setState(() {
          _employees = emps;
          _entries = entries;
          _isLoading = false;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  void _showAddEmployeeDialog() {
    final nameCtrl = TextEditingController();
    final rateCtrl = TextEditingController(text: '1000');
    String role = Employee.roles.first;
    String rateType = 'per_kg';

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (_, setDlg) => AlertDialog(
          shape: RoundedRectangleBorder(borderRadius: AppRadius.lgRadius),
          title: const Text('Tambah Karyawan'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: nameCtrl,
                decoration: InputDecoration(
                  labelText: 'Nama Karyawan',
                  border: OutlineInputBorder(borderRadius: AppRadius.mdRadius),
                ),
              ),
              const SizedBox(height: AppSpacing.sm),
              DropdownButtonFormField<String>(
                initialValue: role,
                decoration: InputDecoration(
                  labelText: 'Bagian',
                  border: OutlineInputBorder(borderRadius: AppRadius.mdRadius),
                ),
                items: Employee.roles
                    .map((r) => DropdownMenuItem(value: r, child: Text(r)))
                    .toList(),
                onChanged: (v) {
                  if (v != null) setDlg(() => role = v);
                },
              ),
              const SizedBox(height: AppSpacing.sm),
              DropdownButtonFormField<String>(
                initialValue: rateType,
                decoration: InputDecoration(
                  labelText: 'Skema Komisi',
                  border: OutlineInputBorder(borderRadius: AppRadius.mdRadius),
                ),
                items: const [
                  DropdownMenuItem(value: 'per_kg', child: Text('Per Kg')),
                  DropdownMenuItem(value: 'per_order', child: Text('Per Order')),
                ],
                onChanged: (v) {
                  if (v != null) setDlg(() => rateType = v);
                },
              ),
              const SizedBox(height: AppSpacing.sm),
              TextField(
                controller: rateCtrl,
                keyboardType: TextInputType.number,
                decoration: InputDecoration(
                  labelText: 'Nominal Komisi (Rp)',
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
                      content: Text('Nama karyawan wajib diisi'),
                      backgroundColor: AppThemeColors.error,
                    ),
                  );
                  return;
                }
                final rate = int.tryParse(rateCtrl.text.trim());
                if (rate == null || rate < 0) {
                  messenger.showSnackBar(
                    const SnackBar(
                      content: Text('Nominal komisi harus angka >= 0'),
                      backgroundColor: AppThemeColors.error,
                    ),
                  );
                  return;
                }
                final nav = Navigator.of(ctx);
                try {
                  await _repo.addEmployee(
                    name: nameCtrl.text,
                    role: role,
                    commissionRate: rate,
                    rateType: rateType,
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

  void _showAddCommissionDialog(Employee emp) {
    final qtyCtrl = TextEditingController(text: '1');
    final invCtrl = TextEditingController();
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: AppRadius.lgRadius),
        title: Text('Catat Komisi: ${emp.name}'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: qtyCtrl,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: InputDecoration(
                labelText: emp.rateType == 'per_kg' ? 'Jumlah Berat (kg)' : 'Jumlah Order',
                border: OutlineInputBorder(borderRadius: AppRadius.mdRadius),
              ),
            ),
            const SizedBox(height: AppSpacing.sm),
            TextField(
              controller: invCtrl,
              decoration: InputDecoration(
                labelText: 'No. Invoice (Opsional)',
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
              final qty = double.tryParse(qtyCtrl.text.trim()) ?? 0;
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
                await _repo.addCommission(
                  employee: emp,
                  quantity: qty,
                  invoiceNo: invCtrl.text.trim().isEmpty ? null : invCtrl.text,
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
            child: const Text('Catat'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final totalMonth = _entries.fold<int>(0, (sum, e) => sum + e.amount);

    return Scaffold(
      backgroundColor: AppThemeColors.background,
      appBar: AppBar(
        title: const Text('Komisi Karyawan / Borongan'),
        backgroundColor: AppThemeColors.primary,
        foregroundColor: Colors.white,
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _showAddEmployeeDialog,
        backgroundColor: AppThemeColors.primary,
        foregroundColor: Colors.white,
        icon: const Icon(Icons.person_add),
        label: const Text('Karyawan'),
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
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Text('Total Komisi Bulan Ini'),
                      Text(
                        CurrencyFormatter.format(totalMonth),
                        style: AppTypography.titleLarge.copyWith(
                          color: AppThemeColors.primary,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: AppSpacing.lg),
                Text('Daftar Karyawan (${_employees.length})', style: AppTypography.titleMedium),
                const SizedBox(height: AppSpacing.sm),
                if (_employees.isEmpty)
                  const Text('Belum ada karyawan. Tap + Karyawan untuk menambahkan.')
                else
                  ..._employees.map((emp) => Container(
                        margin: const EdgeInsets.only(bottom: AppSpacing.sm),
                        decoration: BoxDecoration(
                          color: Colors.white,
                          borderRadius: AppRadius.mdRadius,
                          boxShadow: AppShadows.small,
                        ),
                        child: ListTile(
                          title: Text(emp.name, style: AppTypography.titleMedium),
                          subtitle: Text(
                            '${emp.role} • ${CurrencyFormatter.format(emp.commissionRate)}/${emp.rateType == 'per_kg' ? 'kg' : 'order'}',
                          ),
                          trailing: ElevatedButton(
                            onPressed: () => _showAddCommissionDialog(emp),
                            style: ElevatedButton.styleFrom(
                              backgroundColor: AppThemeColors.primary,
                              foregroundColor: Colors.white,
                            ),
                            child: const Text('Catat'),
                          ),
                        ),
                      )),
                const SizedBox(height: AppSpacing.lg),
                Text('Riwayat Komisi (${_entries.length})', style: AppTypography.titleMedium),
                const SizedBox(height: AppSpacing.sm),
                ..._entries.map((e) => Container(
                      margin: const EdgeInsets.only(bottom: AppSpacing.sm),
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: AppRadius.mdRadius,
                        boxShadow: AppShadows.small,
                      ),
                      child: ListTile(
                        title: Text(e.employeeName ?? 'Karyawan'),
                        subtitle: Text(
                          '${DateFormatter.formatDateTime(e.commissionDate)}${e.invoiceNo != null ? ' • ${e.invoiceNo}' : ''}',
                        ),
                        trailing: Text(
                          CurrencyFormatter.format(e.amount),
                          style: const TextStyle(
                            color: AppThemeColors.success,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                    )),
                const SizedBox(height: 80),
              ],
            ),
    );
  }
}
