import 'package:flutter/material.dart';
import 'core/theme.dart';
import 'screens/home_screen.dart';
import 'screens/login_screen.dart';
import 'screens/profile_edit_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:frontend/services/notification_service.dart';
import 'package:frontend/core/api_constants.dart';
import 'package:frontend/services/sync_service.dart';

final ValueNotifier<ThemeMode> themeNotifier = ValueNotifier(ThemeMode.system);

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await Firebase.initializeApp();
  await NotificationService().init();
  await ApiConstants.init();
  final prefs = await SharedPreferences.getInstance();
  final isLoggedIn = prefs.getBool('is_logged_in') ?? false;
  final isOnboarded = prefs.getBool('is_onboarded') ?? false;
  SyncService.startAutoSync();
  if (isLoggedIn) {
    // Non-blocking initial cloud sync on app launch
    SyncService.syncAll();
  }
  runApp(CareSenseApp(isLoggedIn: isLoggedIn, isOnboarded: isOnboarded));
}

class CareSenseApp extends StatelessWidget {
  final bool isLoggedIn;
  final bool isOnboarded;
  const CareSenseApp({super.key, required this.isLoggedIn, required this.isOnboarded});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<ThemeMode>(
      valueListenable: themeNotifier,
      builder: (_, ThemeMode currentMode, __) {
        return MaterialApp(
          title: 'CareSense',
          theme: AppTheme.lightTheme,
          darkTheme: AppTheme.darkTheme,
          themeMode: currentMode,
          debugShowCheckedModeBanner: false,
          home: isLoggedIn 
              ? (isOnboarded ? const HomeScreen() : ProfileEditScreen(onSaved: () {}, isFromLogin: true)) 
              : const LoginScreen(),
        );
      },
    );
  }
}