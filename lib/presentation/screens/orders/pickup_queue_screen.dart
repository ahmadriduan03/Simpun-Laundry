import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_laundry_offline_app/core/services/tracking_sync_service.dart';
import 'package:flutter_laundry_offline_app/core/theme/app_theme.dart';
import 'package:flutter_laundry_offline_app/core/utils/currency_formatter.dart';
import 'package:flutter_laundry_offline_app/logic/cubits/auth/auth_cubit.dart';
import 'package:flutter_laundry_offline_app/logic/cubits/customer/customer_cubit.dart';
import 'package:flutter_laundry_offline_app/logic/cubits/order/order_cubit.dart';
import 'package:flutter_laundry_offline_app/logic/cubits/service/service_cubit.dart';
import 'package:flutter_laundry_offline_app/presentation/screens/orders/order_form_screen.dart';
import 'package:url_launcher/url_launcher.dart';

/// Halaman Antrean Jemput Hybrid (menarik permintaan dari Form Jemput Web).
class PickupQueueScreen extends StatefulWidget {
  final bool showLogoutButton;

  const PickupQueueScreen({super.key, this.showLogoutButton = false});

  @override
  State<PickupQueueScreen> createState() => _PickupQueueScreenState();
}

class _PickupQueueScreenState extends State<PickupQueueScreen> {
  final TrackingSyncService _syncService = TrackingSyncService();
  bool _isLoading = true;
  String? _error;
  List<Map<String, dynamic>> _requests = [];

  @override
  void initState() {
    super.initState();
    _loadRequests();
  }

  Future<void> _loadRequests() async {
    setState(() {
      _isLoading = true;
      _error = null;
    });
    try {
      final list = await _syncService.fetchPickupRequests();
      if (!mounted) return;
      setState(() {
        _requests = list;
        _isLoading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString().replaceAll('Exception: ', '');
        _isLoading = false;
      });
    }
  }

  Future<void> _openUrl(String rawUrl) async {
    final uri = Uri.tryParse(rawUrl.trim());
    final isSafeHttp = uri != null &&
        (uri.scheme == 'https' || uri.scheme == 'http') &&
        uri.host.isNotEmpty;
    if (!isSafeHttp) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Tautan tidak valid (hanya mendukung http/https).'),
            backgroundColor: AppThemeColors.error,
          ),
        );
      }
      return;
    }
    if (await canLaunchUrl(uri)) {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    } else if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Tidak dapat membuka tautan.'),
          backgroundColor: AppThemeColors.error,
        ),
      );
    }
  }

  void _openMaps(Map<String, dynamic> req) {
    final mapsUrl = (req['maps_url'] ?? '').toString().trim();
    if (mapsUrl.isNotEmpty) {
      _openUrl(mapsUrl);
      return;
    }
    final address = (req['pickup_address'] ?? '').toString().trim();
    if (address.isEmpty) return;
    _openUrl('https://www.google.com/maps/search/?api=1&query=${Uri.encodeComponent(address)}');
  }

  void _openWhatsApp(String phone, String refCode, String customerName) {
    final clean = phone.replaceAll(RegExp(r'[^0-9]'), '');
    if (clean.isEmpty) return;
    final waNumber = clean.startsWith('0') ? '62${clean.substring(1)}' : clean;
    final msg = 'Halo $customerName, kami dari outlet ingin mengonfirmasi jadwal jemput laundry Anda ($refCode).';
    _openUrl('https://wa.me/$waNumber?text=${Uri.encodeComponent(msg)}');
  }

  Future<void> _processToOrder(Map<String, dynamic> req) async {
    final id = (req['id'] as num?)?.toInt() ?? 0;
    final refCode = (req['ref_code'] ?? '').toString();
    final name = (req['customer_name'] ?? '').toString();
    final phone = (req['customer_phone'] ?? '').toString();
    final address = (req['pickup_address'] ?? '').toString();
    final date = (req['pickup_date'] ?? '').toString();
    final slot = (req['pickup_slot'] ?? '').toString();
    final notes = (req['notes'] ?? '').toString().trim();
    final estWeight = (req['estimated_weight_kg'] as num?)?.toDouble() ?? 0;
    final estShip = (req['estimated_shipping_fee'] as num?)?.toInt() ?? 0;
    final estTotal = (req['estimated_total_price'] as num?)?.toInt() ?? 0;

    // Ekstrak nama layanan, estimasi qty, dan satuan (kg/pcs/m2) dari format catatan Form Jemput web:
    // "Layanan: Cuci Setrika (±3 kg × Rp 10.000 = Rp 30.000)"
    String? initialServiceName;
    double? initialServiceQty;
    String? initialServiceUnit;
    final svcMatch = RegExp(
      r'Layanan:\s*(.+?)\s*\(±?([0-9]+(?:[.,][0-9]+)?)\s*([^\s)×]+)',
      caseSensitive: false,
    ).firstMatch(notes);
    if (svcMatch != null) {
      initialServiceName = svcMatch.group(1)?.trim();
      final rawQty = (svcMatch.group(2) ?? '').replaceAll(',', '.');
      final parsedQty = double.tryParse(rawQty);
      if (parsedQty != null && parsedQty > 0) {
        initialServiceQty = parsedQty;
      }
      final rawUnit = svcMatch.group(3)?.trim().toLowerCase();
      if (rawUnit != null && rawUnit.isNotEmpty) {
        initialServiceUnit = rawUnit == 'm²' ? 'm2' : rawUnit;
      }
    }
    if ((initialServiceQty == null || initialServiceQty <= 0) && estWeight > 0) {
      initialServiceQty = estWeight;
    }

    final noteParts = <String>[
      if (refCode.isNotEmpty) '[$refCode]',
      if (date.isNotEmpty || slot.isNotEmpty) 'Jadwal: $date ($slot)',
      if (notes.isNotEmpty) notes,
      if (estShip > 0) 'Est. Ongkir: ${CurrencyFormatter.format(estShip)}',
      if (estTotal > 0) 'Est. Total Sementara: ${CurrencyFormatter.format(estTotal)}',
      if (address.isNotEmpty) 'Alamat: $address',
    ];

    final created = await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (_) => MultiBlocProvider(
          providers: [
            BlocProvider.value(value: context.read<OrderCubit>()),
            BlocProvider.value(value: context.read<CustomerCubit>()),
            BlocProvider.value(value: context.read<ServiceCubit>()),
          ],
          child: OrderFormScreen(
            initialCustomerName: name,
            initialCustomerPhone: phone,
            initialPickupAddress: address,
            initialDeliveryFee: estShip,
            initialNotes: noteParts.join(' | '),
            initialServiceName: initialServiceName,
            initialServiceQty: initialServiceQty,
            initialServiceUnit: initialServiceUnit,
            pickupRequestId: id > 0 ? id : null,
          ),
        ),
      ),
    );

    if (created == true && mounted) {
      await _loadRequests();
    }
  }

  Future<void> _cancelRequest(Map<String, dynamic> req) async {
    final id = (req['id'] as num?)?.toInt() ?? 0;
    final refCode = (req['ref_code'] ?? '').toString();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Batalkan Permintaan Jemput?'),
        content: Text('Permintaan $refCode akan dihapus dari antrean.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Batal'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: AppThemeColors.error),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Ya, Batalkan'),
          ),
        ],
      ),
    );
    if (confirmed != true || id <= 0) return;
    final ok = await _syncService.updatePickupRequestStatus(id, 'cancelled');
    if (!mounted) return;
    if (ok) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('$refCode dibatalkan'),
          backgroundColor: AppThemeColors.success,
        ),
      );
      await _loadRequests();
    } else {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Gagal membatalkan permintaan. Periksa koneksi internet.'),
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
        title: const Text('Antrean Jemput'),
        backgroundColor: AppThemeColors.primary,
        foregroundColor: Colors.white,
        elevation: 0,
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh),
            tooltip: 'Muat ulang antrean',
            onPressed: _loadRequests,
          ),
          if (widget.showLogoutButton)
            IconButton(
              icon: const Icon(Icons.logout),
              tooltip: 'Keluar',
              onPressed: () => context.read<AuthCubit>().logout(),
            ),
        ],
      ),
      body: _buildBody(),
    );
  }

  Widget _buildBody() {
    if (_isLoading) {
      return const Center(
        child: CircularProgressIndicator(color: AppThemeColors.primary),
      );
    }

    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(AppSpacing.xl),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.cloud_off, size: 48, color: AppThemeColors.textSecondary),
              const SizedBox(height: AppSpacing.md),
              Text(
                _error!,
                textAlign: TextAlign.center,
                style: AppTypography.bodyMedium.copyWith(color: AppThemeColors.textSecondary),
              ),
              const SizedBox(height: AppSpacing.lg),
              ElevatedButton.icon(
                onPressed: _loadRequests,
                icon: const Icon(Icons.refresh),
                label: const Text('Coba Lagi'),
              ),
            ],
          ),
        ),
      );
    }

    if (_requests.isEmpty) {
      return RefreshIndicator(
        onRefresh: _loadRequests,
        color: AppThemeColors.primary,
        child: ListView(
          children: [
            SizedBox(height: MediaQuery.of(context).size.height * 0.25),
            const Icon(Icons.local_shipping_outlined, size: 56, color: AppThemeColors.textHint),
            const SizedBox(height: AppSpacing.md),
            Text(
              'Belum ada permintaan jemput',
              textAlign: TextAlign.center,
              style: AppTypography.titleMedium.copyWith(fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: AppSpacing.xs),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: AppSpacing.xl),
              child: Text(
                'Permintaan dari link Form Jemput cabang akan muncul di sini saat online.',
                textAlign: TextAlign.center,
                style: AppTypography.bodySmall.copyWith(color: AppThemeColors.textSecondary),
              ),
            ),
          ],
        ),
      );
    }

    return RefreshIndicator(
      onRefresh: _loadRequests,
      color: AppThemeColors.primary,
      child: ListView.builder(
        padding: const EdgeInsets.all(AppSpacing.lg),
        itemCount: _requests.length,
        itemBuilder: (context, index) => _buildRequestCard(_requests[index]),
      ),
    );
  }

  Widget _buildRequestCard(Map<String, dynamic> req) {
    final refCode = (req['ref_code'] ?? '-').toString();
    final name = (req['customer_name'] ?? '-').toString();
    final phone = (req['customer_phone'] ?? '').toString();
    final address = (req['pickup_address'] ?? '-').toString();
    final date = (req['pickup_date'] ?? '-').toString();
    final slot = (req['pickup_slot'] ?? '-').toString();
    final notes = (req['notes'] ?? '').toString().trim();
    final mapsUrl = (req['maps_url'] ?? '').toString().trim();
    final estWeight = (req['estimated_weight_kg'] as num?)?.toDouble() ?? 0;
    final estDist = (req['estimated_distance_km'] as num?)?.toDouble() ?? 0;
    final estShip = (req['estimated_shipping_fee'] as num?)?.toInt() ?? 0;
    final estTotal = (req['estimated_total_price'] as num?)?.toInt() ?? 0;

    return Container(
      margin: const EdgeInsets.only(bottom: AppSpacing.md),
      padding: const EdgeInsets.all(AppSpacing.lg),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: AppRadius.mdRadius,
        border: Border.all(color: AppThemeColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: AppThemeColors.primarySurface,
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  refCode,
                  style: AppTypography.labelSmall.copyWith(
                    color: AppThemeColors.primary,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              const Spacer(),
              Icon(Icons.schedule, size: 14, color: AppThemeColors.textSecondary),
              const SizedBox(width: 4),
              Text(
                '$date • $slot',
                style: AppTypography.labelSmall.copyWith(
                  color: AppThemeColors.textSecondary,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.sm),
          Text(
            name,
            style: AppTypography.titleMedium.copyWith(fontWeight: FontWeight.w700),
          ),
          if (phone.isNotEmpty) ...[
            const SizedBox(height: 2),
            InkWell(
              onTap: () => _openWhatsApp(phone, refCode, name),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.phone_outlined, size: 14, color: AppThemeColors.success),
                  const SizedBox(width: 4),
                  Text(
                    phone,
                    style: AppTypography.bodySmall.copyWith(
                      color: AppThemeColors.success,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(width: 4),
                  Text(
                    '(Chat WA)',
                    style: AppTypography.labelSmall.copyWith(color: AppThemeColors.textSecondary),
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: AppSpacing.sm),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Icon(Icons.location_on_outlined, size: 16, color: AppThemeColors.textSecondary),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  address,
                  style: AppTypography.bodySmall.copyWith(color: AppThemeColors.textPrimary),
                ),
              ),
            ],
          ),
          if (notes.isNotEmpty || estTotal > 0 || estShip > 0 || estWeight > 0) ...[
            const SizedBox(height: AppSpacing.sm),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: AppThemeColors.background,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: AppThemeColors.border),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (notes.isNotEmpty)
                    Text(
                      notes,
                      style: AppTypography.bodySmall.copyWith(color: AppThemeColors.textPrimary),
                    ),
                  if (estTotal > 0 || estShip > 0 || estWeight > 0) ...[
                    if (notes.isNotEmpty) const SizedBox(height: 4),
                    Text(
                      [
                        if (estWeight > 0) '±${estWeight.toStringAsFixed(1)} kg',
                        if (estDist > 0) '±${estDist.toStringAsFixed(1)} km',
                        'Ongkir: ${CurrencyFormatter.format(estShip)}',
                        'Est. Total: ${CurrencyFormatter.format(estTotal)}',
                      ].join(' • '),
                      style: AppTypography.labelSmall.copyWith(
                        color: AppThemeColors.primary,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
          const SizedBox(height: AppSpacing.md),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              OutlinedButton.icon(
                onPressed: () => _openMaps(req),
                icon: const Icon(Icons.map_outlined, size: 16),
                label: Text(mapsUrl.isNotEmpty ? 'Buka Google Maps' : 'Cari di Maps'),
              ),
              OutlinedButton.icon(
                onPressed: () => _cancelRequest(req),
                style: OutlinedButton.styleFrom(foregroundColor: AppThemeColors.error),
                icon: const Icon(Icons.close, size: 16),
                label: const Text('Batal'),
              ),
              ElevatedButton.icon(
                onPressed: () => _processToOrder(req),
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppThemeColors.primary,
                  foregroundColor: Colors.white,
                ),
                icon: const Icon(Icons.add_shopping_cart, size: 16),
                label: const Text('Proses → Order Baru'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
