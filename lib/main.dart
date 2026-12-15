import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:geolocator/geolocator.dart';
import 'package:flutter/services.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:get/get.dart';
import 'package:sarvam/view/auth/splash_screen.dart';
import 'package:flutter_background_service/flutter_background_service.dart';
import 'package:sarvam/controller/auth_controller.dart';
import 'package:sarvam/services/device_identity.dart';
import 'package:sarvam/services/face_recognition_engine.dart';
import 'package:sarvam/services/app_permission_service.dart';
import 'package:sarvam/view/shared/tracking_setup_bar.dart';
import 'package:sarvam/services/tracking_service.dart';
import 'package:sarvam/services/tracking_watchdog.dart';
import 'package:sarvam/services/loan_advance_config.dart';
import 'package:sarvam/services/brand_theme_service.dart';
import 'package:sarvam/theme/brand_theme.dart';

import 'package:sarvam/constant/api.dart';
import 'package:shared_preferences/shared_preferences.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // Load tenant URL before app startup
  final prefs = await SharedPreferences.getInstance();
  final savedUrl = prefs.getString('selected_company_url');
  if (savedUrl != null && savedUrl.isNotEmpty) {
    Api.setBaseUrl(savedUrl);
  }

  // The background tracking service sends this id with its uploads. Read here
  // so an updated app has it without signing in again.
  await DeviceIdentity.refresh();

  // Lock mobile app strictly to Portrait Up mode (disable screen rotation)
  SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);

  // Warm up the on-device face model so the auth screens know up front whether
  // verification is available (fails closed when the asset is missing).
  unawaited(
    FaceRecognitionEngine.instance.initialize().catchError((
      Object error,
      StackTrace stackTrace,
    ) {
      debugPrint(
        'Face recognition initialization failed: $error\\n$stackTrace',
      );
    }),
  );

  // Registers the Live Tracking background service definition. Does not
  // start it or request any permission — reconcilePunchPrefs() decides that
  // once it knows whether the user is actually punched in.
  unawaited(
    TrackingService.init().catchError((Object error, StackTrace stackTrace) {
      debugPrint('Live tracking initialization failed: $error\n$stackTrace');
    }),
  );

  // One phone per account: sign out as soon as the tracking service reports
  // this phone was removed, or on returning to the app.
  FlutterBackgroundService()
      .on('deviceRemoved')
      .listen((_) => unawaited(AuthController.signOutIfPhoneRemoved()));
  AppLifecycleListener( // lives as long as the app
    onResume: () {
      unawaited(AuthController.signOutIfPhoneRemoved());
      // Every return to the app (also from Settings): re-check "Allow all
      // the time" and battery optimisation.
      unawaited(AppPermissionService.remindIfSignedIn());
    },
  );
  // Inside the app too: location switched off from the quick settings shows at
  // once, anything else within 15 seconds.
  if (defaultTargetPlatform == TargetPlatform.android) {
    Geolocator.getServiceStatusStream().listen(
      (_) => unawaited(AppPermissionService.refreshStatus()),
      onError: (_) {},
    );
    Timer.periodic(const Duration(seconds: 15), (_) {
      if (WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) {
        unawaited(AppPermissionService.refreshStatus());
      }
    });
  }

  // Registers the watchdog task that restarts Live Tracking if the phone kills
  // its background service while the employee is still punched in.
  unawaited(
    TrackingWatchdog.init().catchError((Object error, StackTrace stackTrace) {
      debugPrint('Tracking watchdog initialization failed: $error\n$stackTrace');
    }),
  );

  // Admin's project-wide Loan Advance switch — cached value first, then the
  // server. Screens that show Loan Advance also refresh it on open.
  unawaited(LoanAdvanceConfig.init());

  // Register brand theme service — applies cached theme immediately, then
  // fetches in background. Never delays startup.
  await Get.putAsync(() => BrandThemeService().init());

  runApp(const MyApp());
}

class MyApp extends StatefulWidget {
  const MyApp({super.key});

  @override
  State<MyApp> createState() => _MyAppState();
}

class _MyAppState extends State<MyApp> with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      BrandThemeService.to.onAppResume();
    }
  }

  @override
  Widget build(BuildContext context) {
    return ScreenUtilInit(
      designSize: const Size(390, 844),
      minTextAdapt: true,
      splitScreenMode: true,
      builder: (context, child) {
        return Obx(() {
          final brandTheme = BrandThemeService.to.theme.value;
          return GetMaterialApp(
            title: 'Sarvam',
            debugShowCheckedModeBanner: false,
            theme: themeFrom(brandTheme),
            // Location / battery setup problems show as a bar on every screen.
            builder: (context, widget) => TrackingSetupBar(child: widget!),
            home: const SplashScreen(),
          );
        });
      },
    );
  }
}
