// coverage:ignore-file
/// Daily limits: today's shutdown time and gaming budget, published by the PC
/// to Firebase, plus requests for the PC to refresh or declare a rest day.
library;

import 'dart:async';

import 'package:daily_limits/screens/home_screen.dart';
import 'package:daily_limits/services/background.dart';
import 'package:daily_limits/services/cache_backup.dart';
import 'package:daily_limits/services/notifier.dart';
import 'package:daily_limits/services/sync_login_restore.dart';
import 'package:design_system/design_system.dart';
import 'package:material_ui/material_ui.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await initNotifications();
  await registerBackgroundRefresh();
  runApp(const DailyLimitsApp());
  // After the first frame so the permission dialog does not block startup.
  unawaited(_askPermissions());
}

/// All-files access first: the sync login restore asks for it (once per
/// install) and re-reads the mirror on grant, and the backup prompt shares the
/// same marker so it never asks twice. Then notifications.
Future<void> _askPermissions() async {
  await restoreSyncLogin();
  await askBackupPermissionOnFirstLaunch();
  await requestNotificationPermission();
}

/// Root widget.
class DailyLimitsApp extends StatelessWidget {
  /// Creates the app.
  const new({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Daily limits',
    theme: buildLightTheme(),
    darkTheme: buildDarkTheme(),
    home: const HomeScreen(),
  );
}
