import 'package:flutter/material.dart';
import 'package:flutter_laundry_offline_app/core/theme/app_theme.dart';
import 'package:flutter_laundry_offline_app/core/utils/currency_formatter.dart';
import 'package:flutter_laundry_offline_app/core/utils/date_formatter.dart';
import 'package:flutter_laundry_offline_app/data/models/customer.dart';
import 'package:flutter_laundry_offline_app/data/models/deposit_transaction.dart';
import 'package:flutter_laundry_offline_app/data/repositories/customer_repository.dart';
import 'package:flutter_laundry_offline_app/data/repositories/deposit_repository.dart';

class DepositScreen extends StatefulWidget {
  const DepositScreen({super.key});

  @override
  State<DepositScreen> createState() => _DepositScreenState();
}

class _DepositScreenState extends State<DepositScreen> {
  final CustomerRepository _customerRepo = CustomerRepository();
  final DepositRepository _depositRepo = DepositRepository();

  bool _isLoading = true;
  List<Customer> _customers = [];

  @override
  void initState() {
    super.initState();
    _loadCustomers();
  }

  Future<void> _loadCustomers() async {
    setState(() => _isLoading = true);
    try {
      final list = await _customerRepo.getAllCustomers();
      if (mounted) {
        setState(() {
          _customers = list;
          _isLoading = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() => _isLoading = false);
      }
    }
  }

  void _showManageCustomerSheet(Customer customer) {
    final balanceController = TextEditingController();
    final pointsController = TextEditingController(
      text: customer.loyaltyPoints.toString(),
    );
    final prefController = TextEditingController(
      text: customer.preferences ?? '',
    );

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (sheetContext) => Padding(
        padding: EdgeInsets.only(
          left: AppSpacing.lg,
          right: AppSpacing.lg,
          top: AppSpacing.lg,
          bottom: MediaQuery.of(sheetContext).viewInsets.bottom + AppSpacing.lg,
        ),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(customer.name, style: AppTypography.titleLarge),
              Text(
                'Saldo: ${CurrencyFormatter.format(customer.depositBalance)} • Poin: ${customer.loyaltyPoints}',
                style: AppTypography.bodySmall,
              ),
              const SizedBox(height: AppSpacing.md),

              // Saldo deposit
              TextField(
                controller: balanceController,
                keyboardType: TextInputType.number,
                decoration: InputDecoration(
                  labelText: 'Nominal Saldo (Rp)',
                  border: OutlineInputBorder(borderRadius: AppRadius.mdRadius),
                ),
              ),
              const SizedBox(height: AppSpacing.sm),
              Row(
                children: [
                  Expanded(
                    child: ElevatedButton(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: AppThemeColors.success,
                        foregroundColor: Colors.white,
                      ),
                      onPressed: () => _handleBalance(
                        sheetContext,
                        customer,
                        balanceController.text,
                        isTopUp: true,
                      ),
                      child: const Text('Top-up Saldo'),
                    ),
                  ),
                  const SizedBox(width: AppSpacing.sm),
                  Expanded(
                    child: OutlinedButton(
                      onPressed: () => _handleBalance(
                        sheetContext,
                        customer,
                        balanceController.text,
                        isTopUp: false,
                      ),
                      child: const Text('Pakai Saldo'),
                    ),
                  ),
                ],
              ),
              const Divider(height: AppSpacing.xl),

              // Poin & preferensi
              TextField(
                controller: pointsController,
                keyboardType: TextInputType.number,
                decoration: InputDecoration(
                  labelText: 'Poin Loyalitas',
                  border: OutlineInputBorder(borderRadius: AppRadius.mdRadius),
                ),
              ),
              const SizedBox(height: AppSpacing.sm),
              TextField(
                controller: prefController,
                maxLines: 2,
                decoration: InputDecoration(
                  labelText: 'Preferensi Cucian',
                  hintText: 'Misal: Parfum lavender, lipat rapi, tanpa pemutih',
                  border: OutlineInputBorder(borderRadius: AppRadius.mdRadius),
                ),
              ),
              const SizedBox(height: AppSpacing.md),
              SizedBox(
                width: double.infinity,
                child: ElevatedButton(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppThemeColors.primary,
                    foregroundColor: Colors.white,
                  ),
                  onPressed: () async {
                    if (customer.id == null) return;
                    final navigator = Navigator.of(sheetContext);
                    final messenger = ScaffoldMessenger.of(context);
                    try {
                      await _depositRepo.updateLoyaltyAndPreferences(
                        customerId: customer.id!,
                        loyaltyPoints:
                            int.tryParse(pointsController.text.trim()) ?? 0,
                        preferences: prefController.text,
                      );
                      navigator.pop();
                      await _loadCustomers();
                      messenger.showSnackBar(
                        const SnackBar(
                          content: Text('Poin & preferensi berhasil disimpan'),
                          backgroundColor: AppThemeColors.success,
                        ),
                      );
                    } catch (e) {
                      messenger.showSnackBar(
                        SnackBar(
                          content: Text(
                            e.toString().replaceFirst('Exception: ', ''),
                          ),
                          backgroundColor: AppThemeColors.error,
                        ),
                      );
                    }
                  },
                  child: const Text('Simpan Poin & Preferensi'),
                ),
              ),
              const SizedBox(height: AppSpacing.sm),
              Center(
                child: TextButton(
                  onPressed: () {
                    Navigator.pop(sheetContext);
                    _showHistoryDialog(customer);
                  },
                  child: const Text('Lihat Riwayat Saldo Deposit'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _handleBalance(
    BuildContext sheetContext,
    Customer customer,
    String rawAmount, {
    required bool isTopUp,
  }) async {
    final messenger = ScaffoldMessenger.of(context);
    final amount = int.tryParse(rawAmount.trim());
    if (customer.id == null) return;
    if (amount == null || amount <= 0) {
      messenger.showSnackBar(
        const SnackBar(
          content: Text('Masukkan nominal saldo yang valid (lebih dari 0)'),
          backgroundColor: AppThemeColors.error,
        ),
      );
      return;
    }

    final navigator = Navigator.of(sheetContext);
    try {
      await _depositRepo.adjustBalance(
        customerId: customer.id!,
        amount: amount,
        isTopUp: isTopUp,
      );
      navigator.pop();
      await _loadCustomers();
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            isTopUp ? 'Saldo berhasil ditambahkan' : 'Saldo berhasil dipotong',
          ),
          backgroundColor: AppThemeColors.success,
        ),
      );
    } catch (e) {
      messenger.showSnackBar(
        SnackBar(
          content: Text(e.toString().replaceFirst('Exception: ', '')),
          backgroundColor: AppThemeColors.error,
        ),
      );
    }
  }

  Future<void> _showHistoryDialog(Customer customer) async {
    if (customer.id == null) return;
    final List<DepositTransaction> history =
        await _depositRepo.getTransactionsByCustomer(customer.id!);

    if (!mounted) return;
    showDialog(
      context: context,
      builder: (dialogContext) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: AppRadius.lgRadius),
        title: Text('Riwayat: ${customer.name}'),
        content: SizedBox(
          width: double.maxFinite,
          child: history.isEmpty
              ? const Text('Belum ada transaksi saldo deposit.')
              : ListView.builder(
                  shrinkWrap: true,
                  itemCount: history.length,
                  itemBuilder: (_, index) {
                    final tx = history[index];
                    final valueText = tx.amount > 0
                        ? CurrencyFormatter.format(tx.amount)
                        : '${tx.quotaKg.toStringAsFixed(1)} kg';
                    return ListTile(
                      dense: true,
                      title: Text(tx.displayType),
                      subtitle: Text(
                        tx.createdAt != null
                            ? DateFormatter.formatDateTime(tx.createdAt!)
                            : '-',
                      ),
                      trailing: Text(
                        '${tx.isCredit ? '+' : '-'}$valueText',
                        style: TextStyle(
                          fontWeight: FontWeight.bold,
                          color: tx.isCredit
                              ? AppThemeColors.success
                              : AppThemeColors.error,
                        ),
                      ),
                    );
                  },
                ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Tutup'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppThemeColors.background,
      appBar: AppBar(
        title: const Text('Deposit & Loyalitas'),
        backgroundColor: AppThemeColors.primary,
        foregroundColor: Colors.white,
      ),
      body: _isLoading
          ? const Center(child: CircularProgressIndicator())
          : _customers.isEmpty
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
                            Icons.account_balance_wallet_outlined,
                            size: 36,
                            color: AppThemeColors.primary,
                          ),
                        ),
                        const SizedBox(height: AppSpacing.md),
                        Text(
                          'Belum ada data pelanggan',
                          textAlign: TextAlign.center,
                          style: AppTypography.titleMedium.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: AppSpacing.xs),
                        Text(
                          'Tambahkan pelanggan di menu Pelanggan atau buat Order Baru untuk mulai mengelola saldo deposit.',
                          textAlign: TextAlign.center,
                          style: AppTypography.bodySmall.copyWith(
                            color: AppThemeColors.textSecondary,
                          ),
                        ),
                      ],
                    ),
                  ),
                )
              : RefreshIndicator(
                  onRefresh: _loadCustomers,
                  child: ListView.builder(
                    padding: const EdgeInsets.all(AppSpacing.lg),
                    itemCount: _customers.length,
                    itemBuilder: (context, index) {
                      final customer = _customers[index];
                      return Container(
                        margin: const EdgeInsets.only(bottom: AppSpacing.sm),
                        decoration: BoxDecoration(
                          color: Colors.white,
                          borderRadius: AppRadius.mdRadius,
                          boxShadow: AppShadows.small,
                        ),
                        child: ListTile(
                          onTap: () => _showManageCustomerSheet(customer),
                          leading: CircleAvatar(
                            backgroundColor: AppThemeColors.primarySurface,
                            child: const Icon(
                              Icons.account_balance_wallet,
                              color: AppThemeColors.primary,
                              size: 20,
                            ),
                          ),
                          title: Text(
                            customer.name,
                            style: AppTypography.titleMedium,
                          ),
                          subtitle: Text(
                            'Saldo: ${CurrencyFormatter.format(customer.depositBalance)} • ${customer.loyaltyPoints} poin',
                            style: AppTypography.bodySmall,
                          ),
                          trailing: const Icon(Icons.chevron_right),
                        ),
                      );
                    },
                  ),
                ),
    );
  }
}
