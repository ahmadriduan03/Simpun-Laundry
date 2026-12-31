import 'package:flutter/material.dart';
import 'package:flutter_laundry_offline_app/core/theme/app_theme.dart';
import 'package:flutter_laundry_offline_app/core/utils/currency_formatter.dart';
import 'package:flutter_laundry_offline_app/core/utils/date_formatter.dart';
import 'package:flutter_laundry_offline_app/data/models/expense.dart';
import 'package:flutter_laundry_offline_app/data/repositories/expense_repository.dart';
import 'package:flutter_laundry_offline_app/data/repositories/payment_repository.dart';

class ExpenseScreen extends StatefulWidget {
  const ExpenseScreen({super.key});

  @override
  State<ExpenseScreen> createState() => _ExpenseScreenState();
}

class _ExpenseScreenState extends State<ExpenseScreen> {
  final ExpenseRepository _expenseRepo = ExpenseRepository();
  final PaymentRepository _paymentRepo = PaymentRepository();

  bool _isLoading = true;
  DateTime _selectedMonth = DateTime(DateTime.now().year, DateTime.now().month);
  List<Expense> _expenses = [];
  int _totalRevenue = 0;
  int _totalExpenses = 0;

  @override
  void initState() {
    super.initState();
    _loadData();
  }

  Future<void> _loadData() async {
    setState(() => _isLoading = true);
    try {
      final start = DateTime(_selectedMonth.year, _selectedMonth.month, 1);
      final end = DateTime(_selectedMonth.year, _selectedMonth.month + 1, 0);

      final expenses = await _expenseRepo.getExpensesByDateRange(start, end);
      final totalExp =
          await _expenseRepo.getTotalExpensesByDateRange(start, end);
      final totalRev =
          await _paymentRepo.getTotalRevenueByDateRange(start, end);

      if (mounted) {
        setState(() {
          _expenses = expenses;
          _totalExpenses = totalExp;
          _totalRevenue = totalRev;
          _isLoading = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() => _isLoading = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Gagal memuat data: $e'),
            backgroundColor: AppThemeColors.error,
          ),
        );
      }
    }
  }

  void _changeMonth(int delta) {
    setState(() {
      _selectedMonth = DateTime(
        _selectedMonth.year,
        _selectedMonth.month + delta,
      );
    });
    _loadData();
  }

  void _showAddExpenseDialog() {
    String category = Expense.categories.first;
    final descController = TextEditingController();
    final amountController = TextEditingController();
    final notesController = TextEditingController();
    final formKey = GlobalKey<FormState>();

    showDialog(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          shape: RoundedRectangleBorder(borderRadius: AppRadius.lgRadius),
          title: Text('Tambah Pengeluaran', style: AppTypography.titleLarge),
          content: SingleChildScrollView(
            child: Form(
              key: formKey,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  DropdownButtonFormField<String>(
                    initialValue: category,
                    decoration: InputDecoration(
                      labelText: 'Kategori',
                      border: OutlineInputBorder(
                        borderRadius: AppRadius.mdRadius,
                      ),
                    ),
                    items: Expense.categories
                        .map((c) => DropdownMenuItem(value: c, child: Text(c)))
                        .toList(),
                    onChanged: (v) {
                      if (v != null) setDialogState(() => category = v);
                    },
                  ),
                  const SizedBox(height: AppSpacing.md),
                  TextFormField(
                    controller: descController,
                    decoration: InputDecoration(
                      labelText: 'Deskripsi',
                      hintText: 'Misal: Beli deterjen 5L',
                      border: OutlineInputBorder(
                        borderRadius: AppRadius.mdRadius,
                      ),
                    ),
                    validator: (v) =>
                        v == null || v.trim().isEmpty ? 'Wajib diisi' : null,
                  ),
                  const SizedBox(height: AppSpacing.md),
                  TextFormField(
                    controller: amountController,
                    keyboardType: TextInputType.number,
                    decoration: InputDecoration(
                      labelText: 'Nominal (Rp)',
                      border: OutlineInputBorder(
                        borderRadius: AppRadius.mdRadius,
                      ),
                    ),
                    validator: (v) {
                      final parsed = int.tryParse(v?.trim() ?? '');
                      if (parsed == null || parsed <= 0) {
                        return 'Masukkan nominal yang valid';
                      }
                      return null;
                    },
                  ),
                  const SizedBox(height: AppSpacing.md),
                  TextFormField(
                    controller: notesController,
                    decoration: InputDecoration(
                      labelText: 'Catatan (Opsional)',
                      border: OutlineInputBorder(
                        borderRadius: AppRadius.mdRadius,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('Batal'),
            ),
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: AppThemeColors.primary,
              ),
              onPressed: () async {
                if (!formKey.currentState!.validate()) return;
                final navigator = Navigator.of(dialogContext);
                final messenger = ScaffoldMessenger.of(context);
                try {
                  await _expenseRepo.addExpense(
                    category: category,
                    description: descController.text,
                    amount: int.parse(amountController.text.trim()),
                    expenseDate: DateTime.now(),
                    notes: notesController.text.trim().isEmpty
                        ? null
                        : notesController.text.trim(),
                  );
                  navigator.pop();
                  await _loadData();
                  messenger.showSnackBar(
                    const SnackBar(
                      content: Text('Pengeluaran berhasil dicatat'),
                      backgroundColor: AppThemeColors.success,
                    ),
                  );
                } catch (e) {
                  messenger.showSnackBar(
                    SnackBar(
                      content: Text('Gagal menyimpan: $e'),
                      backgroundColor: AppThemeColors.error,
                    ),
                  );
                }
              },
              child: const Text(
                'Simpan',
                style: TextStyle(color: Colors.white),
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final netProfit = _totalRevenue - _totalExpenses;
    final monthLabel =
        '${_selectedMonth.month.toString().padLeft(2, '0')}/${_selectedMonth.year}';

    return Scaffold(
      backgroundColor: AppThemeColors.background,
      appBar: AppBar(
        title: const Text('Pengeluaran & Laba Bersih'),
        backgroundColor: AppThemeColors.primary,
        foregroundColor: Colors.white,
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _showAddExpenseDialog,
        backgroundColor: AppThemeColors.primary,
        foregroundColor: Colors.white,
        icon: const Icon(Icons.add),
        label: const Text('Pengeluaran'),
      ),
      body: _isLoading
          ? const Center(child: CircularProgressIndicator())
          : RefreshIndicator(
              onRefresh: _loadData,
              child: ListView(
                padding: const EdgeInsets.all(AppSpacing.lg),
                children: [
                  // Month selector
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: AppSpacing.md,
                      vertical: AppSpacing.sm,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: AppRadius.mdRadius,
                      boxShadow: AppShadows.small,
                    ),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        IconButton(
                          onPressed: () => _changeMonth(-1),
                          icon: const Icon(Icons.chevron_left),
                        ),
                        Text(
                          'Periode: $monthLabel',
                          style: AppTypography.titleMedium,
                        ),
                        IconButton(
                          onPressed: () => _changeMonth(1),
                          icon: const Icon(Icons.chevron_right),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: AppSpacing.md),

                  // Profit summary card
                  Container(
                    padding: const EdgeInsets.all(AppSpacing.lg),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: AppRadius.lgRadius,
                      boxShadow: AppShadows.small,
                    ),
                    child: Column(
                      children: [
                        _buildSummaryRow(
                          'Total Omzet (Masuk)',
                          CurrencyFormatter.format(_totalRevenue),
                          AppThemeColors.success,
                        ),
                        const SizedBox(height: AppSpacing.sm),
                        _buildSummaryRow(
                          'Total Pengeluaran',
                          CurrencyFormatter.format(_totalExpenses),
                          AppThemeColors.error,
                        ),
                        const Divider(height: AppSpacing.xl),
                        _buildSummaryRow(
                          'Laba Bersih',
                          CurrencyFormatter.format(netProfit),
                          netProfit >= 0
                              ? AppThemeColors.primary
                              : AppThemeColors.error,
                          isBold: true,
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: AppSpacing.lg),

                  Text(
                    'Riwayat Pengeluaran (${_expenses.length})',
                    style: AppTypography.titleMedium,
                  ),
                  const SizedBox(height: AppSpacing.sm),

                  if (_expenses.isEmpty)
                    Container(
                      padding: const EdgeInsets.all(AppSpacing.xl),
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: AppRadius.lgRadius,
                      ),
                      child: const Center(
                        child: Text('Belum ada catatan pengeluaran bulan ini.'),
                      ),
                    )
                  else
                    ..._expenses.map((expense) => _buildExpenseTile(expense)),
                  const SizedBox(height: 80),
                ],
              ),
            ),
    );
  }

  Widget _buildSummaryRow(
    String label,
    String value,
    Color valueColor, {
    bool isBold = false,
  }) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Text(
          label,
          style: isBold
              ? AppTypography.titleMedium.copyWith(fontWeight: FontWeight.bold)
              : AppTypography.bodyMedium,
        ),
        Text(
          value,
          style: (isBold ? AppTypography.titleLarge : AppTypography.bodyLarge)
              .copyWith(
            color: valueColor,
            fontWeight: FontWeight.bold,
          ),
        ),
      ],
    );
  }

  Widget _buildExpenseTile(Expense expense) {
    return Container(
      margin: const EdgeInsets.only(bottom: AppSpacing.sm),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: AppRadius.mdRadius,
        boxShadow: AppShadows.small,
      ),
      child: ListTile(
        leading: CircleAvatar(
          backgroundColor: AppThemeColors.error.withValues(alpha: 0.12),
          child: const Icon(
            Icons.money_off,
            color: AppThemeColors.error,
            size: 20,
          ),
        ),
        title: Text(expense.description, style: AppTypography.titleMedium),
        subtitle: Text(
          '${expense.category} • ${DateFormatter.formatDate(expense.expenseDate)}',
          style: AppTypography.bodySmall,
        ),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              CurrencyFormatter.format(expense.amount),
              style: AppTypography.labelMedium.copyWith(
                color: AppThemeColors.error,
                fontWeight: FontWeight.bold,
              ),
            ),
            IconButton(
              icon: const Icon(Icons.delete_outline, size: 20),
              onPressed: () async {
                if (expense.id == null) return;
                final confirmed = await showDialog<bool>(
                  context: context,
                  builder: (ctx) => AlertDialog(
                    shape: RoundedRectangleBorder(
                      borderRadius: AppRadius.lgRadius,
                    ),
                    title: const Text('Hapus Pengeluaran?'),
                    content: Text(
                      'Yakin ingin menghapus pengeluaran "${expense.description}" sebesar ${CurrencyFormatter.format(expense.amount)}?',
                    ),
                    actions: [
                      TextButton(
                        onPressed: () => Navigator.pop(ctx, false),
                        child: const Text('Batal'),
                      ),
                      TextButton(
                        onPressed: () => Navigator.pop(ctx, true),
                        style: TextButton.styleFrom(
                          foregroundColor: AppThemeColors.error,
                        ),
                        child: const Text('Hapus'),
                      ),
                    ],
                  ),
                );
                if (confirmed != true) return;
                try {
                  await _expenseRepo.deleteExpense(
                    expense.id!,
                    description: expense.description,
                  );
                  await _loadData();
                } catch (e) {
                  if (mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(
                        content: Text('Gagal menghapus pengeluaran: $e'),
                        backgroundColor: AppThemeColors.error,
                      ),
                    );
                  }
                }
              },
            ),
          ],
        ),
      ),
    );
  }
}
