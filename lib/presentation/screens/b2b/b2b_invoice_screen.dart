import 'package:flutter/material.dart';
import 'package:flutter_laundry_offline_app/core/services/whatsapp_service.dart';
import 'package:flutter_laundry_offline_app/core/theme/app_theme.dart';
import 'package:flutter_laundry_offline_app/core/utils/currency_formatter.dart';
import 'package:flutter_laundry_offline_app/data/models/b2b_invoice.dart';
import 'package:flutter_laundry_offline_app/data/models/customer.dart';
import 'package:flutter_laundry_offline_app/data/repositories/b2b_repository.dart';
import 'package:flutter_laundry_offline_app/data/repositories/customer_repository.dart';

class B2bInvoiceScreen extends StatefulWidget {
  const B2bInvoiceScreen({super.key});

  @override
  State<B2bInvoiceScreen> createState() => _B2bInvoiceScreenState();
}

class _B2bInvoiceScreenState extends State<B2bInvoiceScreen> {
  final B2bRepository _b2bRepo = B2bRepository();
  final CustomerRepository _customerRepo = CustomerRepository();
  final WhatsAppService _waService = WhatsAppService();

  bool _isLoading = true;
  List<B2bInvoice> _invoices = [];
  List<Customer> _customers = [];

  @override
  void initState() {
    super.initState();
    _loadData();
  }

  Future<void> _loadData() async {
    setState(() => _isLoading = true);
    try {
      final invs = await _b2bRepo.getAllInvoices();
      final custs = await _customerRepo.getAllCustomers();
      if (mounted) {
        setState(() {
          _invoices = invs;
          _customers = custs;
          _isLoading = false;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  void _showCreateInvoiceDialog() {
    if (_customers.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Tambahkan pelanggan mitra dulu')),
      );
      return;
    }

    Customer selected = _customers.first;
    final now = DateTime.now();
    final periodCtrl = TextEditingController(
      text: '${now.month.toString().padLeft(2, '0')}/${now.year}',
    );

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (_, setDlg) => AlertDialog(
          shape: RoundedRectangleBorder(borderRadius: AppRadius.lgRadius),
          title: const Text('Buat Tagihan B2B Bulan Ini'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              DropdownButtonFormField<int>(
                initialValue: selected.id,
                decoration: InputDecoration(
                  labelText: 'Pelanggan / Mitra',
                  border: OutlineInputBorder(borderRadius: AppRadius.mdRadius),
                ),
                items: _customers
                    .where((c) => c.id != null)
                    .map((c) => DropdownMenuItem(value: c.id, child: Text(c.name)))
                    .toList(),
                onChanged: (id) {
                  final match = _customers.firstWhere((c) => c.id == id);
                  setDlg(() => selected = match);
                },
              ),
              const SizedBox(height: AppSpacing.sm),
              TextField(
                controller: periodCtrl,
                decoration: InputDecoration(
                  labelText: 'Label Periode',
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
                final nav = Navigator.of(ctx);
                final messenger = ScaffoldMessenger.of(context);
                try {
                  final start = DateTime(now.year, now.month, 1);
                  final end = DateTime(now.year, now.month + 1, 0);
                  await _b2bRepo.generateInvoiceForCustomer(
                    customerId: selected.id!,
                    customerName: selected.name,
                    customerPhone: selected.phone,
                    periodLabel: periodCtrl.text.trim(),
                    start: start,
                    end: end,
                    dueDate: now.add(const Duration(days: 14)),
                  );
                  nav.pop();
                  await _loadData();
                } catch (e) {
                  messenger.showSnackBar(
                    SnackBar(content: Text('$e'), backgroundColor: AppThemeColors.error),
                  );
                }
              },
              child: const Text('Buat Rekap'),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _confirmMarkAsPaid(B2bInvoice inv) async {
    if (inv.id == null) return;
    String selectedMethod = 'transfer';
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (_, setDlg) => AlertDialog(
          shape: RoundedRectangleBorder(borderRadius: AppRadius.lgRadius),
          title: const Text('Tandai Tagihan Lunas?'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Melunasi ${inv.invoiceNo} (${inv.customerName}) akan mencatat pembayaran otomatis ke laporan keuangan dan melunasi order periode ${inv.periodLabel}.',
              ),
              const SizedBox(height: AppSpacing.md),
              DropdownButtonFormField<String>(
                initialValue: selectedMethod,
                decoration: InputDecoration(
                  labelText: 'Metode Pembayaran',
                  border: OutlineInputBorder(borderRadius: AppRadius.mdRadius),
                ),
                items: const [
                  DropdownMenuItem(value: 'transfer', child: Text('Transfer Bank')),
                  DropdownMenuItem(value: 'cash', child: Text('Tunai')),
                  DropdownMenuItem(value: 'qris', child: Text('QRIS')),
                ],
                onChanged: (v) {
                  if (v != null) setDlg(() => selectedMethod = v);
                },
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Batal'),
            ),
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: AppThemeColors.success,
                foregroundColor: Colors.white,
              ),
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Ya, Lunasi'),
            ),
          ],
        ),
      ),
    );
    if (confirmed != true) return;

    final messenger = ScaffoldMessenger.of(context);
    try {
      await _b2bRepo.markAsPaid(
        inv.id!,
        inv.totalAmount,
        paymentMethod: selectedMethod,
      );
      await _loadData();
      messenger.showSnackBar(
        SnackBar(
          content: Text('Tagihan ${inv.invoiceNo} berhasil ditandai lunas'),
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

  Future<void> _sendWa(B2bInvoice inv) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      await _waService.sendB2bInvoice(
        customerName: inv.customerName,
        phone: inv.customerPhone ?? '',
        invoiceNo: inv.invoiceNo,
        periodLabel: inv.periodLabel,
        orderCount: inv.orderCount,
        totalAmount: inv.totalAmount,
        paidAmount: inv.paidAmount,
        dueDate: inv.dueDate,
      );
    } catch (e) {
      messenger.showSnackBar(
        SnackBar(content: Text('$e'), backgroundColor: AppThemeColors.error),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppThemeColors.background,
      appBar: AppBar(
        title: const Text('Tagihan Gabungan B2B'),
        backgroundColor: AppThemeColors.primary,
        foregroundColor: Colors.white,
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _showCreateInvoiceDialog,
        backgroundColor: AppThemeColors.primary,
        foregroundColor: Colors.white,
        icon: const Icon(Icons.receipt_long),
        label: const Text('Buat Tagihan'),
      ),
      body: _isLoading
          ? const Center(child: CircularProgressIndicator())
          : _invoices.isEmpty
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: AppSpacing.xxl,
                      vertical: AppSpacing.xl,
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.receipt_long_outlined,
                          size: 56,
                          color: AppThemeColors.primary.withValues(alpha: 0.45),
                        ),
                        const SizedBox(height: AppSpacing.md),
                        Text(
                          'Belum ada tagihan B2B',
                          textAlign: TextAlign.center,
                          style: AppTypography.titleMedium.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: AppSpacing.xs),
                        Text(
                          'Gabungkan order bulanan kos/hotel/klinik jadi 1 invoice agar mudah ditagih.',
                          textAlign: TextAlign.center,
                          style: AppTypography.bodySmall.copyWith(
                            color: AppThemeColors.textSecondary,
                            height: 1.5,
                          ),
                        ),
                      ],
                    ),
                  ),
                )
              : ListView.builder(
                  padding: const EdgeInsets.all(AppSpacing.lg),
                  itemCount: _invoices.length,
                  itemBuilder: (_, idx) {
                    final inv = _invoices[idx];
                    return Container(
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
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Text(inv.invoiceNo, style: AppTypography.labelMedium.copyWith(fontWeight: FontWeight.bold)),
                              Text(
                                inv.isPaid ? 'LUNAS' : 'Sisa ${CurrencyFormatter.format(inv.remaining)}',
                                style: TextStyle(
                                  fontWeight: FontWeight.bold,
                                  color: inv.isPaid ? AppThemeColors.success : AppThemeColors.error,
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 4),
                          Text('${inv.customerName} • Periode ${inv.periodLabel} (${inv.orderCount} order)'),
                          Text('Total: ${CurrencyFormatter.format(inv.totalAmount)}', style: AppTypography.bodySmall),
                          const SizedBox(height: AppSpacing.sm),
                          Row(
                            children: [
                              Expanded(
                                child: OutlinedButton.icon(
                                  onPressed: () => _sendWa(inv),
                                  icon: const Icon(Icons.chat, size: 16),
                                  label: const Text('Kirim WA'),
                                ),
                              ),
                              if (!inv.isPaid) ...[
                                const SizedBox(width: AppSpacing.sm),
                                Expanded(
                                  child: ElevatedButton(
                                    onPressed: () => _confirmMarkAsPaid(inv),
                                    style: ElevatedButton.styleFrom(
                                      backgroundColor: AppThemeColors.success,
                                      foregroundColor: Colors.white,
                                    ),
                                    child: const Text('Tandai Lunas'),
                                  ),
                                ),
                              ],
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
