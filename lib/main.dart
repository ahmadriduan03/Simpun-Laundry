import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter_laundry_offline_app/core/theme/app_theme.dart';
import 'package:flutter_laundry_offline_app/core/utils/date_formatter.dart';
import 'package:flutter_laundry_offline_app/data/database/database_helper.dart';
import 'package:flutter_laundry_offline_app/data/database/demo_data.dart';
import 'package:flutter_laundry_offline_app/logic/cubits/auth/auth_cubit.dart';
import 'package:flutter_laundry_offline_app/logic/cubits/auth/auth_state.dart';
import 'package:flutter_laundry_offline_app/presentation/screens/auth/login_screen.dart';
import 'package:flutter_laundry_offline_app/presentation/screens/main_screen.dart';
import 'package:flutter_laundry_offline_app/presentation/screens/onboarding/onboarding_screen.dart';
import 'package:flutter_laundry_offline_app/presentation/screens/onboarding/store_key_onboarding_screen.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // Set status bar style
  SystemChrome.setSystemUIOverlayStyle(
    const SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: Brightness.light,
    ),
  );

  // Initialize all at once
  final results = await Future.wait([
    SharedPreferences.getInstance(),
    DateFormatter.initialize(),
    DatabaseHelper.instance.database,
  ]);

  // Data contoh hanya bila dibangun dengan --dart-define=DEMO_DATA=true
  try {
    await DemoData.seedIfEmpty();
  } catch (_) {}

  final prefs = results[0] as SharedPreferences;
  final showOnboarding = !(prefs.getBool('onboarding_complete') ?? false);
  final showStoreKeyOnboarding = !(prefs.getBool(StoreKeyOnboardingScreen.prefKeyDone) ?? false);

  runApp(MyApp(
    showOnboarding: showOnboarding,
    showStoreKeyOnboarding: showStoreKeyOnboarding,
  ));
}

class MyApp extends StatelessWidget {
  final bool showOnboarding;
  final bool showStoreKeyOnboarding;

  const MyApp({
    super.key,
    required this.showOnboarding,
    required this.showStoreKeyOnboarding,
  });

  @override
  Widget build(BuildContext context) {
    return MultiBlocProvider(
      providers: [BlocProvider(create: (_) => AuthCubit()..checkAuthStatus())],
      child: MaterialApp(
        title: 'Simpun',
        debugShowCheckedModeBanner: false,
        theme: AppTheme.lightTheme,
        home: AuthWrapper(
          showOnboarding: showOnboarding,
          showStoreKeyOnboarding: showStoreKeyOnboarding,
        ),
      ),
    );
  }
}

/// Wrapper widget that handles auth state changes
class AuthWrapper extends StatefulWidget {
  final bool showOnboarding;
  final bool showStoreKeyOnboarding;

  const AuthWrapper({
    super.key,
    required this.showOnboarding,
    required this.showStoreKeyOnboarding,
  });

  @override
  State<AuthWrapper> createState() => _AuthWrapperState();
}

class _AuthWrapperState extends State<AuthWrapper> {
  late bool _showOnboarding;
  late bool _showStoreKeyOnboarding;

  @override
  void initState() {
    super.initState();
    _showOnboarding = widget.showOnboarding;
    _showStoreKeyOnboarding = widget.showStoreKeyOnboarding;
  }

  void _onOnboardingComplete() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('onboarding_complete', true);
    setState(() {
      _showOnboarding = false;
    });
  }

  void _onStoreKeyOnboardingComplete() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(StoreKeyOnboardingScreen.prefKeyDone, true);
    if (!mounted) return;
    setState(() {
      _showStoreKeyOnboarding = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    if (_showOnboarding) {
      return OnboardingScreen(onComplete: _onOnboardingComplete);
    }

    return BlocBuilder<AuthCubit, AuthState>(
      builder: (context, state) {
        // Show splash screen while checking auth status
        if (state is AuthInitial || state is AuthLoading) {
          return Scaffold(
            backgroundColor: AppThemeColors.primarySurface,
            body: SizedBox.expand(
              child: Image.asset(
                'assets/images/splash_screen.png',
                fit: BoxFit.cover,
              ),
            ),
          );
        }

        // Show Store Key onboarding once after first login, then MainScreen
        if (state is AuthAuthenticated) {
          if (_showStoreKeyOnboarding) {
            return StoreKeyOnboardingScreen(
              onComplete: _onStoreKeyOnboardingComplete,
            );
          }
          return const MainScreen();
        }

        // Show login screen if not authenticated
        return const LoginScreen();
      },
    );
  }
}
