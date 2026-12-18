import 'package:flutter/material.dart';

/// Hooks used when Trip Planner is opened from ATMOS TRS (shared Firebase Auth).
class TripPlanHostBridge {
  TripPlanHostBridge._();

  /// True while the planner dashboard is hosted inside the ATMOS navigator.
  static bool embeddedInAtmos = false;

  /// Clears the ATMOS session after Firebase sign-out (same account, both modules).
  static Future<void> Function()? onSignedOut;

  /// ATMOS login screen (same branding). Used instead of Trip Planner's own login.
  static void Function(BuildContext context)? openSharedLogin;

  /// ATMOS tourist signup. Used instead of Trip Planner's own registration form.
  static void Function(BuildContext context)? openSharedSignup;

  /// Leaves Trip Planner for the ATMOS post-logout route.
  static void Function(BuildContext context)? leaveToHost;

  /// Opens the matching ATMOS TRS staff module (OPTACA provincial, LGU, or
  /// Governor) while keeping the same Firebase session.
  static Future<void> Function(BuildContext context)? openAtmosStaffModule;

  /// Governor Debug data hub (charts, seed, full purge) hosted by ATMOS TRS.
  static void Function(BuildContext context)? openDebugDataHub;

  /// OPTACA / staff VR preview using ATMOS [openVrForTouristSpot] (read-only).
  static Future<void> Function(
    BuildContext context, {
    required String spotId,
    required String spotName,
    String? vrLink,
    String? imageUrl,
  })? openVrPreview;

  /// Merge Firestore spots with ATMOS known Clear Pano VR destinations.
  static List<Map<String, dynamic>> Function(
    List<Map<String, dynamic>> spots,
  )? mergeKnownVrDestinations;

  /// OPTACA Alerts & Quality panel (live Firestore audit) from ATMOS host.
  static WidgetBuilder? alertsQualityPanel;

  /// OPTACA LGU & User Account Management panel from ATMOS host.
  static WidgetBuilder? lguAccountManagementPanel;

  /// OPTACA establishment inbox: approve or reject a registration so the
  /// establishment can open its dashboard.
  static WidgetBuilder? establishmentReviewPanel;

  /// Registrations still waiting for OPTACA approval. The admin sidebar
  /// shows this beside Establishments.
  static final ValueNotifier<int> pendingEstablishmentApprovals =
      ValueNotifier<int>(0);

  /// Governor and OPTACA events: LGU / Governor / OPTACA posts plus the
  /// LGU calendar. Hosted by ATMOS so both dashboards share one screen.
  static WidgetBuilder? eventsPostsPage;

  /// Official DOT Excel/PDF forms panel from ATMOS host.
  static WidgetBuilder? officialDotReports;

  /// Opens the Matrix Fares tab from Official DOT forms → Fill forms for.
  static VoidCallback? openMatrixFaresTab;

  /// True while ATMOS has already authorized this user as a catalog admin
  /// (avoids Access Denied flash before Trip Planner `users` cache loads).
  static bool Function()? isHostCatalogAdmin;
}
