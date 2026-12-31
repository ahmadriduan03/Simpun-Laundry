import 'package:flutter/material.dart';
import 'package:flutter_laundry_offline_app/core/services/printer_service.dart';
import 'package:flutter_laundry_offline_app/core/services/whatsapp_service.dart';
import 'package:flutter_laundry_offline_app/core/theme/app_theme.dart';
import 'package:flutter_laundry_offline_app/core/utils/currency_formatter.dart';
import 'package:flutter_laundry_offline_app/data/models/order.dart';
import 'package:flutter_laundry_offline_app/data/repositories/order_repository.dart';

class UnclaimedOrdersScreen extends StatefulWidget {
  const UnclaimedOrdersScreen({super.key});

  @override
  State<UnclaimedOrdersScreen> createState() => _UnclaimedOrdersScreenState();
}

class _UnclaimedOrdersScreenState extends State<UnclaimedOrdersScreen> {
  final OrderRepository _orderRepo = OrderRepository();
  final WhatsAppService _waService = WhatsAppService();
  final PrinterService _printerService = PrinterService();

  int _minDays = 3;
  bool _isLoading = true;
  List<Order> _orders = [];

  @override
  void initState() {
    super.initState();
    _loadOrders();
  }

  Future<void> _loadOrders() async {
    setState(() => _isLoading = true);
    try {
      final list = await _orderRepo.getUnclaimedOrders(minDays: _minDays);
      if (mounted) {
        setState(() {
          _orders = list;
          _isLoading = false;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  int _daysWaiting(Order order) {
    final ref = order.updatedAt ?? order.orderDate;
    return DateTime.now().difference(ref).inDays;
  }

  Future<void> _sendReminder(Order order) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      await _waService.sendUnclaimedReminder(order, _daysWaiting(order));
    } catch (e) {
      messenger.showSnackBar(
        SnackBar(
          content: Text(e.toString().replaceFirst('Exception: ', '')),
          backgroundColor: AppThemeColors.error,
        ),
      );
    }
  }

  Future<void> _printLabel(Order order) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      await _printerService.printBagLabel(order);
      messenger.showSnackBar(
        const SnackBar(
          content: Text('Label kantong berhasil dicetak'),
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

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppThemeColors.background,
      appBar: AppBar(
        title: const Text('Cucian Mengendap & Label'),
        backgroundColor: AppThemeColors.primary,
        foregroundColor: Colors.white,
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(AppSpacing.md),
            child: Wrap(
              spacing: AppSpacing.sm,
              children: [3, 7, 14, 30].map((days) {
                final selected = _minDays == days;
                return ChoiceChip(
                  label: Text('> $days hari'),
                  selected: selected,
                  onSelected: (_) {
                    setState(() => _minDays = days);
                    _loadOrders();
                  },
                );
              }).toList(),
            ),
          ),
          Expanded(
            child: _isLoading
                ? const Center(child: CircularProgressIndicator())
                : _orders.isEmpty
                    ? Center(
                        child: Text(
                          'Tidak ada cucian siap ambil yang mengendap > $_minDays hari.',
                          textAlign: TextAlign.center,
                        ),
                      )
                    : RefreshIndicator(
                        onRefresh: _loadOrders,
                        child: ListView.builder(
                          padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
                          itemCount: _orders.length,
                          itemBuilder: (_, idx) {
                            final order = _orders[idx];
                            final days = _daysWaiting(order);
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
                                      Text(order.invoiceNo, style: AppTypography.titleMedium),
                                      Container(
                                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                                        decoration: BoxDecoration(
                                          color: AppThemeColors.warning.withValues(alpha: 0.15),
                                          borderRadius: AppRadius.fullRadius,
                                        ),
                                        child: Text(
                                          '$days hari',
                                          style: const TextStyle(
                                            color: AppThemeColors.warning,
                                            fontWeight: FontWeight.bold,
                                            fontSize: 11,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 4),
                                  Text(
                                    '${order.customerName} • Rak: ${order.rackLocation ?? '-'}',
                                    style: AppTypography.bodyMedium,
                                  ),
                                  Text(
                                    order.isPaid
                                        ? 'LUNAS'
                                        : 'Sisa: ${CurrencyFormatter.format(order.remainingPayment)}',
                                    style: AppTypography.bodySmall.copyWith(
                                      color: order.isPaid
                                          ? AppThemeColors.success
                                          : AppThemeColors.error,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                  const SizedBox(height: AppSpacing.sm),
                                  Row(
                                    children: [
                                      Expanded(
                                        child: OutlinedButton.icon(
                                          onPressed: () => _printLabel(order),
                                          icon: const Icon(Icons.print, size: 16),
                                          label: const Text('Cetak Label'),
                                        ),
                                      ),
                                      const SizedBox(width: AppSpacing.sm),
                                      Expanded(
                                        child: ElevatedButton.icon(
                                          onPressed: () => _sendReminder(order),
                                          style: ElevatedButton.styleFrom(
                                            backgroundColor: const Color(0xFF16A34A),
                                            foregroundColor: Colors.white,
                                          ),
                                          icon: const Icon(Icons.chat, size: 16),
                                          label: const Text('Ingatkan WA'),
                                        ),
                                      ),
                                    ],
                                  ),
                                ],
                              ),
                            );
                          },
                        ),
                      ),
          ),
        ],
      ),
    );
  }
}
