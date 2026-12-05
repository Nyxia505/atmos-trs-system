import 'dart:async' show unawaited;

import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart' show kIsWeb, debugPrint;
import 'package:flutter/material.dart';
import 'package:atmos_trs_system/services/fcm_background_handler.dart';
import 'package:atmos_trs_system/config/atmos_font_preloader.dart';
import 'package:atmos_trs_system/config/app_theme.dart';
import 'package:atmos_trs_system/config/app_theme_controller.dart';
import 'package:atmos_trs_system/utils/logo_utils.dart';
import 'package:atmos_trs_system/widgets/onboarding_hero_video.dart';
import 'package:atmos_trs_system/screens/landing_page.dart';
import 'package:atmos_trs_system/screens/login_screen.dart';
import 'package:atmos_trs_system/screens/forgot_password_screen.dart';
import 'package:atmos_trs_system/screens/signup_screen.dart';
import 'package:atmos_trs_system/screens/signup_account_type_screen.dart';
import 'package:atmos_trs_system/screens/establishment_signup_screen.dart';
import 'package:atmos_trs_system/screens/establishment_dashboard_screen.dart';
import 'package:atmos_trs_system/screens/establishment_pending_approval_screen.dart';
import 'package:atmos_trs_system/screens/governor_dashboard.dart';
import 'package:atmos_trs_system/screens/tourism_dashboard.dart';
import 'package:atmos_trs_system/screens/provincial_tourism_dashboard.dart';
import 'package:atmos_trs_system/screens/verify_otp_screen.dart';
import 'package:atmos_trs_system/features/navigation/main_shell.dart';
import 'package:atmos_trs_system/screens/municipality_map_and_spots_screen.dart';
import 'package:atmos_trs_system/firebase_options.dart';
import 'package:atmos_trs_system/utils/firebase_client_blocked_message.dart';
import 'package:atmos_trs_system/navigation/auth_navigation.dart';
import 'package:atmos_trs_system/navigation/root_navigator.dart';
import 'package:atmos_trs_system/navigation/tripplan_entry_screen.dart';
import 'package:atmos_trs_system/widgets/save_spot_notice.dart';
import 'package:atmos_trs_system/services/password_reset_service.dart';
import 'package:atmos_trs_system/services/push_notification_service.dart';
import 'package:atmos_trs_system/services/qr_launch_bootstrap.dart';
import 'package:atmos_trs_system/services/camera_qr_deep_link_service.dart';
import 'package:atmos_trs_system/services/startup_route_resolver.dart';
import 'package:atmos_trs_system/screens/qr_scan_welcome_screen.dart';
import 'package:atmos_trs_system/screens/qr_entry_gate_screen.dart';
import 'package:atmos_trs_system/screens/qr_pending_resume_screen.dart';
import 'package:atmos_trs_system/screens/qr_tourist_basic_signup_screen.dart';
import 'package:atmos_trs_system/navigation/guest_startup_routes.dart';
import 'package:atmos_trs_system/navigation/post_registration_qr_navigation.dart';
import 'package:atmos_trs_system/screens/mobile_onboarding_screen.dart';
import 'package:trip_plan/widgets/optaca_flutter_error_shell.dart';
import 'package:atmos_trs_system/screens/splash_screen.dart';
import 'package:atmos_trs_system/screens/welcome_screen.dart';

export 'package:atmos_trs_system/navigation/root_navigator.dart' show rootNavigatorKey;

/// Web launches from a Firebase reset email open straight on the reset form.
const String _passwordResetRoute = '/forgot-password';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  installVisibleFlutterErrorHandlers();

  // Chrome / web must use the Web app from Firebase (appId contains ":web:").
  // Do not rely on a single generic switch for web — forces correct SDK options.
  final FirebaseOptions firebaseOptions = kIsWeb
      ? DefaultFirebaseOptions.web
      : DefaultFirebaseOptions.currentPlatform;

  if (kIsWeb) {
    assert(
      firebaseOptions.appId.contains(':web:'),
      'firebase_options.dart: Web FirebaseOptions.appId must include ":web:". '
      'Run: dart pub global activate flutterfire_cli && flutterfire configure',
    );
  }

  try {
    if (Firebase.apps.isEmpty) {
      await Firebase.initializeApp(options: firebaseOptions);
    }
    if (kIsWeb) {
      try {
        await FirebaseAuth.instance.setPersistence(Persistence.LOCAL);
      } catch (e) {
        debugPrint('Auth persistence (web) not applied: $e');
      }
      debugPrint(
        'Firebase initialized (Web): projectId=${firebaseOptions.projectId} '
        'appId=${firebaseOptions.appId} authDomain=${firebaseOptions.authDomain}',
      );
    }
    if (!kIsWeb) {
      FirebaseMessaging.onBackgroundMessage(firebaseMessagingBackgroundHandler);
    }
  } catch (e, st) {
    debugPrint('Firebase initialization error: $e\n$st');
    if (kIsWeb) {
      debugPrint(
        'If you see Auth errors about "android-client-application" on Web: '
        'Google Cloud Console → APIs & Services → Credentials → open the API key '
        'used above → Application restrictions must NOT be "Android apps only" '
        'for browser requests. Use "HTTP referrers" (localhost / 127.0.0.1) or '
        '"None" for local dev. Also confirm firebase_options.dart matches '
        'Firebase Console → Project settings → Your apps → Web app.',
      );
    } else {
      debugPrint(
        'If Android Auth says "client application … blocked": add SHA-1 in '
        'Firebase → Project settings → Android (com.atmos.trs), then match API key '
        'restrictions in Google Cloud → Credentials. ',
      );
      debugPrintFirebaseClientBlockedHint();
    }
  }

  // Native deep links even if Firebase init partially failed.
  if (!kIsWeb) {
    try {
      await CameraQrDeepLinkService.start();
    } catch (e, st) {
      debugPrint('Camera QR deep link start failed: $e\n$st');
    }
  } else {
    try {
      await QrLaunchBootstrap.applyPendingFromLaunchUrl();
    } catch (e, st) {
      debugPrint('QR launch bootstrap failed: $e\n$st');
    }
  }

  final resetLaunch =
      PasswordResetService.emailResetOobCodeFromLaunchUrl() != null;

  late final String initialRoute;
  if (resetLaunch) {
    await AppThemeController.instance.load();
    await Future.wait<void>([
      preloadAtmosBrandFonts(),
      preloadAtmosBrandLogo(),
    ]);
    initialRoute = _passwordResetRoute;
  } else if (kIsWeb) {
    await AppThemeController.instance.load();
    await Future.wait<void>([
      preloadAtmosBrandFonts(),
      preloadAtmosBrandLogo(),
    ]);
    initialRoute = await StartupRouteResolver.resolveQuickInitialRoute();
  } else {
    // Warm brand fonts/logo during splash; splash awaits before navigating away.
    unawaited(preloadAtmosBrandFonts());
    unawaited(preloadAtmosBrandLogo());
    initialRoute = GuestStartupRoutes.splash;
  }

  runApp(MyApp(initialRoute: initialRoute));
}

class MyApp extends StatefulWidget {
  const MyApp({super.key, required this.initialRoute});

  final String initialRoute;

  @override
  State<MyApp> createState() => _MyAppState();
}

class _MyAppState extends State<MyApp> {
  final OnboardingHeroVideoData _onboardingHeroVideo =
      OnboardingHeroVideoData();

  @override
  void initState() {
    super.initState();
    if (!kIsWeb) {
      // Register device for announcement pop-ups for all logged-in roles.
      unawaited(registerTouristPushNotifications());
    }
    if (widget.initialRoute == _passwordResetRoute ||
        widget.initialRoute == GuestStartupRoutes.splash) {
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(
        StartupRouteResolver.refineAndNavigateIfNeeded(
          widget.initialRoute,
          navigatorKey: rootNavigatorKey,
        ),
      );
    });
  }

  @override
  void dispose() {
    _onboardingHeroVideo.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: AppThemeController.instance,
      builder: (context, _) {
        return OnboardingHeroVideo(
          notifier: _onboardingHeroVideo,
          child: MaterialApp(
            navigatorKey: rootNavigatorKey,
            navigatorObservers: [SaveSpotNoticeNavigatorObserver()],
            title: 'ATMOS-TRS',
            theme: AppTheme.asensoTheme,
            darkTheme: AppTheme.asensoDarkTheme,
            themeMode: AppThemeController.instance.isDarkMode
                ? ThemeMode.dark
                : ThemeMode.light,
            debugShowCheckedModeBanner: false,
            initialRoute: widget.initialRoute,
            builder: (context, child) {
              final loadingBg = Theme.of(context).scaffoldBackgroundColor;
              return child ??
                  ColoredBox(
                    color: loadingBg,
                    child: const Center(child: CircularProgressIndicator()),
                  );
            },
            routes: {
          '/': (context) => kIsWeb
              ? const LandingPage()
              : const WelcomeScreen(),
          '/splash': (context) => const SplashScreen(),
          '/welcome': (context) => const WelcomeScreen(),
          // Website landing is web-only; the installed app opens Welcome.
          '/landing': (context) =>
              kIsWeb ? const LandingPage() : const WelcomeScreen(),
          '/qr-welcome': (context) => const QrScanWelcomeScreen(),
          '/qr-entry': (context) => const QrEntryGateScreen(),
          // Phone-camera QR opens `/checkin?…` in the browser when the app is
          // not installed. Hosting rewrites to index.html; map the path so a
          // path-based router still lands on the Log In / Create Account gate.
          '/checkin': (context) => const QrEntryGateScreen(),
          '/qr-resume': (context) => const QrPendingResumeScreen(),
          '/tourist-qr-success': (context) => const TouristQrSuccessScreen(),
          '/mobile-onboarding': (context) => const MobileOnboardingScreen(),
          '/verify-otp': (context) => const VerifyOtpScreen(),
          '/establishment-dashboard': (context) =>
              const EstablishmentDashboardScreen(),
          '/establishment-pending-approval': (context) =>
              const EstablishmentPendingApprovalScreen(),
          '/dashboard': (context) {
            final args = ModalRoute.of(context)?.settings.arguments;
            final mapArgs = args is Map ? args : null;
            final initialIndex = mapArgs?['initialIndex'];
            return MainShell(
              initialIndex: initialIndex is int ? initialIndex : 0,
            );
          },
          '/municipality-map': (context) {
            final args =
                ModalRoute.of(context)?.settings.arguments
                    as Map<String, dynamic>?;
            final name = args?['municipalityIdOrName'] as String? ?? '';
            return MunicipalityMapAndSpotsScreen(municipalityIdOrName: name);
          },
          '/governor-dashboard': (context) => const GovernorDashboard(),
          '/lgu-dashboard': (context) => const LguDashboard(),
          '/tourism-dashboard': (context) => const LguDashboard(),
          '/provincial-tourism-dashboard': (context) =>
              const ProvincialTourismDashboard(),
          /// OPTACA / catalog-admin Trip Planner portal (survives browser refresh).
          '/trip-planner-admin': (context) =>
              const TripPlanEntryScreen(adminDashboard: true),
            },
            onGenerateRoute: (settings) {
              final WidgetBuilder? builder = switch (settings.name) {
                '/login' => (_) => const LoginScreen(),
                '/forgot-password' => (_) => ForgotPasswordScreen(
                      initialEmail: settings.arguments as String?,
                    ),
                '/signup' => (_) => const SignupAccountTypeScreen(),
                '/signup-tourist' => (_) => const SignupScreen(),
                '/signup-tourist-qr' => (_) =>
                    const QrTouristBasicSignupScreen(),
                '/signup-lgu' ||
                '/signup-lgu-info' =>
                  (_) => const LguSignupInfoScreen(),
                '/signup-establishment' => (_) =>
                    const EstablishmentSignupScreen(),
                _ => null,
              };
              if (builder == null) return null;
              return authFadeRoute<dynamic>(
                name: settings.name!,
                arguments: settings.arguments,
                builder: builder,
              );
            },
          ),
        );
      },
    );
  }
}
