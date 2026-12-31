import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_laundry_offline_app/core/constants/app_constants.dart';
import 'package:flutter_laundry_offline_app/core/services/app_update_service.dart';
import 'package:flutter_laundry_offline_app/core/services/tracking_sync_service.dart';
import 'package:flutter_laundry_offline_app/core/theme/app_theme.dart';
import 'package:flutter_laundry_offline_app/core/utils/currency_formatter.dart';
import 'package:flutter_laundry_offline_app/data/models/order.dart';
import 'package:flutter_laundry_offline_app/data/models/user.dart';
import 'package:flutter_laundry_offline_app/data/repositories/settings_repository.dart';
import 'package:flutter_laundry_offline_app/logic/cubits/auth/auth_cubit.dart';
import 'package:flutter_laundry_offline_app/logic/cubits/auth/auth_state.dart';
import 'package:flutter_laundry_offline_app/logic/cubits/customer/customer_cubit.dart';
import 'package:flutter_laundry_offline_app/logic/cubits/dashboard/dashboard_cubit.dart';
import 'package:flutter_laundry_offline_app/logic/cubits/dashboard/dashboard_state.dart';
import 'package:flutter_laundry_offline_app/logic/cubits/order/order_cubit.dart';
import 'package:flutter_laundry_offline_app/logic/cubits/service/service_cubit.dart';
import 'package:flutter_laundry_offline_app/logic/cubits/printer/printer_cubit.dart';
import 'package:flutter_laundry_offline_app/presentation/screens/orders/order_form_screen.dart';
import 'package:flutter_laundry_offline_app/presentation/screens/orders/order_detail_screen.dart';
import 'package:flutter_laundry_offline_app/presentation/screens/orders/order_list_screen.dart';
import 'package:flutter_laundry_offline_app/presentation/screens/orders/pickup_queue_screen.dart';
import 'package:flutter_laundry_offline_app/presentation/screens/services/service_list_screen.dart';
import 'package:flutter_laundry_offline_app/presentation/screens/settings/printer_settings_screen.dart';
import 'package:flutter_laundry_offline_app/presentation/widgets/order_card.dart';

class DashboardScreen extends StatefulWidget {
  const DashboardScreen({super.key});

  @override
  State<DashboardScreen> createState() => _DashboardScreenState();
}

class _DashboardScreenState extends State<DashboardScreen> with WidgetsBindingObserver {
  late DashboardCubit _dashboardCubit;
  final SettingsRepository _settingsRepo = SettingsRepository();
  final TrackingSyncService _syncService = TrackingSyncService();
  final AppUpdateService _updateService = AppUpdateService();
  bool _isPro = false;
  int _pickupCount = 0;
  Timer? _pickupBadgeTimer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _dashboardCubit = DashboardCubit()..loadDashboard();
    _loadPlanStatus();
    _checkUpdateBanner();
  }

  Future<void> _checkUpdateBanner() async {
    try {
      final info = await _updateService.fetchAvailableUpdate();
      if (info == null || await _updateService.isUpdateDismissed(info)) {
        _updateService.availableUpdateNotifier.value = null;
        return;
      }
      _updateService.availableUpdateNotifier.value = info;
    } catch (_) {
      // Offline / gagal jaringan: abaikan diam-diam.
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _loadPlanStatus();
      _checkUpdateBanner();
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive) {
      _stopPickupBadgeTimer();
    }
  }

  void _startPickupBadgeTimer() {
    _pickupBadgeTimer?.cancel();
    if (!_isPro) return;
    _pickupBadgeTimer = Timer.periodic(
      const Duration(seconds: 45),
      (_) => _loadPickupCount(),
    );
  }

  void _stopPickupBadgeTimer() {
    _pickupBadgeTimer?.cancel();
    _pickupBadgeTimer = null;
  }

  Future<void> _loadPlanStatus() async {
    final s = await _settingsRepo.getAllSettings();
    final isPro = s[AppConstants.keySyncEnabled] == '1' &&
        (s[AppConstants.keyCloudPlan] ?? 'free') == 'pro';
    if (!mounted) return;
    if (isPro != _isPro) {
      setState(() {
        _isPro = isPro;
        if (!isPro) _pickupCount = 0;
      });
    }
    if (isPro) {
      await _loadPickupCount();
      _startPickupBadgeTimer();
    } else {
      _stopPickupBadgeTimer();
    }
  }

  Future<void> _loadPickupCount() async {
    if (!_isPro) return;
    try {
      final list = await _syncService.fetchPickupRequests();
      if (!mounted) return;
      if (list.length != _pickupCount) {
        setState(() => _pickupCount = list.length);
      }
    } catch (_) {
      // Offline / gagal jaringan: abaikan diam-diam agar kasir tetap lancar.
    }
  }

  @override
  void dispose() {
    _stopPickupBadgeTimer();
    WidgetsBinding.instance.removeObserver(this);
    _dashboardCubit.close();
    super.dispose();
  }

  String _getRoleDisplayName(UserRole role) {
    switch (role) {
      case UserRole.owner:
        return 'Owner';
      case UserRole.kasir:
        return 'Kasir';
    }
  }

  @override
  Widget build(BuildContext context) {
    return BlocBuilder<AuthCubit, AuthState>(
      builder: (context, authState) {
        final user = authState is AuthAuthenticated ? authState.user : null;

        return Scaffold(
          backgroundColor: AppThemeColors.background,
          body: BlocBuilder<DashboardCubit, DashboardState>(
            bloc: _dashboardCubit,
            builder: (context, state) {
              return RefreshIndicator(
                onRefresh: () async {
                  _dashboardCubit.loadDashboard();
                  await Future.wait([
                    _loadPlanStatus(),
                    _checkUpdateBanner(),
                  ]);
                },
                color: AppThemeColors.primary,
                child: SingleChildScrollView(
                  physics: const AlwaysScrollableScrollPhysics(),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      // Header with gradient
                      _buildHeader(user, state),

                      // Content
                      Padding(
                        padding: const EdgeInsets.all(AppSpacing.lg),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            ValueListenableBuilder<AppUpdateInfo?>(
                              valueListenable: _updateService.availableUpdateNotifier,
                              builder: (context, updateInfo, _) {
                                if (updateInfo == null) return const SizedBox.shrink();
                                return Padding(
                                  padding: const EdgeInsets.only(bottom: AppSpacing.lg),
                                  child: _buildUpdateBanner(updateInfo),
                                );
                              },
                            ),
                            // Quick Actions
                            _buildQuickActions(),

                            const SizedBox(height: AppSpacing.xl),

                            // Order Status Section
                            _buildOrderStatusSection(state),

                            const SizedBox(height: AppSpacing.xl),

                            // Recent Orders
                            _buildRecentOrders(state),

                            const SizedBox(height: AppSpacing.lg),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        );
      },
    );
  }

  Widget _buildUpdateBanner(AppUpdateInfo info) {
    return Material(
      color: AppThemeColors.primarySurface,
      borderRadius: AppRadius.mdRadius,
      child: InkWell(
        onTap: () => _updateService.showUpdateDialog(context, info),
        borderRadius: AppRadius.mdRadius,
        child: Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          decoration: BoxDecoration(
            borderRadius: AppRadius.mdRadius,
            border: Border.all(color: AppThemeColors.primary.withValues(alpha: 0.4)),
          ),
          child: Row(
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: AppThemeColors.primary,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: const Icon(Icons.system_update, color: Colors.white, size: 20),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Pembaruan Tersedia v${info.latestVersion}',
                      style: AppTypography.labelMedium.copyWith(
                        color: AppThemeColors.primary,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      'Ketuk untuk lihat detail Changelog & tombol update aplikasi.',
                      style: AppTypography.bodySmall.copyWith(
                        color: AppThemeColors.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
              IconButton(
                icon: const Icon(Icons.close, size: 18, color: AppThemeColors.textSecondary),
                tooltip: 'Tutup',
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
                onPressed: () => _updateService.dismissUpdate(info),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _showLogoutConfirmation() {
    showDialog(
      context: context,
      builder: (dialogContext) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: AppThemeColors.error.withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(8),
              ),
              child: const Icon(
                Icons.logout,
                color: AppThemeColors.error,
                size: 24,
              ),
            ),
            const SizedBox(width: 12),
            Text(
              'Logout',
              style: AppTypography.titleMedium.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
        content: Text(
          'Apakah Anda yakin ingin keluar dari aplikasi?',
          style: AppTypography.bodyMedium,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: Text(
              'Batal',
              style: AppTypography.labelMedium.copyWith(
                color: AppThemeColors.textSecondary,
              ),
            ),
          ),
          ElevatedButton(
            onPressed: () {
              Navigator.pop(dialogContext);
              context.read<AuthCubit>().logout();
            },
            style: ElevatedButton.styleFrom(
              backgroundColor: AppThemeColors.error,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(8),
              ),
            ),
            child: Text(
              'Logout',
              style: AppTypography.labelMedium.copyWith(
                color: Colors.white,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildHeader(User? user, DashboardState state) {
    int todayRevenue = 0;
    int monthOrders = 0;

    if (state is DashboardLoaded) {
      todayRevenue = state.todayRevenue;
      monthOrders = state.monthOrderCount;
    }

    return Container(
      width: double.infinity,
      decoration: const BoxDecoration(
        gradient: AppThemeColors.headerGradient,
      ),
      child: SafeArea(
        bottom: false,
        child: Padding(
          padding: const EdgeInsets.all(AppSpacing.lg),
          child: Column(
            children: [
              // Top row - User info
              Row(
                children: [
                  // Avatar
                  Container(
                    width: 44,
                    height: 44,
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: AppRadius.fullRadius,
                    ),
                    child: const Icon(
                      Icons.person,
                      color: AppThemeColors.primary,
                      size: 24,
                    ),
                  ),
                  const SizedBox(width: AppSpacing.md),
                  // Name & greeting
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Selamat Datang,',
                          style: AppTypography.bodySmall.copyWith(
                            color: Colors.white70,
                          ),
                        ),
                        Text(
                          user?.name ?? 'User',
                          style: AppTypography.titleMedium.copyWith(
                            color: Colors.white,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ],
                    ),
                  ),
                  // Role badge
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: AppSpacing.md,
                      vertical: AppSpacing.xs,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.white.withValues(alpha: 0.2),
                      borderRadius: AppRadius.fullRadius,
                    ),
                    child: Text(
                      user != null ? _getRoleDisplayName(user.role) : '-',
                      style: AppTypography.labelSmall.copyWith(
                        color: Colors.white,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  const SizedBox(width: AppSpacing.sm),
                  // Logout button
                  GestureDetector(
                    onTap: _showLogoutConfirmation,
                    child: Container(
                      width: 40,
                      height: 40,
                      decoration: BoxDecoration(
                        color: Colors.white.withValues(alpha: 0.2),
                        borderRadius: AppRadius.fullRadius,
                      ),
                      child: const Icon(
                        Icons.logout,
                        color: Colors.white,
                        size: 20,
                      ),
                    ),
                  ),
                ],
              ),

              const SizedBox(height: AppSpacing.xl),

              // Stats cards
              Row(
                children: [
                  Expanded(
                    child: _buildHeaderStatCard(
                      icon: Icons.account_balance_wallet_outlined,
                      label: 'Omzet Hari Ini',
                      value: CurrencyFormatter.formatCompact(todayRevenue),
                    ),
                  ),
                  const SizedBox(width: AppSpacing.md),
                  Expanded(
                    child: _buildHeaderStatCard(
                      icon: Icons.receipt_long_outlined,
                      label: 'Order Bulan Ini',
                      value: monthOrders.toString(),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildHeaderStatCard({
    required IconData icon,
    required String label,
    required String value,
  }) {
    return Container(
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.15),
        borderRadius: AppRadius.mdRadius,
        border: Border.all(
          color: Colors.white.withValues(alpha: 0.2),
        ),
      ),
      child: Row(
        children: [
          Icon(icon, color: Colors.white, size: 24),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  style: AppTypography.labelSmall.copyWith(
                    color: Colors.white70,
                    fontSize: 10,
                  ),
                ),
                Text(
                  value,
                  style: AppTypography.titleMedium.copyWith(
                    color: Colors.white,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildQuickActions() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Menu Cepat',
          style: AppTypography.titleMedium.copyWith(
            fontWeight: FontWeight.bold,
          ),
        ),
        const SizedBox(height: AppSpacing.md),
        Row(
          children: [
            Expanded(
              child: _buildQuickActionItem(
                icon: Icons.add_circle,
                label: 'Order Baru',
                color: AppThemeColors.primary,
                onTap: () {
                  Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => MultiBlocProvider(
                        providers: [
                          BlocProvider(create: (_) => ServiceCubit()..loadServices()),
                          BlocProvider(create: (_) => CustomerCubit()..loadCustomers()),
                          BlocProvider.value(value: context.read<OrderCubit>()),
                        ],
                        child: const OrderFormScreen(),
                      ),
                    ),
                  ).then((_) => _dashboardCubit.loadDashboard());
                },
              ),
            ),
            const SizedBox(width: AppSpacing.md),
            Expanded(
              child: _buildQuickActionItem(
                icon: Icons.local_laundry_service,
                label: 'Layanan',
                color: AppThemeColors.primary,
                onTap: () {
                  Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => BlocProvider(
                        create: (_) => ServiceCubit()..loadServices(),
                        child: const ServiceListScreen(),
                      ),
                    ),
                  );
                },
              ),
            ),
            const SizedBox(width: AppSpacing.md),
            Expanded(
              child: _buildQuickActionItem(
                icon: Icons.print,
                label: 'Printer',
                color: AppThemeColors.warning,
                onTap: () {
                  Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => BlocProvider(
                        create: (_) => PrinterCubit(),
                        child: const PrinterSettingsScreen(),
                      ),
                    ),
                  );
                },
              ),
            ),
            if (_isPro) ...[
              const SizedBox(width: AppSpacing.md),
              Expanded(
                child: _buildQuickActionItem(
                  icon: Icons.local_shipping_outlined,
                  label: 'Jemput',
                  color: AppThemeColors.success,
                  badgeCount: _pickupCount,
                  onTap: () {
                    Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) => MultiBlocProvider(
                          providers: [
                            BlocProvider(create: (_) => ServiceCubit()..loadServices()),
                            BlocProvider(create: (_) => CustomerCubit()..loadCustomers()),
                            BlocProvider.value(value: context.read<OrderCubit>()),
                          ],
                          child: const PickupQueueScreen(),
                        ),
                      ),
                    ).then((_) {
                      _dashboardCubit.loadDashboard();
                      _loadPickupCount();
                    });
                  },
                ),
              ),
            ],
          ],
        ),
      ],
    );
  }

  Widget _buildQuickActionItem({
    required IconData icon,
    required String label,
    required Color color,
    required VoidCallback onTap,
    int badgeCount = 0,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(
          vertical: AppSpacing.lg,
        ),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: AppRadius.lgRadius,
          boxShadow: [
            BoxShadow(
              color: color.withValues(alpha: 0.15),
              blurRadius: 10,
              offset: const Offset(0, 4),
            ),
          ],
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Stack(
              clipBehavior: Clip.none,
              children: [
                Container(
                  width: 48,
                  height: 48,
                  decoration: BoxDecoration(
                    color: color.withValues(alpha: 0.1),
                    borderRadius: AppRadius.mdRadius,
                  ),
                  child: Icon(icon, color: color, size: 24),
                ),
                if (badgeCount > 0)
                  Positioned(
                    top: -6,
                    right: -6,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 2,
                      ),
                      constraints: const BoxConstraints(
                        minWidth: 20,
                        minHeight: 20,
                      ),
                      decoration: BoxDecoration(
                        color: AppThemeColors.error,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: Colors.white, width: 1.5),
                      ),
                      alignment: Alignment.center,
                      child: Text(
                        badgeCount > 99 ? '99+' : '$badgeCount',
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 10,
                          fontWeight: FontWeight.bold,
                          height: 1.0,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: AppSpacing.sm),
            Text(
              label,
              style: AppTypography.labelMedium.copyWith(
                fontWeight: FontWeight.w500,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildOrderStatusSection(DashboardState state) {
    Map<OrderStatus, int> counts = {
      OrderStatus.pending: 0,
      OrderStatus.process: 0,
      OrderStatus.ready: 0,
      OrderStatus.done: 0,
    };

    if (state is DashboardLoaded) {
      counts = Map.from(state.todayStatusCounts);
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Status Order Hari Ini',
          style: AppTypography.titleMedium.copyWith(
            fontWeight: FontWeight.bold,
          ),
        ),
        const SizedBox(height: AppSpacing.md),
        Container(
          padding: const EdgeInsets.all(AppSpacing.md),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: AppRadius.lgRadius,
            boxShadow: AppShadows.small,
          ),
          child: Row(
            children: [
              _buildStatusItem(
                'Pending',
                counts[OrderStatus.pending] ?? 0,
                AppThemeColors.warning,
              ),
              _buildStatusDivider(),
              _buildStatusItem(
                'Proses',
                counts[OrderStatus.process] ?? 0,
                AppThemeColors.primary,
              ),
              _buildStatusDivider(),
              _buildStatusItem(
                'Siap',
                counts[OrderStatus.ready] ?? 0,
                AppThemeColors.success,
              ),
              _buildStatusDivider(),
              _buildStatusItem(
                'Selesai',
                counts[OrderStatus.done] ?? 0,
                AppThemeColors.completed,
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildStatusItem(String label, int count, Color color) {
    return Expanded(
      child: Column(
        children: [
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: color.withValues(alpha: 0.1),
              shape: BoxShape.circle,
            ),
            child: Center(
              child: Text(
                count.toString(),
                style: AppTypography.titleMedium.copyWith(
                  color: color,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
          ),
          const SizedBox(height: AppSpacing.xs),
          Text(
            label,
            style: AppTypography.labelSmall.copyWith(
              color: AppThemeColors.textSecondary,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildStatusDivider() {
    return Container(
      width: 1,
      height: 50,
      color: AppThemeColors.border,
    );
  }

  Widget _buildRecentOrders(DashboardState state) {
    List<Order> recentOrders = [];

    if (state is DashboardLoaded) {
      // Limit to 5 orders
      recentOrders = state.recentOrders.take(5).toList();
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(
              'Order Terbaru',
              style: AppTypography.titleMedium.copyWith(
                fontWeight: FontWeight.bold,
              ),
            ),
            GestureDetector(
              onTap: () {
                // Navigate to orders list
                Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => BlocProvider.value(
                      value: context.read<OrderCubit>(),
                      child: const OrderListScreen(),
                    ),
                  ),
                ).then((_) {
                  _dashboardCubit.loadDashboard();
                });
              },
              child: Text(
                'Lihat Semua',
                style: AppTypography.labelMedium.copyWith(
                  color: AppThemeColors.primary,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: AppSpacing.md),
        if (state is DashboardLoading)
          const Center(
            child: Padding(
              padding: EdgeInsets.all(32),
              child: CircularProgressIndicator(
                color: AppThemeColors.primary,
              ),
            ),
          )
        else if (recentOrders.isEmpty)
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(AppSpacing.xxl),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: AppRadius.lgRadius,
              boxShadow: AppShadows.small,
            ),
            child: Column(
              children: [
                Icon(
                  Icons.receipt_long_outlined,
                  size: 48,
                  color: AppThemeColors.textSecondary.withValues(alpha: 0.5),
                ),
                const SizedBox(height: AppSpacing.md),
                Text(
                  'Belum ada order hari ini',
                  style: AppTypography.bodyMedium.copyWith(
                    color: AppThemeColors.textSecondary,
                  ),
                ),
              ],
            ),
          )
        else
          ...recentOrders.map((order) => Padding(
                padding: const EdgeInsets.only(bottom: AppSpacing.sm),
                child: OrderCard(
                  order: order,
                  onTap: () {
                    Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) => BlocProvider.value(
                          value: context.read<OrderCubit>(),
                          child: OrderDetailScreen(orderId: order.id!),
                        ),
                      ),
                    ).then((_) => _dashboardCubit.loadDashboard());
                  },
                ),
              )),
      ],
    );
  }
}
