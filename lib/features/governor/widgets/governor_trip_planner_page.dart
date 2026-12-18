import 'package:atmos_trs_system/widgets/office_events_board.dart';
import 'package:flutter/material.dart';
import 'package:trip_plan/admin_dashboard_screen.dart';
import 'package:trip_plan/admin_matrix_fares_tab.dart';

/// One Trip Planner tool. The sidebar chooses which page is visible.
enum GovernorTripPlannerSection { featured, events, fares }

class GovernorTripPlannerPage extends StatelessWidget {
  const GovernorTripPlannerPage({super.key, required this.section});

  final GovernorTripPlannerSection section;

  @override
  Widget build(BuildContext context) {
    return switch (section) {
      GovernorTripPlannerSection.featured =>
        const AdminFeaturedSpotsTab(onChanged: _noop),
      GovernorTripPlannerSection.events => const OfficeEventsBoard(),
      GovernorTripPlannerSection.fares => const AdminMatrixFaresTab(),
    };
  }
}

void _noop() {}
