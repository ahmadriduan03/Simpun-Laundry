import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_laundry_offline_app/core/services/app_update_service.dart';
import 'package:flutter_laundry_offline_app/core/services/tracking_sync_service.dart';
import 'package:flutter_laundry_offline_app/core/theme/app_theme.dart';
import 'package:flutter_laundry_offline_app/data/models/user.dart';
import 'package:flutter_laundry_offline_app/logic/cubits/auth/auth_cubit.dart';
import 'package:flutter_laundry_offline_app/logic/cubits/auth/auth_state.dart';
import 'package:flutter_laundry_offline_app/logic/cubits/customer/customer_cubit.dart';
import 'package:flutter_laundry_offline_app/logic/cubits/order/order_cubit.dart';
import 'package:flutter_laundry_offline_app/logic/cubits/service/service_cubit.dart';
import 'package:flutter_laundry_offline_app/logic/cubits/user/user_cubit.dart';
import 'package:flutter_laundry_offline_app/logic/cubits/report/report_cubit.dart';
import 'package:flutter_laundry_offline_app/presentation/screens/commissions/commission_screen.dart';
import 'package:flutter_laundry_offline_app/presentation/screens/dashboard/dashboard_screen.dart';
import 'package:flutter_laundry_offline_app/presentation/screens/orders/order_list_screen.dart';
import 'package:flutter_laundry_offline_app/presentation/screens/orders/pickup_queue_screen.dart';
import 'package:flutter_laundry_offline_app/presentation/screens/reports/report_screen.dart';
import 'package:flutter_laundry_offline_app/presentation/screens/settings/settings_screen.dart';
import 'package:flutter_laundry_offline_app/presentation/widgets/owner_only.dart';

class MainScreen extends StatefulWidget {
  const MainScreen({super.key});

  @override
  State<MainScreen> createState() => _MainScreenState();
}

class _MainScreenState extends State<MainScreen> with WidgetsBindingObserver {
  int _currentIndex = 0;
  late OrderCubit _orderCubit;
  final ReportCubit _reportCubit = ReportCubit();
  final TrackingSyncService _syncService = TrackingSyncService();
  Timer? _autoSyncTimer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _orderCubit = OrderCubit()..loadOrders();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _syncService.triggerBackgroundSync(refreshPlan: true);
      _startAutoSyncTimer();
      Future.delayed(const Duration(milliseconds: 500), () {
        if (!mounted) return;
        AppUpdateService().checkAndPromptUpdate(context, silent: true);
      });
    });
  }

  void _startAutoSyncTimer() {
    _autoSyncTimer?.cancel();
    _autoSyncTimer = Timer.periodic(
      const Duration(minutes: 2),
      (_) => _syncService.triggerBackgroundSync(refreshPlan: true),
    );
  }

  void _stopAutoSyncTimer() {
    _autoSyncTimer?.cancel();
    _autoSyncTimer = null;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _syncService.triggerBackgroundSync(refreshPlan: true);
      _startAutoSyncTimer();
      AppUpdateService().checkAndPromptUpdate(context, silent: true);
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive) {
      _stopAutoSyncTimer();
    }
  }

  @override
  void dispose() {
    _stopAutoSyncTimer();
    WidgetsBinding.instance.removeObserver(this);
    _orderCubit.close();
    _reportCubit.close();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return BlocBuilder<AuthCubit, AuthState>(
      builder: (context, state) {
        if (state is! AuthAuthenticated) {
          return const Scaffold(
            body: Center(child: CircularProgressIndicator()),
          );
        }

        final user = state.user;
        final isOwner = user.role == UserRole.owner;
        final isKasir = user.role == UserRole.kasir;
        final isKurir = user.role == UserRole.kurir;
        final isProduction = user.role == UserRole.cuci || user.role == UserRole.setrika;

        final navItems = <BottomNavigationBarItem>[];
        final screens = <Widget>[];

        if (isProduction) {
          // Cuci & Setrika: fokus lapor kerja harian & lihat rekap gaji komisi sendiri
          navItems.add(
            const BottomNavigationBarItem(
              icon: Icon(Icons.payments_outlined),
              activeIcon: Icon(Icons.payments),
              label: 'Komisi Saya',
            ),
          );
          screens.add(CommissionScreen(currentUser: user, showLogoutButton: true));
        } else if (isKurir) {
          // Kurir: Antrean Jemput + Komisi Saya
          navItems.addAll(const [
            BottomNavigationBarItem(
              icon: Icon(Icons.local_shipping_outlined),
              activeIcon: Icon(Icons.local_shipping),
              label: 'Jemput',
            ),
            BottomNavigationBarItem(
              icon: Icon(Icons.payments_outlined),
              activeIcon: Icon(Icons.payments),
              label: 'Komisi Saya',
            ),
          ]);
          screens.addAll([
            MultiBlocProvider(
              providers: [
                BlocProvider.value(value: _orderCubit),
                BlocProvider(create: (_) => CustomerCubit()..loadCustomers()),
                BlocProvider(create: (_) => ServiceCubit()..loadServices()),
              ],
              child: const PickupQueueScreen(showLogoutButton: true),
            ),
            CommissionScreen(currentUser: user, showLogoutButton: true),
          ]);
        } else {
          // Owner & Kasir: pertahankan akses eksisting
          navItems.addAll(const [
            BottomNavigationBarItem(
              icon: Icon(Icons.dashboard_outlined),
              activeIcon: Icon(Icons.dashboard),
              label: 'Dashboard',
            ),
            BottomNavigationBarItem(
              icon: Icon(Icons.receipt_long_outlined),
              activeIcon: Icon(Icons.receipt_long),
              label: 'Orders',
            ),
          ]);
          screens.addAll([
            BlocProvider.value(
              value: _orderCubit,
              child: const DashboardScreen(),
            ),
            BlocProvider.value(
              value: _orderCubit,
              child: const OrderListScreen(),
            ),
          ]);

          if (isKasir) {
            navItems.add(
              const BottomNavigationBarItem(
                icon: Icon(Icons.payments_outlined),
                activeIcon: Icon(Icons.payments),
                label: 'Komisi Saya',
              ),
            );
            screens.add(CommissionScreen(currentUser: user));
          }

          if (isOwner) {
            navItems.addAll(const [
              BottomNavigationBarItem(
                icon: Icon(Icons.analytics_outlined),
                activeIcon: Icon(Icons.analytics),
                label: 'Laporan',
              ),
              BottomNavigationBarItem(
                icon: Icon(Icons.settings_outlined),
                activeIcon: Icon(Icons.settings),
                label: 'Settings',
              ),
            ]);
            screens.addAll([
              BlocProvider.value(
                value: _reportCubit,
                child: const OwnerOnly(child: ReportScreen()),
              ),
              BlocProvider(
                create: (_) => UserCubit(),
                child: const OwnerOnly(child: SettingsScreen()),
              ),
            ]);
          }
        }

        // Ensure current index is valid
        if (_currentIndex >= screens.length) {
          _currentIndex = 0;
        }

        return Scaffold(
          body: IndexedStack(
            index: _currentIndex,
            children: screens,
          ),
          bottomNavigationBar: navItems.length > 1 ? _buildCustomBottomNav(navItems) : null,
        );
      },
    );
  }

  Widget _buildCustomBottomNav(List<BottomNavigationBarItem> navItems) {
    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.08),
            blurRadius: 10,
            offset: const Offset(0, -2),
          ),
        ],
      ),
      child: SafeArea(
        child: Container(
          height: 64,
          padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceAround,
            children: List.generate(navItems.length, (index) {
              final item = navItems[index];
              final isSelected = _currentIndex == index;

              return Expanded(
                child: GestureDetector(
                  onTap: () {
                    setState(() => _currentIndex = index);
                    // Laporan selalu dihitung ulang saat dibuka.
                    if (navItems[index].label == 'Laporan') _reportCubit.refresh();
                  },
                  behavior: HitTestBehavior.opaque,
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      IconTheme(
                        data: IconThemeData(
                          color: isSelected
                              ? AppThemeColors.primary
                              : AppThemeColors.textSecondary,
                          size: 24,
                        ),
                        child: isSelected ? item.activeIcon : item.icon,
                      ),
                      const SizedBox(height: 4),
                      Text(
                        item.label ?? '',
                        style: AppTypography.labelSmall.copyWith(
                          color: isSelected
                              ? AppThemeColors.primary
                              : AppThemeColors.textSecondary,
                          fontWeight:
                              isSelected ? FontWeight.w600 : FontWeight.normal,
                          fontSize: 11,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ),
                ),
              );
            }),
          ),
        ),
      ),
    );
  }
}
