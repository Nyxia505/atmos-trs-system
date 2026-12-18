import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';

import '../algorithms/day_itinerary_planner.dart';
import '../algorithms/interest_matching.dart';
import '../algorithms/nearest_neighbor_itinerary.dart';
import '../data.dart';
import '../municipal_road_distances.dart';
import '../municipality_bus_terminals.dart';
import '../municipality_coordinates.dart';
import '../road_route_service.dart';
import '../services/live_location_tracker.dart';
import '../services/road_travel_service.dart';
import '../services/saved_trip_store.dart';
import '../services/spot_interaction_history.dart';
import '../trip_planner_utils.dart';
import '../trip_preferences_store.dart';
import 'day_timeline_schedule.dart';
import 'nearby_stay.dart';
import 'tourist_travel_estimates.dart';
import 'trip_schedule_notifier.dart';

enum TripWizardStep {
  tripInfo,
  itinerary,
  review,
}

/// A point in the itinerary: [place] is a municipality name or spot location
/// (for road-table distances), [point] its coordinates, [label] what to show.
typedef TripPlace = ({String place, LatLng? point, String label});

/// Suggested spot near the user's start→end route.
class RouteSpotSuggestion {
  final TouristSpot spot;
  final double distanceFromRouteKm;
  final Municipality? municipality;

  const RouteSpotSuggestion({
    required this.spot,
    required this.distanceFromRouteKm,
    this.municipality,
  });
}

/// Result of evaluating where a newly added spot should go.
class SpotInsertionPlan {
  final int dayIndex;
  /// Index among non-hotel attractions (0 = first stop of the day).
  final int insertIndex;
  final double detourKm;
  final bool exceedsEndingTarget;
  final String summary;
  final String? beforeSpotName;
  final String? afterSpotName;

  const SpotInsertionPlan({
    required this.dayIndex,
    required this.insertIndex,
    required this.detourKm,
    required this.exceedsEndingTarget,
    required this.summary,
    this.beforeSpotName,
    this.afterSpotName,
  });

  int get positionOneBased => insertIndex + 1;
}

/// Live overtime vs the planned day-end target (typically 5:00 PM).
class DayEndOvertimeSnapshot {
  final int dayIndex;
  final int plannedEndMinutes;
  final int currentMinutes;
  final int exceededMinutes;
  final int remainingDestinations;
  final int updatedEndingMinutes;
  final bool clockPastTarget;
  final bool schedulePastTarget;

  const DayEndOvertimeSnapshot({
    required this.dayIndex,
    required this.plannedEndMinutes,
    required this.currentMinutes,
    required this.exceededMinutes,
    required this.remainingDestinations,
    required this.updatedEndingMinutes,
    required this.clockPastTarget,
    required this.schedulePastTarget,
  });

  String get plannedEndingLabel =>
      TripWizardController._fmtMinutesClock(plannedEndMinutes);
  String get currentTimeLabel =>
      TripWizardController._fmtMinutesClock(currentMinutes);
  String get updatedEndingLabel =>
      TripWizardController._fmtMinutesClock(updatedEndingMinutes);
  String get exceededLabel {
    final h = exceededMinutes ~/ 60;
    final m = exceededMinutes % 60;
    if (h <= 0) return '$m min';
    if (m == 0) return '$h hr';
    return '$h hr $m min';
  }
}


/// A corridor stop the planner can still fit — waiting for tourist confirmation.
class PendingDestinationSuggestion {
  final int dayIndex;
  final TouristSpot spot;
  final double? distanceKm;
  final int? travelMinutes;
  final int visitMinutes;

  const PendingDestinationSuggestion({
    required this.dayIndex,
    required this.spot,
    this.distanceKm,
    this.travelMinutes,
    required this.visitMinutes,
  });
}

/// Guided trip-planning state. Itinerary is created only after Review → Generate.
class TripWizardController extends ChangeNotifier {
  TripWizardStep step = TripWizardStep.tripInfo;

  Municipality? start;
  Municipality? end;
  DateTime? arrivalDate;
  DateTime? departureDate;
  int? explicitDayCount;
  double budgetPhp = 5000;
  int travelers = 1;
  String transportMode = 'Public Transport';
  final Set<String> interests = {};

  List<Municipality> municipalitiesOnRoute = [];
  List<LatLng> routePoints = [];

  /// Start → end road route (towns in driving order, polyline, km, minutes).
  RoadRoute? roadRoute;
  double? get routeDistanceKm => roadRoute?.distanceKm;
  int? get routeDrivingMinutes => roadRoute?.drivingMinutes;
  List<RouteSpotSuggestion> routeSuggestions = [];
  final List<TouristSpot> selectedSpots = [];

  bool loadingRoute = false;
  String? routeError;
  /// When false, only interest-matched along-route spots appear in lists.
  /// Default false so unselected categories are not shown as recommendations.
  bool showAllNearby = false;

  /// Max km from the road polyline for a spot to count as “along the route”.
  static double maxDistanceFromRouteKm = 22;
  String? categoryFilter;
  String spotSearch = '';

  /// Insight from CBF → Weighted Scoring → Greedy day plan.
  String? algorithmInsight;
  bool loadingDayPlan = false;

  /// When false, the "Where to Stay Tonight?" block is hidden for every day.
  bool showNearbyStays = true;

  /// When false (default), only the chosen / closest stay is shown; user can expand.
  bool showAllNearbyStays = false;

  /// Soft closest-stay hint after Suggest plan (never wipes a user choice).
  final Map<int, NearbyStay> suggestedStayByDay = {};

  /// User-picked lodging per day. Persists until the user clears it.
  final Map<int, NearbyStay> chosenStayByDay = {};

  /// Days whose chosen overnight stay is confirmed as the *next* day's start.
  /// Key = overnight day index (Day 1 stay → Day 2 start when 0 is confirmed).
  final Set<int> overnightStartConfirmedDays = {};

  /// Frozen origin captured when the tourist begins a day (GPS or stay).
  /// Live GPS updates do not overwrite this — they only drive routing/ETA.
  final Map<int, ({LatLng point, String place, String label})>
      capturedDayStartByDay = {};

  /// Day currently being traveled (-1 = none). Live GPS recalcs apply here.
  int activeTravelDayIndex = -1;

  /// True when live GPS is meaningfully off the planned day polyline.
  bool routeDeviationActive = false;

  /// User-visible notice after a significant live schedule shift (nullable).
  String? liveScheduleNotice;

  /// Days where the tourist chose Continue after the 5:00 PM target warning.
  final Set<int> dayEndOvertimeContinueDays = {};

  /// Days where the tourist chose End Trip after the 5:00 PM target warning.
  final Set<int> dayEndOvertimeEndedDays = {};

  /// Attraction names skipped when End Trip was chosen (kept for records).
  final Map<int, List<String>> skippedSpotsByDay = {};

  /// Last estimated ending minute used for a non-interruptive overtime update.
  int? _lastOvertimeUpdateEndMin;

  /// Per-day road routing estimates (ORS/OSRM/Google). Indexed by day.
  final Map<int, TouristRouteEstimate> _roadEstimatesByDay = {};
  bool loadingRoadTravel = false;
  String? roadTravelError;
  int _roadTravelRequestId = 0;
  bool _liveRecalcInFlight = false;
  int? _lastNotifiedScheduleEndMin;

  /// Inclusive calendar days. Aug 27–30 → 4 days (27, 28, 29, 30).
  int get tripDays {
    if (arrivalDate != null && departureDate != null) {
      final d = departureDate!.difference(arrivalDate!).inDays + 1;
      return d < 1 ? 1 : d;
    }
    if (explicitDayCount != null && explicitDayCount! > 0) {
      return explicitDayCount!;
    }
    return 1;
  }

  /// Nights between inclusive dates. Aug 27–30 → 3 nights.
  int get nights {
    if (arrivalDate != null && departureDate != null) {
      final n = departureDate!.difference(arrivalDate!).inDays;
      return n < 0 ? 0 : n;
    }
    if (explicitDayCount != null && explicitDayCount! > 0) {
      return (explicitDayCount! - 1).clamp(0, 365);
    }
    return 0;
  }

  /// Keep [explicitDayCount] aligned with inclusive arrival→departure.
  void syncDayCountFromDates() {
    if (arrivalDate == null || departureDate == null) return;
    final d = departureDate!.difference(arrivalDate!).inDays + 1;
    explicitDayCount = d < 1 ? 1 : d;
    _userDayCount = explicitDayCount!;
    _syncAssignmentsToSelectedDays();
  }

  bool get needsAccommodation => nights >= 1;

  /// True when start and end are the same municipality (local loop trip).
  bool get isLocalMunicipalityTrip {
    final s = start;
    final e = end;
    if (s == null || e == null) return false;
    return s.name.trim().toLowerCase() == e.name.trim().toLowerCase();
  }

  bool get canContinueFromTripInfo {
    if (start == null || end == null) return false;
    if (arrivalDate == null) return false;
    if (departureDate == null && (explicitDayCount == null || explicitDayCount! < 1)) {
      return false;
    }
    if (travelers < 1) return false;
    if (interests.isEmpty) return false;
    if (routeOptions.isNotEmpty && routeDirection == null) return false;
    return true;
  }

  String? tripInfoValidationError() {
    if (start == null) return 'Choose a starting point.';
    if (end == null) return 'Choose an endpoint / final destination.';
    if (arrivalDate == null) return 'Choose your travel / arrival date.';
    if (departureDate == null &&
        (explicitDayCount == null || explicitDayCount! < 1)) {
      return 'Set an end date or number of days.';
    }
    if (travelers < 1) return 'Enter at least 1 traveler.';
    if (interests.isEmpty) return 'Select at least one interest / category.';
    if (routeOptions.isNotEmpty && routeDirection == null) {
      return 'Select Coastal or Highland route.';
    }
    return null;
  }

  void setStart(Municipality? m) {
    start = m;
    routeDirection = null;
    notifyListeners();
  }

  void setEnd(Municipality? m) {
    end = m;
    routeDirection = null;
    notifyListeners();
  }

  /// Coastal / highland choices for the current start → end (empty when only one
  /// way makes sense).
  List<RoadRouteOption> get routeOptions {
    final s = start;
    final e = end;
    if (s == null || e == null || s.name == e.name) return const [];
    return roadRouteOptionsBetween(s, e);
  }

  /// Direction picked by the user; null = shortest road.
  RoadRouteDirection? routeDirection;

  /// [routeDirection] when it is one of [routeOptions], else the shortest
  /// road (null).
  RoadRouteDirection? get effectiveRouteDirection {
    final d = routeDirection;
    if (d == null) return null;
    return routeOptions.any((o) => o.direction == d) ? d : null;
  }

  /// The option currently in use (user's pick, else the shortest).
  RoadRouteDirection? get selectedRouteDirection {
    final options = routeOptions;
    if (options.isEmpty) return null;
    return effectiveRouteDirection ?? options.first.direction;
  }

  void setRouteDirection(RoadRouteDirection d) {
    routeDirection = d;
    notifyListeners();
  }

  void setArrival(DateTime d) {
    arrivalDate = DateTime(d.year, d.month, d.day);
    if (departureDate != null && departureDate!.isBefore(arrivalDate!)) {
      // Keep trip length if we already know days; else at least 1 day.
      final keep = explicitDayCount ?? tripDays;
      departureDate = arrivalDate!.add(Duration(days: keep - 1));
    } else if (departureDate == null &&
        explicitDayCount != null &&
        explicitDayCount! > 0) {
      departureDate =
          arrivalDate!.add(Duration(days: explicitDayCount! - 1));
    } else if (departureDate != null) {
      syncDayCountFromDates();
    }
    notifyListeners();
  }

  void setDeparture(DateTime d) {
    departureDate = DateTime(d.year, d.month, d.day);
    if (arrivalDate != null && departureDate!.isBefore(arrivalDate!)) {
      arrivalDate = departureDate;
    }
    // Inclusive range drives day count (e.g. Aug 27–30 → 4).
    syncDayCountFromDates();
    notifyListeners();
  }

  /// Sets trip length and end date from an inclusive day count.
  /// Example: arrival Aug 27 + 4 days → end Aug 30.
  /// Assign Days always follows this count. Spots on removed days become unassigned.
  void setDayCount(int days) {
    final n = days < 1 ? 1 : days;
    explicitDayCount = n;
    if (arrivalDate != null) {
      departureDate = arrivalDate!.add(Duration(days: n - 1));
    }
    _userDayCount = n;
    _syncAssignmentsToSelectedDays();
    notifyListeners();
  }

  /// Inclusive date range (start and end both count as explore days).
  void setDateRange(DateTime start, DateTime end) {
    arrivalDate = DateTime(start.year, start.month, start.day);
    departureDate = DateTime(end.year, end.month, end.day);
    if (departureDate!.isBefore(arrivalDate!)) {
      final tmp = arrivalDate;
      arrivalDate = departureDate;
      departureDate = tmp;
    }
    syncDayCountFromDates();
    notifyListeners();
  }

  void setBudget(double v) {
    budgetPhp = v < 0 ? 0 : v;
    notifyListeners();
  }

  void setTravelers(int n) {
    travelers = n.clamp(1, 99);
    notifyListeners();
  }

  void setTransport(String mode) {
    if (kTransportModes.contains(mode)) {
      transportMode = mode;
      notifyListeners();
      unawaited(refreshRoadTravelEstimates());
    }
  }

  /// Refresh road distance / duration from the routing stack.
  ///
  /// Pass [onlyDays] to update just those days (e.g. after Add Spot) instead of
  /// re-routing the whole trip — much faster for incremental edits.
  Future<void> refreshRoadTravelEstimates({Set<int>? onlyDays}) async {
    final requestId = ++_roadTravelRequestId;
    loadingRoadTravel = true;
    roadTravelError = null;
    notifyListeners();
    try {
      final days = spotsByDay;
      final indices = onlyDays == null
          ? [for (var i = 0; i < days.length; i++) i]
          : [
              for (final i in onlyDays)
                if (i >= 0 && i < days.length) i,
            ]..sort();
      if (indices.isEmpty) return;

      final next = <int, TouristRouteEstimate>{
        if (onlyDays != null) ..._roadEstimatesByDay,
      };
      String? err = onlyDays == null ? null : roadTravelError;
      for (final i in indices) {
        final spots = days[i];
        final withOrigin = _stopsWithDayOrigin(i, spots);
        if (withOrigin.length < 2) {
          next[i] = TouristRouteEstimate(
            legs: const [],
            mode: transportMode,
            tourists: travelers,
            loading: false,
          );
          continue;
        }
        // End point is already appended by [_stopsWithDayOrigin] — do not
        // also add a separate "return to start" or the end leg is lost/duplicated.
        final estimate = await buildRouteEstimateFromRouting(
          orderedStops: withOrigin,
          mode: transportMode,
          tourists: travelers,
        );
        next[i] = estimate;
        err ??= estimate.routeError;
      }
      if (requestId != _roadTravelRequestId) return;
      _roadEstimatesByDay
        ..clear()
        ..addAll(next);
      roadTravelError = err;
      // Real routed legs change leftover clock — refill ≤30 min visits and
      // keep pending corridor suggestions when time remains.
      for (final d in indices) {
        _refillVisitDurations(d);
      }
    } catch (e) {
      if (requestId != _roadTravelRequestId) return;
      roadTravelError = 'Could not calculate road travel times.';
      if (kDebugMode) debugPrint('refreshRoadTravelEstimates: $e');
    } finally {
      if (requestId == _roadTravelRequestId) {
        loadingRoadTravel = false;
        notifyListeners();
      }
    }
  }

  /// Prepend day origin and append end point for full-day road estimates.
  ///
  /// Last touring day always includes the selected ending point — even when
  /// there are no attractions (direct origin → end).
  List<TouristSpot> _stopsWithDayOrigin(int dayIndex, List<TouristSpot> spots) {
    var out = List<TouristSpot>.from(spots);
    final origin = _dayOriginPoint(dayIndex);
    if (origin != null) {
      final sameStart = out.isNotEmpty &&
          out.first.latitude != null &&
          out.first.longitude != null &&
          (out.first.latitude! - origin.point.latitude).abs() < 1e-5 &&
          (out.first.longitude! - origin.point.longitude).abs() < 1e-5;
      if (!sameStart) {
        out = [
          TouristSpot(
            name: 'From ${origin.label}',
            priceRange: '',
            imagePath: '',
            location: origin.place,
            rating: 0,
            description: '',
            type: 'spot',
            latitude: origin.point.latitude,
            longitude: origin.point.longitude,
          ),
          ...out,
        ];
      }
    }
    // Always append the selected ending point so routing + UI include the
    // final arrival (even when the last attraction is in the same town).
    if (_reservesEndLeg(dayIndex)) {
      final dest = _tripEndPoint();
      if (dest != null &&
          (out.isEmpty || !out.last.name.startsWith('End ·'))) {
        out = [
          ...out,
          TouristSpot(
            name: 'End · ${dest.label}',
            priceRange: '',
            imagePath: '',
            location: dest.place,
            rating: 0,
            description: '',
            type: 'spot',
            latitude: dest.point.latitude,
            longitude: dest.point.longitude,
          ),
        ];
      }
    }
    return out;
  }

  /// Remove trailing attractions on end-leg days until arrival at the selected
  /// ending point is at or before 5:00 PM (hotels kept after attractions).
  void _trimDaysToReachEndByDeadline() {
    for (var d = 0; d < daySpotAssignments.length; d++) {
      if (!_reservesEndLeg(d)) continue;
      if (_tripEndPoint() == null) continue;
      final day = daySpotAssignments[d];
      final hotels = [for (final s in day) if (s.type == 'hotel') s];
      var attractions = [for (final s in day) if (s.type != 'hotel') s];
      var guard = 0;
      while (attractions.isNotEmpty &&
          !_dayPlanFits(d, attractions) &&
          guard < 40) {
        guard++;
        attractions = attractions.sublist(0, attractions.length - 1);
      }
      daySpotAssignments[d] = [...attractions, ...hotels];
    }
    selectedSpots
      ..clear()
      ..addAll([for (final day in daySpotAssignments) ...day]);
  }

  /// True after default / saved interests were applied once for this session.
  bool _interestsInitialized = false;

  /// True after the tourist manually toggles an interest chip.
  bool _interestsTouchedByUser = false;

  void toggleInterest(String interest) {
    _interestsTouchedByUser = true;
    if (interests.contains(interest)) {
      if (interests.length > 1) interests.remove(interest);
    } else {
      interests.add(interest);
    }
    unawaited(_persistInterestSelections());
    notifyListeners();
  }

  /// First open: turn ON every catalog interest. Later opens restore the last
  /// saved selection. Never re-enables interests the tourist already turned off.
  Future<void> ensureDefaultInterests() async {
    if (_interestsTouchedByUser || _interestsInitialized) return;
    final cats = catalogSpotCategories();
    if (cats.isEmpty) return;

    final last = await TripPreferencesStore.instance.loadLastInterests();
    // User may have toggled while prefs were loading — don't overwrite.
    if (_interestsTouchedByUser || _interestsInitialized) return;

    final byLower = {for (final c in cats) c.toLowerCase(): c};
    if (last.isNotEmpty) {
      interests
        ..clear()
        ..addAll([
          for (final raw in last)
            if (byLower[raw.trim().toLowerCase()] != null)
              byLower[raw.trim().toLowerCase()]!,
        ]);
      // Saved list empty after filter → fall back to all ON.
      if (interests.isEmpty) {
        interests.addAll(cats);
      }
    } else {
      interests
        ..clear()
        ..addAll(cats);
    }
    _interestsInitialized = true;
    unawaited(_persistInterestSelections());
    notifyListeners();
  }

  Future<void> _persistInterestSelections() async {
    if (interests.isEmpty) return;
    try {
      await TripPreferencesStore.instance.recordTripInputs(
        transportMode: transportMode,
        interests: interests.toList(),
        budgetTierName: 'custom',
      );
    } catch (e) {
      debugPrint('Interest prefs were not saved: $e');
    }
  }

  void setCategoryFilter(String? type) {
    categoryFilter = type;
    notifyListeners();
  }

  void setSpotSearch(String q) {
    spotSearch = q;
    notifyListeners();
  }

  void setShowAllNearby(bool v) {
    showAllNearby = v;
    notifyListeners();
  }

  bool isSelected(TouristSpot spot) =>
      selectedSpots.any((s) => s.name == spot.name);

  String? addSpot(TouristSpot spot) {
    if (isSelected(spot)) return 'Already on your trip';
    selectedSpots.add(spot);
    notifyListeners();
    return null;
  }

  void removeSpot(TouristSpot spot) {
    selectedSpots.removeWhere((s) => s.name == spot.name);
    _removeSpotFromAllDays(spot);
    notifyListeners();
  }

  void replaceSpot(TouristSpot oldSpot, TouristSpot newSpot) {
    final i = selectedSpots.indexWhere((s) => s.name == oldSpot.name);
    if (i < 0) return;
    if (isSelected(newSpot) && newSpot.name != oldSpot.name) return;
    selectedSpots[i] = newSpot;
    for (final day in daySpotAssignments) {
      final di = day.indexWhere((s) => s.name == oldSpot.name);
      if (di >= 0) day[di] = newSpot;
    }
    notifyListeners();
  }

  void reorderSpots(int oldIndex, int newIndex) {
    if (newIndex > oldIndex) newIndex -= 1;
    final item = selectedSpots.removeAt(oldIndex);
    selectedSpots.insert(newIndex, item);
    notifyListeners();
  }

  void clearSelected() {
    selectedSpots.clear();
    daySpotAssignments = [];
    _clearOrderLocks();
    notifyListeners();
  }

  /// Per-day spot picks (user-editable on itinerary).
  List<List<TouristSpot>> daySpotAssignments = [];

  List<TouristSpot> get unassignedSpots {
    final assigned = <String>{};
    for (final day in daySpotAssignments) {
      for (final s in day) {
        assigned.add(s.name);
      }
    }
    return selectedSpots.where((s) => !assigned.contains(s.name)).toList();
  }

  /// Spot names already placed on any itinerary day.
  Set<String> get assignedSpotNames {
    final names = <String>{};
    for (final day in daySpotAssignments) {
      for (final s in day) {
        names.add(s.name);
      }
    }
    return names;
  }

  /// Spots the user may add to [dayIndex]. Spots already on a day are hidden.
  /// Ordered by road proximity along the corridor (not visit popularity).
  List<TouristSpot> spotsAvailableForDay(int dayIndex) {
    final used = assignedSpotNames;
    final pool = <String, TouristSpot>{};
    for (final s in selectedSpots) {
      pool[s.name] = s;
    }
    for (final r in routeSuggestions) {
      pool.putIfAbsent(r.spot.name, () => r.spot);
    }

    var list = pool.values.where((s) => !used.contains(s.name)).toList();

    final from = dayCurrentPlace(dayIndex);
    list.sort((a, b) {
      final da = from == null ? (_routeProgressKm(a) ?? 999) : (_travelKm(from, a) ?? 999);
      final db = from == null ? (_routeProgressKm(b) ?? 999) : (_travelKm(from, b) ?? 999);
      final c = da.compareTo(db);
      if (c != 0) return c;
      return a.name.compareTo(b.name);
    });
    return list;
  }

  /// Along-route suggestions not yet on any day (for discovery UI / map).
  ///
  /// Uses the start→end corridor (`routeSuggestions`), hard-filtered by the
  /// tourist's selected interests so Add Spot never offers unrelated categories.
  List<RouteSpotSuggestion> get unassignedAlongRouteSuggestions {
    final used = assignedSpotNames;
    final list = [
      for (final r in routeSuggestions)
        if (!used.contains(r.spot.name) &&
            InterestMatching.matches(r.spot, interests))
          r,
    ];
    list.sort((a, b) {
      final byInterest = InterestMatching.score(b.spot, interests)
          .compareTo(InterestMatching.score(a.spot, interests));
      if (byInterest != 0) return byInterest;
      final da = _routeProgressKm(a.spot) ?? 9999;
      final db = _routeProgressKm(b.spot) ?? 9999;
      final byProgress = da.compareTo(db);
      if (byProgress != 0) return byProgress;
      return a.spot.name.compareTo(b.spot.name);
    });
    return list;
  }

  /// Ensures corridor spots are loaded before Add Spot / map discovery.
  Future<void> ensureAlongRouteSuggestions() async {
    if (start == null || end == null) return;
    if (routeSuggestions.isNotEmpty && municipalitiesOnRoute.isNotEmpty) {
      return;
    }
    await calculateRouteAndSuggestions();
  }

  /// Add one or more along-route spots into the itinerary in driving order.
  /// Returns how many were newly added (duplicates skipped).
  int addSpotsInRouteOrder(
    Iterable<TouristSpot> spots, {
    int? preferredDay,
  }) {
    _ensureDayBuckets();
    final ordered = List<TouristSpot>.from(spots)
      ..sort((a, b) {
        final da = _routeProgressKm(a) ?? 9999;
        final db = _routeProgressKm(b) ?? 9999;
        return da.compareTo(db);
      });
    var added = 0;
    for (final spot in ordered) {
      if (assignedSpotNames.contains(spot.name)) continue;
      var day = preferredDay ?? _bestDayForSpotAlongRoute(spot);
      day = day.clamp(0, daySpotAssignments.length - 1);
      // Find a day with capacity.
      var placed = false;
      for (var attempt = 0; attempt < tripDays; attempt++) {
        final d = (day + attempt) % tripDays;
        final err = assignSpotToDay(spot, d, smartInsert: true);
        if (err == null || isAssignSpotPlacementInfo(err)) {
          added++;
          placed = true;
          // Smart insert already chose order; only corridor-sort when needed.
          if (!isAssignSpotPlacementInfo(err)) {
            _sortDayByRouteProgress(d);
          }
          break;
        }
      }
      if (!placed) {
        dayCapacityWarning =
            'Some spots could not be placed on any day. '
            'Add another day or remove a stop.';
      }
    }
    if (added > 0) notifyListeners();
    return added;
  }

  int _bestDayForSpotAlongRoute(TouristSpot spot) {
    final progress = _routeProgressKm(spot);
    if (progress == null || tripDays <= 1) return 0;
    final total = routeDistanceKm;
    if (total == null || total <= 0) {
      // Spread evenly by rank among current suggestions.
      final idx = routeSuggestions.indexWhere((r) => r.spot.name == spot.name);
      if (idx < 0) return 0;
      return (idx * tripDays / routeSuggestions.length).floor().clamp(0, tripDays - 1);
    }
    return ((progress / total) * tripDays).floor().clamp(0, tripDays - 1);
  }

  void _sortDayByRouteProgress(int dayIndex) {
    if (dayIndex < 0 || dayIndex >= daySpotAssignments.length) return;
    final day = daySpotAssignments[dayIndex];
    if (day.length < 2) return;
    final lockedEnd = _lockedEndSpotNames[dayIndex];
    TouristSpot? endSpot;
    if (lockedEnd != null) {
      final i = day.indexWhere((s) => s.name == lockedEnd);
      if (i >= 0) endSpot = day.removeAt(i);
    }
    day.sort((a, b) {
      final da = _routeProgressKm(a) ?? 9999;
      final db = _routeProgressKm(b) ?? 9999;
      return da.compareTo(db);
    });
    if (endSpot != null) day.add(endSpot);
  }

  late final NearestNeighborItinerary<TouristSpot, TripPlace>
      _nearestNeighbor = NearestNeighborItinerary(
    keyOf: (s) => s.name,
    distanceKm: _travelKm,
    locationOf: _placeOfSpot,
  );

  /// Every spot the itinerary can visit: route spots plus the user's picks.
  List<TouristSpot> get routeSpotPool {
    final pool = <String, TouristSpot>{};
    for (final s in selectedSpots) {
      pool[s.name] = s;
    }
    for (final r in routeSuggestions) {
      pool.putIfAbsent(r.spot.name, () => r.spot);
    }
    return pool.values.toList();
  }

  /// Global visited list across all days: every spot already on a day.
  Set<String> get visitedSpotNames => assignedSpotNames;

  int get unvisitedSpotCount {
    final visited = visitedSpotNames;
    return routeSpotPool.where((s) => !visited.contains(s.name)).length;
  }

  TripPlace _placeOfSpot(TouristSpot spot) =>
      (place: spot.location, point: _spotRoutePoint(spot), label: spot.name);

  TripPlace? get _startPlace {
    final s = start;
    if (s == null) return null;
    return (
      place: s.name,
      point: getMunicipalityCoordinates(s),
      label: s.shortName.isNotEmpty ? s.shortName : s.name,
    );
  }

  /// Road km from [from] to [spot]: the road table between towns, never less
  /// than the straight line (+25% for road bends).
  double? _travelKm(TripPlace from, TouristSpot spot) {
    final road = roadDistanceKmBetween(from.place, spot.location);
    final a = from.point;
    final b = _spotRoutePoint(spot);
    if (a == null || b == null) return road;
    final straight =
        haversineDistanceKm(a.latitude, a.longitude, b.latitude, b.longitude) *
            1.25;
    return road == null ? straight : math.max(straight, road);
  }

  /// Where [dayIndex] *began* (frozen capture, confirmed stay, or planned).
  /// Live GPS while traveling is exposed via [liveRoutingOrigin] / timelines.
  TripPlace? dayStartPlace(int dayIndex) {
    final captured = capturedDayStartByDay[dayIndex];
    if (captured != null) {
      return (
        place: captured.place,
        point: captured.point,
        label: captured.label,
      );
    }
    // Before Day 1 is begun, prefer live GPS over the trip-start municipality.
    if (dayIndex <= 0) {
      final live = _liveGpsOrigin();
      if (live != null) {
        return (
          place: live.place,
          point: live.point,
          label: live.label,
        );
      }
    }
    final planned = _plannedDayOriginPoint(dayIndex);
    if (planned != null) {
      return (
        place: planned.place,
        point: planned.point,
        label: planned.label,
      );
    }
    return _startPlace;
  }

  /// Live device position used as the routing origin while traveling.
  TripPlace? get liveRoutingOrigin {
    final live = _liveGpsOrigin();
    if (live == null) return null;
    return (place: live.place, point: live.point, label: live.label);
  }

  /// True when a usable device GPS fix is available for routing.
  bool get usingLiveLocationOrigin => _liveGpsOrigin() != null;

  /// True when [dayIndex]'s planned start is a confirmed overnight stay.
  bool dayStartsFromConfirmedStay(int dayIndex) {
    if (dayIndex <= 0) return false;
    return overnightStartConfirmedDays.contains(dayIndex - 1) &&
        chosenStayByDay[dayIndex - 1] != null;
  }

  bool overnightStartConfirmedFor(int overnightDayIndex) =>
      overnightStartConfirmedDays.contains(overnightDayIndex);

  String? get liveLocationOriginError {
    final t = LiveLocationTracker.instance;
    if (t.serviceDisabled) return 'Location services are turned off.';
    if (t.permissionDeniedForever) {
      return 'Location permission is denied. Enable it in settings.';
    }
    return t.error;
  }

  /// Human label for the day's start source (UI).
  String dayStartSourceLabel(int dayIndex) {
    if (capturedDayStartByDay.containsKey(dayIndex)) {
      final c = capturedDayStartByDay[dayIndex]!;
      if (c.place == 'Current location') return 'Captured GPS start';
      return 'Day start: ${c.label}';
    }
    if (dayIndex <= 0 && usingLiveLocationOrigin) return 'Live GPS';
    if (dayStartsFromConfirmedStay(dayIndex)) {
      return 'Confirmed overnight';
    }
    if (dayIndex > 0) return 'Previous day end';
    return 'Trip start';
  }

  /// Current location while building [dayIndex]: its last spot, else where
  /// the day starts.
  TripPlace? dayCurrentPlace(int dayIndex) {
    final days = spotsByDay;
    if (dayIndex >= 0 && dayIndex < days.length && days[dayIndex].isNotEmpty) {
      return _placeOfSpot(days[dayIndex].last);
    }
    return dayStartPlace(dayIndex);
  }

  String dayStartLabel(int dayIndex) => dayStartPlace(dayIndex)?.label ?? '';

  String dayCurrentLabel(int dayIndex) =>
      dayCurrentPlace(dayIndex)?.label ?? '';

  /// Km from the current location of [dayIndex] to [spot].
  double? kmFromDayPosition(int dayIndex, TouristSpot spot) {
    final from = dayCurrentPlace(dayIndex);
    return from == null ? null : _travelKm(from, spot);
  }

  /// Closest unvisited spot from where [dayIndex] currently is.
  TouristSpot? nearestUnvisitedForDay(int dayIndex) {
    final used = visitedSpotNames;
    final list = routeSpotPool.where((s) => !used.contains(s.name));
    final from = dayCurrentPlace(dayIndex);
    if (from == null) {
      final rest = list.toList();
      return rest.isEmpty ? null : rest.first;
    }
    return _nearestNeighbor.nearestUnvisited(
      from: from,
      candidates: list,
      visited: used,
    );
  }

  /// Adds the nearest unvisited spot to [dayIndex]; returns an error message
  /// when nothing can be added.
  String? addNearestSpotToDay(int dayIndex) {
    final next = nearestUnvisitedForDay(dayIndex);
    if (next == null) {
      if (unvisitedSpotCount == 0) {
        return 'Every spot on your route is already planned.';
      }
      return dayIndex == 0
          ? 'No unvisited spots near your starting point. '
              'End Day 1 to continue on Day 2.'
          : 'No unvisited spots left for this day.';
    }
    return assignSpotToDay(next, dayIndex);
  }

  final Set<int> _endedDays = {};

  /// Days the user reordered by hand. Nearest-road routing leaves these as-is.
  final Set<int> _orderLockedDays = {};

  /// Spot the user confirmed as the last stop of a day.
  final Map<int, String> _lockedEndSpotNames = {};

  Set<int> get orderLockedDays => Set<int>.unmodifiable(_orderLockedDays);

  Map<int, String> get lockedEndSpotNames =>
      Map<int, String>.unmodifiable(_lockedEndSpotNames);

  void _clearOrderLocks() {
    _orderLockedDays.clear();
    _lockedEndSpotNames.clear();
  }

  /// Saves the road nearest-neighbor visit order. Locked days stay as the
  /// user arranged them. The last spot of each day is the next day's start.
  /// Never creates a day past the selected travel days.
  void applyRoadVisitOrder(List<List<TouristSpot>> ordered) {
    var changed = false;
    final limit = tripDays;
    for (var i = 0; i < ordered.length && i < limit; i++) {
      while (daySpotAssignments.length <= i && daySpotAssignments.length < limit) {
        daySpotAssignments.add(<TouristSpot>[]);
      }
      if (i >= daySpotAssignments.length) break;
      if (_orderLockedDays.contains(i)) continue;
      final next = List<TouristSpot>.from(ordered[i]);
      final prev = daySpotAssignments[i];
      final same = prev.length == next.length &&
          [
            for (var k = 0; k < prev.length; k++) prev[k].name == next[k].name,
          ].every((sameName) => sameName);
      if (same) continue;
      daySpotAssignments[i] = next;
      changed = true;
    }
    if (changed) notifyListeners();
  }

  /// True after the user picked the final spot of [dayIndex].
  bool isDayEnded(int dayIndex) =>
      _endedDays.contains(dayIndex) &&
      dayIndex < daySpotAssignments.length &&
      daySpotAssignments[dayIndex].isNotEmpty;

  /// Shown when selected spots do not fit in the chosen travel days.
  String? dayCapacityWarning;

  /// The user picks [last] as the final spot of [dayIndex]: it moves to the
  /// end of the day and the next existing day starts from it. This never adds
  /// a day beyond the selected travel days.
  void endDayAt(int dayIndex, TouristSpot last) {
    _ensureDayBuckets();
    if (dayIndex < 0 || dayIndex >= daySpotAssignments.length) return;
    final day = daySpotAssignments[dayIndex];
    final i = day.indexWhere((s) => s.name == last.name);
    if (i < 0) return;
    day.add(day.removeAt(i));
    _endedDays.add(dayIndex);
    _lockedEndSpotNames[dayIndex] = last.name;
    if (dayIndex >= tripDays - 1 && unvisitedSpotCount > 0) {
      dayCapacityWarning =
          'Some spots need more days or fewer destinations.';
    }
    notifyListeners();
  }

  /// Drops empty day columns that were added past the selected travel days.
  /// Does not change the dates the user chose.
  void _trimAddedEmptyDays() {
    if (_userDayCount < 1) return;
    while (daySpotAssignments.length > 1 &&
        daySpotAssignments.length > _userDayCount &&
        daySpotAssignments.last.isEmpty &&
        !isDayEnded(daySpotAssignments.length - 2)) {
      _endedDays.remove(daySpotAssignments.length - 1);
      daySpotAssignments.removeLast();
    }
  }

  /// Km from the trip start along the road route, so spots sort in driving
  /// order. Falls back to road km from the start when there is no route.
  double? _routeProgressKm(TouristSpot spot) {
    final r = roadRoute;
    if (r == null) return _distanceFromStartKm(spot);
    final p = _spotRoutePoint(spot);
    if (r.followsRoads && p != null) return r.progressKmAt(p);
    final i = r.indexOfMunicipality(spot.location);
    if (i < 0) return _distanceFromStartKm(spot);
    var km = 0.0;
    for (var j = 0; j < i; j++) {
      km += roadDistanceKmBetween(
            r.municipalities[j].name,
            r.municipalities[j + 1].name,
          ) ??
          0;
    }
    return km;
  }

  double? _distanceFromStartKm(TouristSpot spot) {
    final s = start;
    if (s == null) return null;
    final road = roadDistanceKmBetween(s.name, spot.location);
    final c = getMunicipalityCoordinates(s);
    final p = _spotRoutePoint(spot);
    if (c == null || p == null) return road;
    final straight = haversineDistanceKm(
          c.latitude,
          c.longitude,
          p.latitude,
          p.longitude,
        ) *
        1.25;
    return road == null ? straight : math.max(straight, road);
  }

  /// Farther than this from its own town center, a spot's saved pin is
  /// treated as wrong and the town center is used for routing instead.
  static const double _maxSpotPinOffsetKm = 20;

  int? _roadIndexOf(Municipality m) =>
      roadTableIndexFor(m.name) ?? roadTableIndexFor(m.shortName);

  /// Point used to place [spot] on the route: its pin when that lies in its
  /// municipality, else the municipality's town center.
  LatLng? _spotRoutePoint(TouristSpot spot) {
    final center = roadTownCenterFor(spot.location);
    final lat = spot.latitude;
    final lng = spot.longitude;
    if (lat != null && lng != null) {
      if (center == null ||
          haversineDistanceKm(lat, lng, center.$1, center.$2) <=
              _maxSpotPinOffsetKm) {
        return LatLng(lat, lng);
      }
    }
    return center == null ? null : LatLng(center.$1, center.$2);
  }

  /// Soft UI hint only — packing has no fixed spot count.
  int get maxSpotsPerDay => 99;

  int get suggestedSpotsPerDay => 99;

  /// @deprecated No fixed per-day spot cap; kept for older call sites.
  static const int absoluteMaxSpotsPerDay = 99;

  /// Default target arrival at the ending point (5:00 PM) when the tourist
  /// has not picked a custom day end time.
  static const int dayEndMinutes = 17 * 60;

  /// Per-day end (arrival at end point), minutes from midnight.
  final Map<int, int> dayEndMinutesByDay = {};

  /// Per-spot visit duration overrides (≤ [kMaxVisitMinutesPerSpot]).
  final Map<String, int> spotStayMinutesOverride = {};

  /// Extra corridor destinations waiting for tourist confirm/decline.
  final List<PendingDestinationSuggestion> pendingDestinationSuggestions = [];

  /// Load route spots, then open day assignment with empty days.
  /// Auto-fill only happens when the user taps "Suggest most visited".
  Future<void> goToItinerary() async {
    final err = tripInfoValidationError();
    if (err != null) throw StateError(err);
    step = TripWizardStep.itinerary;
    notifyListeners();
    await calculateRouteAndSuggestions();
    final routeKey = _routeKey;
    if (routeKey != _plannedRouteKey) {
      final days = tripDays < 1 ? 1 : tripDays;
      selectedSpots.clear();
      spotStartMinutesOverride.clear();
      _endedDays.clear();
      _clearOrderLocks();
      _userDayCount = days;
      daySpotAssignments = List.generate(days, (_) => <TouristSpot>[]);
      algorithmInsight = null;
      dayCapacityWarning = null;
      suggestedStayByDay.clear();
      _plannedRouteKey = routeKey;
    } else {
      _ensureDayBuckets();
      _pruneDaysToSelected();
    }
    notifyListeners();
    await refreshRoadTravelEstimates();
  }

  String? _plannedRouteKey;

  String get _routeKey =>
      '${start?.name}|${end?.name}|${selectedRouteDirection?.name}';

  /// Day count the user chose in step 1; days past it were added by the
  /// Nearest Neighbor flow and are removed again when no longer needed.
  int _userDayCount = 0;

  void goToReview() {
    final assigned = assignedSpotNames;
    if (assigned.isEmpty) {
      throw StateError('Add at least one spot to a day before reviewing.');
    }
    _pruneDaysToSelected();
    step = TripWizardStep.review;
    notifyListeners();
    unawaited(refreshRoadTravelEstimates());
  }

  void goBack() {
    switch (step) {
      case TripWizardStep.tripInfo:
        break;
      case TripWizardStep.itinerary:
        step = TripWizardStep.tripInfo;
        break;
      case TripWizardStep.review:
        step = TripWizardStep.itinerary;
        break;
    }
    notifyListeners();
  }

  /// Default day start (minutes from midnight). Editable per day.
  final Map<int, int> dayStartMinutes = {};

  /// Optional user override for when a spot starts: key = `$dayIndex|${spot.name}`.
  final Map<String, int> spotStartMinutesOverride = {};

  int dayStartMinutesFor(int dayIndex) =>
      dayStartMinutes[dayIndex] ?? (8 * 60); // 8:00 AM

  void setDayStartMinutes(int dayIndex, int minutes) {
    dayStartMinutes[dayIndex] = minutes.clamp(0, 23 * 60 + 59);
    _refillVisitDurations(dayIndex);
    notifyListeners();
  }

  int dayEndMinutesFor(int dayIndex) =>
      dayEndMinutesByDay[dayIndex] ?? dayEndMinutes;

  void setDayEndMinutes(int dayIndex, int minutes) {
    final start = dayStartMinutesFor(dayIndex);
    dayEndMinutesByDay[dayIndex] =
        minutes.clamp(start + 60, 23 * 60 + 59);
    _refillVisitDurations(dayIndex);
    notifyListeners();
  }

  int stayMinutesFor(TouristSpot spot) {
    const cap = kMaxVisitMinutesPerSpot;
    final o = spotStayMinutesOverride[spot.name];
    if (o != null) return o.clamp(5, cap);
    return estimatedStayMinutes(spot).clamp(1, cap);
  }

  void setSpotStartOverride(int dayIndex, TouristSpot spot, int? minutes) {
    final key = '$dayIndex|${spot.name}';
    if (minutes == null) {
      spotStartMinutesOverride.remove(key);
    } else {
      spotStartMinutesOverride[key] = minutes.clamp(0, 23 * 60 + 59);
    }
    notifyListeners();
  }

  int? spotStartOverride(int dayIndex, TouristSpot spot) =>
      spotStartMinutesOverride['$dayIndex|${spot.name}'];

  /// Builds day buckets with [DayItineraryPlanner] (algorithms folder):
  /// Content-Based Filtering → Weighted Scoring → Greedy.
  Future<void> seedDayAssignments({bool forceRedistribute = false}) async {
    final days = tripDays;
    if (days < 1) {
      daySpotAssignments = [];
      algorithmInsight = null;
      return;
    }
    if (!forceRedistribute &&
        daySpotAssignments.length == days &&
        _dayAssignmentsOnlyContainSelected() &&
        daySpotAssignments.any((d) => d.isNotEmpty)) {
      _pruneDaysToSelected();
      return;
    }
    await _runAlgorithmDayPlan();
  }

  Future<void> _runAlgorithmDayPlan() async {
    final s = start;
    if (s == null || selectedSpots.isEmpty) {
      daySpotAssignments = List.generate(tripDays, (_) => <TouristSpot>[]);
      return;
    }

    loadingDayPlan = true;
    notifyListeners();
    try {
      final prefs = TripPreferencesStore.instance;
      final interestWeights = await prefs.loadInterestWeights();
      final ratedTypes = await prefs.loadRatedSpotTypeCounts();

      final routeMunis = municipalitiesOnRoute.isNotEmpty
          ? municipalitiesOnRoute
          : [
              ?start,
              ?end,
            ];
      final aliases = <String>{};
      for (final m in routeMunis) {
        aliases.addAll(municipalityAliases(m));
      }

      final plan = DayItineraryPlanner.build(
        selectedSpots: List<TouristSpot>.from(selectedSpots),
        interests: Set<String>.from(interests),
        interestWeights: interestWeights,
        ratedTypes: ratedTypes,
        budget: budgetPhp,
        transportMode: transportMode,
        tripDays: tripDays,
        start: s,
        municipalitiesOnRoute: routeMunis,
        routeAliases: aliases,
      );

      daySpotAssignments = [
        for (final day in plan.days) List<TouristSpot>.from(day),
      ];
      _clearOrderLocks();
      algorithmInsight = plan.insight;

      await prefs.recordTripInputs(
        transportMode: transportMode,
        interests: interests.toList(),
        budgetTierName: 'custom',
      );
    } catch (e, st) {
      debugPrint('DayItineraryPlanner failed: $e\n$st');
      daySpotAssignments = _fallbackDistribute(tripDays);
      _clearOrderLocks();
      algorithmInsight =
          'Algorithm unavailable - used a simple day split. You can still edit.';
    } finally {
      loadingDayPlan = false;
      notifyListeners();
    }
  }

  bool _dayAssignmentsOnlyContainSelected() {
    final names = selectedSpots.map((s) => s.name).toSet();
    for (final day in daySpotAssignments) {
      for (final s in day) {
        if (!names.contains(s.name)) return false;
      }
    }
    return true;
  }

  void _pruneDaysToSelected() {
    final names = selectedSpots.map((s) => s.name).toSet();
    for (final day in daySpotAssignments) {
      day.removeWhere((s) => !names.contains(s.name));
    }
  }

  /// Fallback only if the algorithm throws — keeps the UI usable.
  List<List<TouristSpot>> _fallbackDistribute(int days) {
    final buckets = List.generate(days, (_) => <TouristSpot>[]);
    if (selectedSpots.isEmpty) return buckets;
    final perDay = maxSpotsPerDay;
    var day = 0;
    for (final spot in selectedSpots) {
      while (day < days - 1 && buckets[day].length >= perDay) {
        day++;
      }
      buckets[day].add(spot);
    }
    return buckets;
  }

  void _removeSpotFromAllDays(TouristSpot spot) {
    for (final day in daySpotAssignments) {
      day.removeWhere((s) => s.name == spot.name);
    }
  }

  void _ensureDayBuckets() {
    final days = tripDays;
    if (daySpotAssignments.length == days) return;
    if (daySpotAssignments.isEmpty) {
      daySpotAssignments = List.generate(days, (_) => <TouristSpot>[]);
      return;
    }
    if (daySpotAssignments.length < days) {
      while (daySpotAssignments.length < days) {
        daySpotAssignments.add(<TouristSpot>[]);
      }
    } else {
      _dropDaysBeyond(days);
    }
  }

  /// Drops day columns past [days]. Their spots stay in [selectedSpots] so
  /// they show as unassigned instead of disappearing or landing on an extra day.
  void _syncAssignmentsToSelectedDays() {
    final days = tripDays;
    if (days < 1) return;
    _userDayCount = days;
    if (daySpotAssignments.isEmpty) {
      daySpotAssignments = List.generate(days, (_) => <TouristSpot>[]);
      return;
    }
    if (daySpotAssignments.length < days) {
      while (daySpotAssignments.length < days) {
        daySpotAssignments.add(<TouristSpot>[]);
      }
      return;
    }
    if (daySpotAssignments.length > days) {
      _dropDaysBeyond(days);
    }
  }

  void _dropDaysBeyond(int days) {
    var removed = 0;
    for (var i = days; i < daySpotAssignments.length; i++) {
      removed += daySpotAssignments[i].length;
      _endedDays.remove(i);
      _orderLockedDays.remove(i);
      _lockedEndSpotNames.remove(i);
    }
    daySpotAssignments = daySpotAssignments.sublist(0, days);
    spotStartMinutesOverride.removeWhere((key, _) {
      final day = int.tryParse(key.split('|').first);
      return day != null && day >= days;
    });
    dayStartMinutes.removeWhere((day, _) => day >= days);
    if (removed > 0) {
      dayCapacityWarning =
          '$removed spot${removed == 1 ? '' : 's'} need a day assignment.';
    }
  }

  /// Soft day length when auto-packing (8:00 AM → 5:00 PM endpoint arrival).
  static const int realisticDayMinutesBudget = 9 * 60; // 9 hours

  /// Soft warning prefix when a stop is added but the day finishes after the
  /// planned ending target (usually 5:00 PM).
  static const assignSpotOvertimePrefix = 'WARN:';

  /// Informational prefix when a stop was smart-inserted (not an error).
  static const assignSpotInfoPrefix = 'INFO:';

  static bool isAssignSpotSoftWarning(String? message) =>
      message != null && message.startsWith(assignSpotOvertimePrefix);

  static bool isAssignSpotPlacementInfo(String? message) =>
      message != null &&
      (message.startsWith(assignSpotInfoPrefix) ||
          message.startsWith(assignSpotOvertimePrefix));

  /// Last smart-insertion plan applied by Add Spot (for UI copy).
  SpotInsertionPlan? lastSpotInsertionPlan;

  /// Assign [spot] to [dayIndex] using smart route insertion when possible.
  ///
  /// Ending time (typically 5:00 PM) is a **target**, not a hard block: the
  /// stop is still added when the day runs late, and a soft [WARN:] message
  /// is returned so the UI can notify the tourist.
  ///
  /// When [enforceMunicipalityLimits] is true (Suggest / auto-pack), a town
  /// may appear on only one day of a multi-day plan. Manual "Add spot" passes
  /// false so only hard conflicts (duplicate / invalid day) reject the add.
  String? assignSpotToDay(
    TouristSpot spot,
    int dayIndex, {
    bool enforceMunicipalityLimits = true,
    bool smartInsert = true,
    bool deferRoadRefresh = false,
  }) {
    _ensureDayBuckets();
    if (dayIndex < 0 || dayIndex >= daySpotAssignments.length) {
      return 'Invalid day.';
    }
    if (daySpotAssignments[dayIndex].any((s) => s.name == spot.name)) {
      return 'Already on this day.';
    }
    // Multi-day Suggest rules: a municipality already used on another day
    // cannot be auto-added here.
    if (enforceMunicipalityLimits &&
        tripDays > 1 &&
        spot.type != 'hotel') {
      final simulated = [
        for (var d = 0; d < daySpotAssignments.length; d++)
          [
            for (final s in daySpotAssignments[d])
              if (s.name != spot.name) s,
          ],
      ];
      if (!_townAllowedOnDay(simulated, dayIndex, spot)) {
        return 'This municipality is already planned on another day.';
      }
    }

    if (smartInsert && spot.type != 'hotel') {
      final plan = planBestSpotInsertion(
        spot,
        preferredDay: dayIndex,
        enforceMunicipalityLimits: enforceMunicipalityLimits,
      );
      if (plan != null) {
        return _applySpotInsertion(
          spot,
          plan,
          deferRoadRefresh: deferRoadRefresh,
        );
      }
    }

    if (!isSelected(spot)) {
      selectedSpots.add(spot);
    }
    final day = daySpotAssignments[dayIndex];
    final trial = [
      for (final s in day)
        if (s.type != 'hotel') s,
      if (spot.type != 'hotel') spot,
    ];
    final exceedsEndingTarget = !_dayPlanFits(dayIndex, trial);
    _removeSpotFromAllDays(spot);
    // An ended day keeps the user's chosen last spot at the end.
    if (isDayEnded(dayIndex) && day.isNotEmpty) {
      day.insert(day.length - 1, spot);
    } else {
      day.add(spot);
    }
    _afterDayStructureChanged(dayIndex, deferRoadRefresh: deferRoadRefresh);
    if (exceedsEndingTarget) {
      final endLabel = _fmtMinutesClock(dayEndMinutesFor(dayIndex));
      dayCapacityWarning =
          'Day ${dayIndex + 1} now finishes after the $endLabel target. '
          'You can keep the stop or remove one to finish earlier.';
      return '$assignSpotOvertimePrefix'
          '${spot.displayName} was added, but this day will exceed your '
          '$endLabel ending target. You can continue past that time.';
    }
    return null;
  }

  /// Prefetch only the legs needed for smart insert, then insert [spot].
  /// Caps wait so Add Spot stays responsive when routing is slow.
  Future<String?> addCatalogSpotToDayAsync(
    TouristSpot spot,
    int preferredDay,
  ) async {
    await _prefetchLegsForSmartInsertion(spot, preferredDay).timeout(
      const Duration(milliseconds: 1600),
      onTimeout: () {},
    );
    return addCatalogSpotToDay(spot, preferredDay);
  }

  /// Batch add: one targeted prefetch, then sync inserts + one day refresh.
  Future<List<String?>> addCatalogSpotsToDayAsync(
    List<TouristSpot> spots,
    int preferredDay,
  ) async {
    if (spots.isEmpty) return const [];
    await _prefetchLegsForSmartInsertionBatch(spots, preferredDay).timeout(
      const Duration(milliseconds: 2200),
      onTimeout: () {},
    );
    final results = <String?>[];
    final touched = <int>{};
    for (final spot in spots) {
      // Avoid per-spot full-trip road refresh while batching.
      final before = daySpotAssignments.length;
      final err = assignSpotToDay(
        spot,
        preferredDay,
        enforceMunicipalityLimits: false,
        smartInsert: true,
        deferRoadRefresh: true,
      );
      results.add(err);
      if (err == null || isAssignSpotPlacementInfo(err)) {
        // Insertion may spill to another day.
        for (var d = 0; d < daySpotAssignments.length; d++) {
          if (daySpotAssignments[d].any((s) => s.name == spot.name)) {
            touched.add(d);
          }
        }
        if (daySpotAssignments.length != before) {
          touched.add(daySpotAssignments.length - 1);
        }
      }
    }
    if (touched.isNotEmpty) {
      _scheduleRoadRefresh(onlyDays: touched);
    } else {
      notifyListeners();
    }
    return results;
  }

  /// Add a route / catalog spot with smart multi-day insertion.
  /// Manual Add Spot — does not apply Suggest municipality caps.
  String? addCatalogSpotToDay(TouristSpot spot, int dayIndex) =>
      assignSpotToDay(
        spot,
        dayIndex,
        enforceMunicipalityLimits: false,
        smartInsert: true,
      );

  /// Evaluate slots and pick the lowest-detour fit.
  /// Prefers [preferredDay] first (then next day spill) before scanning the
  /// whole trip — keeps Add Spot snappy on multi-day plans.
  SpotInsertionPlan? planBestSpotInsertion(
    TouristSpot spot, {
    int? preferredDay,
    bool enforceMunicipalityLimits = false,
  }) {
    _ensureDayBuckets();
    if (spot.type == 'hotel') return null;
    final days = daySpotAssignments.length;
    if (days < 1) return null;
    final prefer = (preferredDay ?? 0).clamp(0, days - 1);

    final candidates = <({
      int dayIndex,
      int insertIndex,
      double detourKm,
      bool exceeds,
      double score,
      String? before,
      String? after,
    })>[];

    void scoreDay(int d) {
      if (enforceMunicipalityLimits &&
          tripDays > 1 &&
          !_townAllowedOnDay(daySpotAssignments, d, spot)) {
        return;
      }
      final attractions = [
        for (final s in daySpotAssignments[d])
          if (s.type != 'hotel' && s.name != spot.name) s,
      ];
      final lockedEnd = _lockedEndSpotNames[d];
      var maxInsert = attractions.length;
      if (lockedEnd != null) {
        final li = attractions.indexWhere((s) => s.name == lockedEnd);
        if (li >= 0) maxInsert = li;
      }
      final firstMutable = _firstMutableAttractionIndex(d, attractions);
      if (firstMutable > maxInsert) return;

      final origin = dayStartPlace(d);
      for (var i = firstMutable; i <= maxInsert; i++) {
        final trial = List<TouristSpot>.from(attractions)..insert(i, spot);
        final exceeds = !_dayPlanFits(d, trial);
        final detour = _insertionDetourKm(
          dayIndex: d,
          origin: origin,
          base: attractions,
          insertIndex: i,
          spot: spot,
        );
        final dayBias = (d - prefer).abs() * 12.0;
        // Prefer not jumping backward to earlier days unless much better.
        final backPenalty = d < prefer ? 40.0 : 0.0;
        final overtimePenalty = exceeds ? 8000.0 : 0.0;
        final score = detour + overtimePenalty + dayBias + backPenalty;
        final before = i > 0 ? attractions[i - 1].displayName : null;
        final after =
            i < attractions.length ? attractions[i].displayName : null;
        candidates.add((
          dayIndex: d,
          insertIndex: i,
          detourKm: detour,
          exceeds: exceeds,
          score: score,
          before: before,
          after: after,
        ));
      }
    }

    // Fast path: preferred day, then next-day spill.
    scoreDay(prefer);
    if (prefer + 1 < days) scoreDay(prefer + 1);
    final hasOnTimeNear =
        candidates.any((c) => !c.exceeds && (c.dayIndex - prefer).abs() <= 1);
    if (!hasOnTimeNear) {
      for (var d = 0; d < days; d++) {
        if (d == prefer || d == prefer + 1) continue;
        scoreDay(d);
      }
    }

    if (candidates.isEmpty) return null;

    // Prefer any on-time candidate; among them (and otherwise) lowest score.
    final onTime = candidates.where((c) => !c.exceeds).toList();
    final pool = onTime.isNotEmpty ? onTime : candidates;
    pool.sort((a, b) {
      final byScore = a.score.compareTo(b.score);
      if (byScore != 0) return byScore;
      final byDay = (a.dayIndex - prefer).abs().compareTo(
            (b.dayIndex - prefer).abs(),
          );
      if (byDay != 0) return byDay;
      final byDetour = a.detourKm.compareTo(b.detourKm);
      if (byDetour != 0) return byDetour;
      // Stable geographic preference: earlier slot when scores tie.
      return a.insertIndex.compareTo(b.insertIndex);
    });
    final best = pool.first;
    return SpotInsertionPlan(
      dayIndex: best.dayIndex,
      insertIndex: best.insertIndex,
      detourKm: best.detourKm,
      exceedsEndingTarget: best.exceeds,
      beforeSpotName: best.before,
      afterSpotName: best.after,
      summary: _insertionSummary(
        spot: spot,
        dayIndex: best.dayIndex,
        insertIndex: best.insertIndex,
        before: best.before,
        after: best.after,
        exceeds: best.exceeds,
      ),
    );
  }

  String _insertionSummary({
    required TouristSpot spot,
    required int dayIndex,
    required int insertIndex,
    required String? before,
    required String? after,
    required bool exceeds,
  }) {
    final dayLabel = 'Day ${dayIndex + 1}';
    final pos = insertIndex + 1;
    String place;
    if (before == null && after == null) {
      place = 'as the first stop';
    } else if (before == null) {
      place = 'before $after';
    } else if (after == null) {
      place = 'after $before';
    } else {
      place = 'between $before and $after';
    }
    final base =
        '${spot.displayName} → $dayLabel stop #$pos ($place)';
    if (!exceeds) return base;
    final endLabel = _fmtMinutesClock(dayEndMinutesFor(dayIndex));
    return '$base — finishes after the $endLabel target';
  }

  /// Apply a previously computed [plan] (does not re-score).
  String? _applySpotInsertion(
    TouristSpot spot,
    SpotInsertionPlan plan, {
    bool deferRoadRefresh = false,
  }) {
    _ensureDayBuckets();
    final dayIndex = plan.dayIndex;
    if (dayIndex < 0 || dayIndex >= daySpotAssignments.length) {
      return 'Invalid day.';
    }
    if (!isSelected(spot)) {
      selectedSpots.add(spot);
    }
    _removeSpotFromAllDays(spot);
    final day = daySpotAssignments[dayIndex];
    final hotels = [for (final s in day) if (s.type == 'hotel') s];
    final attractions = [
      for (final s in day)
        if (s.type != 'hotel') s,
    ];
    final idx = plan.insertIndex.clamp(0, attractions.length);
    attractions.insert(idx, spot);
    daySpotAssignments[dayIndex] = [...attractions, ...hotels];
    // Keep smart order; don't let later corridor sorts undo it.
    _orderLockedDays.add(dayIndex);
    lastSpotInsertionPlan = plan;
    _afterDayStructureChanged(dayIndex, deferRoadRefresh: deferRoadRefresh);
    if (activeTravelDayIndex == dayIndex) {
      // Recalc remaining schedule without dropping stops for the 5PM target.
      recalculateDayFromNow(dayIndex, enforceDayEndDeadline: false);
    }
    if (plan.exceedsEndingTarget) {
      final endLabel = _fmtMinutesClock(dayEndMinutesFor(dayIndex));
      dayCapacityWarning =
          'Day ${dayIndex + 1} now finishes after the $endLabel target. '
          'You can keep the stop or remove one to finish earlier.';
      return '$assignSpotOvertimePrefix${plan.summary}. '
          'You can continue past that time.';
    }
    return '$assignSpotInfoPrefix${plan.summary}.';
  }

  int _firstMutableAttractionIndex(
    int dayIndex,
    List<TouristSpot> attractions,
  ) {
    if (attractions.isEmpty) return 0;
    if (activeTravelDayIndex != dayIndex) return 0;
    if (dayEndOvertimeEndedDays.contains(dayIndex)) {
      return attractions.length;
    }
    final now = DateTime.now();
    final nowMin = now.hour * 60 + now.minute;
    final timeline = dayTimeline(dayIndex);
    var idx = 0;
    for (final block in timeline) {
      if (block.kind != DayTimelineKind.visit || block.spot == null) continue;
      if (block.endMinutes <= nowMin) {
        idx++;
        continue;
      }
      break;
    }
    return idx.clamp(0, attractions.length);
  }

  double _insertionDetourKm({
    required int dayIndex,
    required TripPlace? origin,
    required List<TouristSpot> base,
    required int insertIndex,
    required TouristSpot spot,
  }) {
    final prevSpot = insertIndex > 0 ? base[insertIndex - 1] : null;
    final nextSpot =
        insertIndex < base.length ? base[insertIndex] : null;

    double legPrevNext;
    double legPrevNew;
    double legNewNext;

    if (prevSpot == null && nextSpot == null) {
      // Empty day: cost = origin → spot (+ soft end leg if last day).
      return _roadKmPlaceToSpot(origin, spot) ??
          _distanceFromTripStartKm(spot) ??
          0;
    }
    if (prevSpot == null) {
      legPrevNext = _roadKmPlaceToSpot(origin, nextSpot!) ?? 0;
      legPrevNew = _roadKmPlaceToSpot(origin, spot) ?? 0;
      legNewNext = _roadKmBetween(spot, nextSpot) ?? 0;
    } else if (nextSpot == null) {
      // Appending: cost is previous → new. Do not credit "return to end"
      // savings — that wrongly prefers backtracking spots at the tail.
      return _roadKmBetween(prevSpot, spot) ??
          _progressGapKm(prevSpot, spot) ??
          999;
    } else {
      legPrevNext = _roadKmBetween(prevSpot, nextSpot) ?? 0;
      legPrevNew = _roadKmBetween(prevSpot, spot) ?? 0;
      legNewNext = _roadKmBetween(spot, nextSpot) ?? 0;
    }
    var detour = legPrevNew + legNewNext - legPrevNext;
    if (detour < 0) detour = 0;
    // Reward inserts that sit between neighbors on the corridor.
    // (Append already returned; nextSpot is non-null here.)
    final progress = _routeProgressKm(spot);
    final prevP =
        prevSpot == null ? 0.0 : (_routeProgressKm(prevSpot) ?? progress);
    final nextP = _routeProgressKm(nextSpot) ?? progress;
    if (progress != null &&
        prevP != null &&
        nextP != null &&
        progress >= prevP - 0.5 &&
        progress <= nextP + 0.5) {
      detour *= 0.55;
    }
    return detour;
  }

  double? _progressGapKm(TouristSpot a, TouristSpot b) {
    final pa = _routeProgressKm(a);
    final pb = _routeProgressKm(b);
    if (pa != null && pb != null) return (pb - pa).abs();
    return spotDistanceKm(a, b);
  }

  double? _roadKmPlaceToSpot(TripPlace? from, TouristSpot to) {
    if (from == null) return _distanceFromTripStartKm(to);
    final fp = from.point;
    final lat = to.latitude;
    final lng = to.longitude;
    if (fp != null && lat != null && lng != null) {
      final cached = RoadTravelService.instance.cachedBetweenPoints(
        fp,
        LatLng(lat, lng),
        mode: transportMode,
      );
      if (cached != null && cached.isResolved) return cached.distanceKm;
    }
    return _travelKm(from, to);
  }

  /// Prefetch only origin↔spot and spot↔neighbors on the preferred day
  /// (plus next day for spill). Skips cache hits; runs in parallel.
  Future<void> _prefetchLegsForSmartInsertion(
    TouristSpot spot,
    int preferredDay,
  ) async {
    await _prefetchLegsForSmartInsertionBatch([spot], preferredDay);
  }

  Future<void> _prefetchLegsForSmartInsertionBatch(
    List<TouristSpot> spots,
    int preferredDay,
  ) async {
    if (spots.isEmpty) return;
    final roads = RoadTravelService.instance;
    final futures = <Future<void>>[];
    final dayCount = daySpotAssignments.length;
    if (dayCount < 1) return;
    final prefer = preferredDay.clamp(0, dayCount - 1);
    final daysToWarm = <int>{prefer};
    if (prefer + 1 < dayCount) daysToWarm.add(prefer + 1);

    void enqueue(LatLng from, LatLng to, {String? fromPlace, String? toPlace}) {
      final hit = roads.cachedBetweenPoints(from, to, mode: transportMode);
      if (hit != null) return;
      futures.add(
        roads.legBetweenPoints(
          from,
          to,
          mode: transportMode,
          fromPlace: fromPlace,
          toPlace: toPlace,
        ),
      );
    }

    for (final spot in spots) {
      final lat = spot.latitude;
      final lng = spot.longitude;
      if (lat == null || lng == null) continue;
      final spotPt = LatLng(lat, lng);

      for (final d in daysToWarm) {
        final origin = dayStartPlace(d);
        final op = origin?.point;
        if (op != null) {
          enqueue(
            op,
            spotPt,
            fromPlace: origin?.place,
            toPlace: spot.location,
          );
        }
        final attractions = [
          for (final s in daySpotAssignments[d])
            if (s.type != 'hotel' &&
                s.latitude != null &&
                s.longitude != null)
              s,
        ];
        for (final other in attractions) {
          enqueue(
            LatLng(other.latitude!, other.longitude!),
            spotPt,
            fromPlace: other.location,
            toPlace: spot.location,
          );
        }
      }
    }

    if (futures.isEmpty) return;
    // Cap parallel routing so Add Spot doesn't wait on a huge fan-out.
    const chunk = 8;
    for (var i = 0; i < futures.length; i += chunk) {
      final end = math.min(i + chunk, futures.length);
      await Future.wait(futures.sublist(i, end));
    }
  }

  /// Move [spot] from its current day to [toDayIndex].
  String? moveSpotToDay(TouristSpot spot, int toDayIndex) =>
      assignSpotToDay(spot, toDayIndex, enforceMunicipalityLimits: false);

  void removeSpotFromDay(TouristSpot spot, int dayIndex) {
    _ensureDayBuckets();
    if (dayIndex < 0 || dayIndex >= daySpotAssignments.length) return;
    daySpotAssignments[dayIndex].removeWhere((s) => s.name == spot.name);
    spotStartMinutesOverride.remove('$dayIndex|${spot.name}');
    if (_lockedEndSpotNames[dayIndex] == spot.name) {
      _lockedEndSpotNames.remove(dayIndex);
    }
    if (daySpotAssignments[dayIndex].isEmpty) {
      _endedDays.remove(dayIndex);
      _orderLockedDays.remove(dayIndex);
      _lockedEndSpotNames.remove(dayIndex);
      _trimAddedEmptyDays();
    }
    _afterDayStructureChanged(dayIndex);
  }

  void moveSpotWithinDay(int dayIndex, int oldIndex, int newIndex) {
    _ensureDayBuckets();
    if (dayIndex < 0 || dayIndex >= daySpotAssignments.length) return;
    final day = daySpotAssignments[dayIndex];
    if (oldIndex < 0 || oldIndex >= day.length) return;
    var target = newIndex;
    if (target > oldIndex) target -= 1;
    if (target < 0 || target >= day.length) return;
    final item = day.removeAt(oldIndex);
    day.insert(target, item);
    _orderLockedDays.add(dayIndex);
    _lockedEndSpotNames.remove(dayIndex);
    _afterDayStructureChanged(dayIndex);
  }

  /// After add / remove / reorder: refresh ≤30 min visits and road legs.
  void _afterDayStructureChanged(
    int dayIndex, {
    bool deferRoadRefresh = false,
  }) {
    _refillVisitDurations(dayIndex);
    _refreshPendingDestinationSuggestions();
    notifyListeners();
    if (!deferRoadRefresh) {
      _scheduleRoadRefresh(onlyDays: {dayIndex});
    }
  }

  void _scheduleRoadRefresh({Set<int>? onlyDays}) {
    unawaited(refreshRoadTravelEstimates(onlyDays: onlyDays));
  }

  Future<void> redistributeEvenly() => suggestRouteDayPlan();

  /// Fills travel days with road-accessible spots (no fixed spot count).
  /// Packs until each day can still reach the ending point by 5:00 PM.
  Future<void> suggestRouteDayPlan() async {
    loadingDayPlan = true;
    notifyListeners();
    try {
      spotStayMinutesOverride.clear();
      if (routeSuggestions.isEmpty && start != null && end != null) {
        await calculateRouteAndSuggestions();
      }

      final userDays = tripDays < 1 ? 1 : tripDays;
      final local = isLocalMunicipalityTrip;
      // Any start→end with 2+ LGUs on the road path diversifies municipalities.
      final multiTown = _routeHasMultipleMunicipalities;
      // Nearby-only ranking collapses a corridor trip into the start town.
      // Interest hard-filter runs inside [_suggestPlanCandidates] before rank.
      var pool = _suggestPlanCandidates(
        preferNearby: local && !multiTown,
      );
      final poolTowns = _municipalityKeysOf(pool);
      final diversify = multiTown || poolTowns.length > 1;

      final buckets = List.generate(userDays, (_) => <TouristSpot>[]);
      if (pool.isEmpty) {
        daySpotAssignments = buckets;
        selectedSpots.clear();
        _endedDays.clear();
        _clearOrderLocks();
        spotStartMinutesOverride.clear();
        _userDayCount = userDays;
        dayCapacityWarning = null;
        algorithmInsight = interests.isNotEmpty
            ? InterestMatching.noMatchMessage(interests)
            : local
                ? 'No suitable tourist spots found in ${start?.shortName ?? start?.name ?? 'this municipality'} yet.'
                : 'No suitable tourist spots found along this route yet.';
        suggestedStayByDay.clear();
        return;
      }

      // Prefetch road legs (including start/end) before time-based packing.
      await _prefetchEndLegsForPool(pool);
      if (diversify) {
        // Corridor order + round-robin so Day 1 is not stuck in the start LGU.
        pool = _roundRobinMunicipalities(_orderAlongRouteProgress(pool));
      } else {
        pool = await _orderSpotsByRoadFromStart(pool);
      }

      final packed = _packSpotsIntoSelectedDays(
        ordered: pool,
        days: userDays,
        diversifyMunicipalities: diversify,
        bandByRouteProgress: diversify && userDays > 1,
      );
      for (var d = 0; d < userDays; d++) {
        buckets[d] = diversify
            ? _orderAlongRouteProgress(packed[d])
            : await _orderSpotsByRoadFromStart(packed[d]);
      }

      daySpotAssignments = [
        for (final day in buckets) List<TouristSpot>.from(day),
      ];
      // Pack each day through 5:00 PM (max 30-min visits) before trimming.
      _fillDaysUntilDeadline();
      _rebalanceEarlyDaysTowardDeadline();
      // Drop trailing stops until every reserved end-leg day arrives by 5:00 PM.
      _trimDaysToReachEndByDeadline();
      _placeOvernightLodging();
      // Trim again if lodging edits changed the last attraction.
      _trimDaysToReachEndByDeadline();
      // Top up again if lodging freed time on a day.
      _fillDaysUntilDeadline();
      _rebalanceEarlyDaysTowardDeadline();
      _trimDaysToReachEndByDeadline();
      // Soft 5:00 PM target: auto-add evening stops only when hours are verified.
      _extendDaysPastTargetWithEveningActivities();
      for (var d = 0; d < daySpotAssignments.length; d++) {
        _refillVisitDurations(d);
      }
      _refreshPendingDestinationSuggestions();
      _endedDays.clear();
      _clearOrderLocks();
      spotStartMinutesOverride.clear();
      _userDayCount = userDays;

      selectedSpots
        ..clear()
        ..addAll([for (final d in daySpotAssignments) ...d]);

      showNearbyStays = true;
      showAllNearbyStays = false;
      await _refreshSuggestedStaysForDays();

      final placed = selectedSpots.where((s) => s.type != 'hotel').length;
      final areaLabel = local
          ? 'in ${start?.shortName.isNotEmpty == true ? start!.shortName : start!.name}'
          : 'along your route';
      dayCapacityWarning = null;
      final towns = <String>{
        for (final s in selectedSpots)
          if (s.type != 'hotel') normalizeMunicipalityName(s.location),
      }..removeWhere((t) => t.isEmpty);
      final earlyDays = <int>[];
      for (var d = 0; d < daySpotAssignments.length; d++) {
        final spare =
            _dayBudgetMinutes(d) - _dayPackedMinutesAtMaxVisits(d);
        if (spare >= 60) earlyDays.add(d + 1);
      }
      final earlyNote = earlyDays.isEmpty
          ? ''
          : ' Day${earlyDays.length == 1 ? '' : 's'} '
              '${earlyDays.join(', ')} finish earlier because no more suitable '
              'corridor destinations fit before 5:00 PM.';
      final interestNote = interests.isEmpty
          ? ''
          : ' Matched interests: ${interests.join(', ')}.';
      algorithmInsight = placed == 0
          ? (interests.isNotEmpty
              ? InterestMatching.noMatchMessage(interests)
              : null)
          : 'Suggested $placed destination${placed == 1 ? '' : 's'} $areaLabel '
              'for $userDays day${userDays == 1 ? '' : 's'} '
              '(each day 8:00 AM → 5:00 PM'
              '${_reservesEndLeg(userDays - 1) ? ', last day ends at your end point' : ''})'
              '${towns.length > 1 ? ' across ${towns.length} municipalities' : ''}. '
              'Stops use road travel and ≤$kMaxVisitMinutesPerSpot min visits '
              'to fill each day toward 5:00 PM.$interestNote$earlyNote';
      unawaited(_persistDraft());
      await refreshRoadTravelEstimates();
      // Auto-start every day so tourists do not tap Begin day per day.
      await beginAllDaysTravel();
    } finally {
      loadingDayPlan = false;
      notifyListeners();
    }
  }

  Future<void> _prefetchEndLegsForPool(List<TouristSpot> pool) async {
    final dest = _tripEndPoint();
    final origin = _plannedDayOriginPoint(0);
    if (dest == null && origin == null) return;
    final futures = <Future<void>>[];
    for (final s in pool) {
      final lat = s.latitude;
      final lng = s.longitude;
      if (lat == null || lng == null) continue;
      final pin = LatLng(lat, lng);
      if (origin != null) {
        futures.add(
          RoadTravelService.instance.legBetweenPoints(
            origin.point,
            pin,
            mode: transportMode,
            fromPlace: origin.place,
            toPlace: s.location,
          ),
        );
      }
      if (dest != null) {
        futures.add(
          RoadTravelService.instance.legBetweenPoints(
            pin,
            dest.point,
            mode: transportMode,
            fromPlace: s.location,
            toPlace: dest.place,
          ),
        );
      }
    }
    if (futures.isNotEmpty) await Future.wait(futures);
  }

  /// Firestore id of the generated plan. Finish updates this same document
  /// from draft to completed so an abandoned plan is not counted twice.
  String? draftTripId;

  /// One lodging per night in the town where that day ends.
  ///
  /// Constraint greedy: same municipality as the last stop, nightly rate at
  /// or under the budget share for that night, then the lowest rate. This is
  /// the practical choice for lodging (the full orienteering-plus-hotel
  /// problem is not solvable exactly at this size).
  void _placeOvernightLodging() {
    if (!needsAccommodation) return;
    // Nights are between days — never lodge after the final touring day.
    final lastTouring = (tripDays < 1 ? 1 : tripDays) - 1;
    final nightsToCover = math.min(nights, lastTouring);
    final perNight = budgetPhp <= 0
        ? 0
        : (budgetPhp / (nights < 1 ? 1 : nights) / math.max(1, (travelers + 1) ~/ 2))
            .floor();
    for (var d = 0; d < nightsToCover; d++) {
      final day = daySpotAssignments[d];
      if (day.isEmpty || day.any((s) => s.isHotel)) continue;
      // Prefer overnight before the trip end municipality on intermediate days.
      TouristSpot anchor = day.last;
      for (var i = day.length - 1; i >= 0; i--) {
        if (day[i].type == 'hotel') continue;
        if (_isTripEndMunicipalitySpot(day[i]) && d < lastTouring) continue;
        anchor = day[i];
        break;
      }
      if (_isTripEndMunicipalitySpot(anchor) && d < lastTouring) continue;
      final hotel = _cheapestLodging(anchor.location, perNight);
      if (hotel != null) day.add(hotel);
    }
  }

  TouristSpot? _cheapestLodging(String location, int maxNightly) {
    TouristSpot? best;
    var bestRate = 1 << 30;
    for (final spot in allSpots) {
      if (!spot.isHotel) continue;
      if (!_sameTown(spot.location, location)) continue;
      final rate = parsePesoAmountFromText(spot.priceRange)?.round() ?? 1500;
      if (maxNightly > 0 && rate > maxNightly) continue;
      if (rate < bestRate) {
        best = spot;
        bestRate = rate;
      }
    }
    return best;
  }

  bool _sameTown(String a, String b) {
    final left = normalizeMunicipalityName(a);
    final right = normalizeMunicipalityName(b);
    if (left.isEmpty || right.isEmpty) return false;
    return left == right || left.contains(right) || right.contains(left);
  }

  SavedTripPlan buildSavedPlan({
    required String id,
    required String status,
  }) {
    return SavedTripPlan(
      id: id,
      createdAt: DateTime.now(),
      startName: start?.name ?? '',
      endName: end?.name ?? '',
      arrivalDate: arrivalDate,
      departureDate: departureDate,
      tripDays: tripDays,
      travelers: travelers,
      transportMode: transportMode,
      budgetPhp: budgetPhp,
      estimatedTotalPhp: estimatedTotalPhp,
      daySpotNames: [
        for (final day in spotsByDay) [for (final spot in day) spot.name],
      ],
      routeType: routeDirection?.name ?? '',
      status: status,
    );
  }

  /// Restore a finished / draft plan into the wizard (Edit in planner).
  ///
  /// Lands on Assign days with the saved day spots intact. Route suggestions
  /// refresh without wiping the loaded itinerary.
  Future<void> loadFromSavedPlan(SavedTripPlan trip) async {
    draftTripId = trip.id;
    start = _municipalityForSavedName(trip.startName);
    end = _municipalityForSavedName(trip.endName);
    arrivalDate = trip.arrivalDate;
    departureDate = trip.departureDate;
    explicitDayCount = trip.tripDays < 1 ? 1 : trip.tripDays;
    _userDayCount = explicitDayCount!;
    travelers = trip.travelers < 1 ? 1 : trip.travelers;
    transportMode =
        trip.transportMode.trim().isEmpty ? 'Car' : trip.transportMode;
    if (trip.budgetPhp > 0) budgetPhp = trip.budgetPhp;
    if (trip.routeType == 'coastal' || trip.routeType == 'highland') {
      routeDirection = trip.routeType == 'coastal'
          ? RoadRouteDirection.coastal
          : RoadRouteDirection.highland;
    }

    final resolved = trip.resolveDays();
    selectedSpots
      ..clear()
      ..addAll([
        for (final day in resolved)
          for (final spot in day) spot,
      ]);
    final seen = <String>{};
    selectedSpots.retainWhere((s) => seen.add(s.name));

    daySpotAssignments = [
      for (final day in resolved) List<TouristSpot>.from(day),
    ];
    final days = tripDays < 1 ? 1 : tripDays;
    while (daySpotAssignments.length < days) {
      daySpotAssignments.add(<TouristSpot>[]);
    }
    if (daySpotAssignments.length > days) {
      daySpotAssignments = daySpotAssignments.sublist(0, days);
    }

    interests.clear();
    _seedInterestsFromSpots(selectedSpots);
    _interestsInitialized = true;
    _interestsTouchedByUser = true; // keep loaded plan interests stable
    spotStartMinutesOverride.clear();
    _endedDays.clear();
    _clearOrderLocks();
    suggestedStayByDay.clear();
    chosenStayByDay.clear();
    overnightStartConfirmedDays.clear();
    capturedDayStartByDay.clear();
    activeTravelDayIndex = -1;
    routeDeviationActive = false;
    liveScheduleNotice = null;
    algorithmInsight = null;
    dayCapacityWarning = null;

    step = TripWizardStep.itinerary;
    notifyListeners();
    await calculateRouteAndSuggestions();
    // Keep loaded spots even if the corridor refresh changes suggestion lists.
    _plannedRouteKey = _routeKey;
    await refreshRoadTravelEstimates();
    notifyListeners();
  }

  Municipality? _municipalityForSavedName(String name) {
    final needle = name.trim().toLowerCase();
    if (needle.isEmpty) return null;
    for (final m in municipalities) {
      final full = m.name.toLowerCase();
      final short = m.shortName.toLowerCase();
      if (full == needle || short == needle) return m;
      if (needle.contains(short) || short.contains(needle)) return m;
    }
    return null;
  }

  void _seedInterestsFromSpots(Iterable<TouristSpot> spots) {
    final cats = catalogSpotCategories();
    final byLower = {for (final c in cats) c.toLowerCase(): c};
    for (final spot in spots) {
      final t = spot.type.trim();
      if (t.isEmpty) continue;
      if (t.toLowerCase() == 'hotel') continue;
      final canon = byLower[t.toLowerCase()];
      if (canon != null) interests.add(canon);
    }
    if (interests.isEmpty && cats.isNotEmpty) {
      interests.add(cats.first);
    }
  }

  Future<void> _persistDraft() async {
    if (assignedSpotNames.isEmpty) return;
    draftTripId ??= 'draft_${DateTime.now().millisecondsSinceEpoch}';
    try {
      await SavedTripStore.instance.save(
        buildSavedPlan(
          id: draftTripId!,
          status: SavedTripPlan.statusDraft,
        ),
      );
    } catch (e) {
      debugPrint('Trip draft was not saved: $e');
    }
  }

  /// Towns on the driving path from start → end (road table preferred).
  ///
  /// Municipalities on the road path for the current start → end (any LGUs).
  /// Uses the road table + optional coastal/highland direction; falls back to
  /// [municipalitiesOnRoute] when the table has no path.
  List<Municipality> _tripCorridorMunicipalities() {
    final s = start;
    final e = end;
    if (s == null || e == null) return municipalitiesOnRoute;
    if (s.name.trim().toLowerCase() == e.name.trim().toLowerCase()) {
      return [s];
    }
    final byRoad = municipalitiesOnRoadBetween(
      s,
      e,
      direction: selectedRouteDirection,
    );
    if (byRoad != null && byRoad.isNotEmpty) return byRoad;
    if (municipalitiesOnRoute.isNotEmpty) return municipalitiesOnRoute;
    return [s, e];
  }

  /// True when [spot]'s municipality lies on the start → end road corridor.
  bool _spotOnTripCorridor(TouristSpot spot) {
    final corridor = _tripCorridorMunicipalities();
    if (corridor.isEmpty) return true;
    for (final m in corridor) {
      if (touristSpotBelongsToMunicipality(spot, m)) return true;
    }
    final spotIdx = roadTableIndexFor(spot.location);
    if (spotIdx == null) return false;
    for (final m in corridor) {
      final mi = roadTableIndexFor(m.name) ?? roadTableIndexFor(m.shortName);
      if (mi == spotIdx) return true;
    }
    return false;
  }

  /// Ordered candidate spots for Suggest plan (deduped).
  /// Road-corridor / nearby catalog only — not QR most-visited rankings.
  List<TouristSpot> _suggestPlanCandidates({required bool preferNearby}) {
    final seen = <String>{};
    final scored = <({TouristSpot spot, double nearKm, double routeKm})>[];
    final multiTown = _routeHasMultipleMunicipalities;

    void consider(TouristSpot spot, {required double routeKm}) {
      if (spot.type == 'hotel') return;
      if (spot.latitude == null || spot.longitude == null) return;
      // Interest gate before distance / popularity ranking.
      if (!InterestMatching.matches(spot, interests)) return;
      // Multi-town: keep only municipalities on this start→end road path.
      if (multiTown && !isLocalMunicipalityTrip && !_spotOnTripCorridor(spot)) {
        return;
      }
      if (!seen.add(spot.name)) return;
      scored.add((
        spot: spot,
        nearKm: _distanceFromTripStartKm(spot) ?? routeKm,
        routeKm: routeKm,
      ));
    }

    for (final r in routeSuggestions) {
      consider(r.spot, routeKm: r.distanceFromRouteKm);
    }
    if (isLocalMunicipalityTrip && start != null) {
      for (final spot in allSpots) {
        if (!touristSpotBelongsToMunicipality(spot, start!)) continue;
        consider(spot, routeKm: _distanceFromTripStartKm(spot) ?? 999);
      }
    } else if (multiTown) {
      for (final m in _tripCorridorMunicipalities()) {
        for (final spot in allSpots) {
          if (!touristSpotBelongsToMunicipality(spot, m)) continue;
          consider(
            spot,
            routeKm: _routeProgressKm(spot) ??
                _distanceFromTripStartKm(spot) ??
                999,
          );
        }
      }
    }

    scored.sort((a, b) {
      // After interest filter: relevance first, then geography, then rating.
      final byInterest =
          _interestScore(b.spot).compareTo(_interestScore(a.spot));
      if (byInterest != 0) return byInterest;
      final byNear = preferNearby
          ? a.nearKm.compareTo(b.nearKm)
          : a.routeKm.compareTo(b.routeKm);
      if (byNear != 0) return byNear;
      final byAlt = preferNearby
          ? a.routeKm.compareTo(b.routeKm)
          : a.nearKm.compareTo(b.nearKm);
      if (byAlt != 0) return byAlt;
      return b.spot.rating.compareTo(a.spot.rating);
    });

    final out = [for (final e in scored) e.spot];
    if (preferNearby && out.length > 1) {
      return _orderSpotsByProximityFromStart(out);
    }
    return out;
  }

  double? _distanceFromTripStartKm(TouristSpot spot) {
    final s = start;
    if (s == null) return null;
    final origin = getMunicipalityCoordinates(s);
    final lat = spot.latitude;
    final lng = spot.longitude;
    if (origin != null && lat != null && lng != null) {
      final cached = RoadTravelService.instance.cachedBetweenPoints(
        origin,
        LatLng(lat, lng),
        mode: transportMode,
      );
      if (cached != null && cached.isResolved) return cached.distanceKm;
    }
    if (origin == null || lat == null || lng == null) {
      return roadDistanceKmBetween(s.name, spot.location);
    }
    final road = roadDistanceKmBetween(s.name, spot.location);
    if (road != null && road > 0) return road;
    // Ranking-only fallback (not shown as itinerary road distance).
    return haversineDistanceKm(
          origin.latitude,
          origin.longitude,
          lat,
          lng,
        ) *
        1.25;
  }

  /// Greedy nearest-next order from the start municipality (road-aware).
  List<TouristSpot> _orderSpotsByProximityFromStart(List<TouristSpot> spots) {
    if (spots.length <= 1) return List<TouristSpot>.from(spots);
    final remaining = List<TouristSpot>.from(spots);
    final ordered = <TouristSpot>[];
    TouristSpot? prev;
    while (remaining.isNotEmpty) {
      var bestI = 0;
      var bestD = double.infinity;
      for (var i = 0; i < remaining.length; i++) {
        final spot = remaining[i];
        final d = prev == null
            ? (_distanceFromTripStartKm(spot) ?? 9999)
            : (_roadKmBetween(prev, spot) ?? 9999);
        if (d < bestD) {
          bestD = d;
          bestI = i;
        }
      }
      prev = remaining.removeAt(bestI);
      ordered.add(prev);
    }
    return ordered;
  }

  /// Same as proximity order but awaits road legs first when cache is cold.
  Future<List<TouristSpot>> _orderSpotsByRoadFromStart(
    List<TouristSpot> spots,
  ) async {
    if (spots.length <= 1) return List<TouristSpot>.from(spots);
    await RoadTravelService.instance.prefetchSpotLegs(
      stops: [
        for (final s in spots)
          (lat: s.latitude, lng: s.longitude, place: s.location),
      ],
      mode: transportMode,
    );
    // Also prefetch start municipality → each spot for first-hop ranking.
    final origin = start == null ? null : getMunicipalityCoordinates(start!);
    if (origin != null) {
      await Future.wait([
        for (final s in spots)
          if (s.latitude != null && s.longitude != null)
            RoadTravelService.instance.legBetweenPoints(
              origin,
              LatLng(s.latitude!, s.longitude!),
              mode: transportMode,
              fromPlace: start!.name,
              toPlace: s.location,
            ),
      ]);
    }
    return _orderSpotsByProximityFromStart(spots);
  }

  double? _roadKmBetween(TouristSpot a, TouristSpot b) {
    final cached = RoadTravelService.instance.cachedBetweenSpots(
      fromLat: a.latitude,
      fromLng: a.longitude,
      toLat: b.latitude,
      toLng: b.longitude,
      mode: transportMode,
    );
    if (cached != null && cached.isResolved) return cached.distanceKm;
    return spotDistanceKm(a, b);
  }

  /// Towns already used on any day except [exceptDay] (hotels ignored).
  Set<String> _townsClaimedByOtherDays(
    List<List<TouristSpot>> buckets,
    int exceptDay,
  ) {
    final claimed = <String>{};
    for (var d = 0; d < buckets.length; d++) {
      if (d == exceptDay) continue;
      for (final s in buckets[d]) {
        if (s.type == 'hotel') continue;
        final town = normalizeMunicipalityName(s.location);
        if (town.isNotEmpty) claimed.add(town);
      }
    }
    return claimed;
  }

  /// A municipality may appear on only one day of a multi-day plan.
  bool _townAllowedOnDay(
    List<List<TouristSpot>> buckets,
    int dayIndex,
    TouristSpot spot,
  ) {
    final town = normalizeMunicipalityName(spot.location);
    if (town.isEmpty) return true;
    return !_townsClaimedByOtherDays(buckets, dayIndex).contains(town);
  }

  bool get _routeHasMultipleMunicipalities {
    // Any start≠end pair: follow the road corridor between those LGUs.
    if (_tripCorridorMunicipalities().length > 1) return true;
    if (municipalitiesOnRoute.length > 1) return true;
    final s = start;
    final e = end;
    if (s == null || e == null) return false;
    return s.name.trim().toLowerCase() != e.name.trim().toLowerCase();
  }

  /// Distinct municipality keys among [spots] (hotels ignored).
  Set<String> _municipalityKeysOf(Iterable<TouristSpot> spots) {
    return {
      for (final s in spots)
        if (s.type != 'hotel') normalizeMunicipalityName(s.location),
    }..removeWhere((t) => t.isEmpty);
  }

  int _spotsInTownOnDay(List<TouristSpot> daySpots, String town) {
    if (town.isEmpty) return 0;
    return daySpots
        .where((s) => normalizeMunicipalityName(s.location) == town)
        .length;
  }

  /// Soft municipality ordering for the initial Suggest pack only.
  ///
  /// When [spreadFirst] is true and unused corridor towns remain, prefer a
  /// first stop in a new town before a 2nd+ stop in the current town. There
  /// is no hard max stops per municipality — later fill passes pack same-town
  /// stops until the 5:00 PM window is used.
  bool _underMunicipalityDayCap(
    List<TouristSpot> daySpots,
    TouristSpot spot, {
    required bool enforce,
    bool spreadFirst = false,
    Iterable<TouristSpot> remainingCandidates = const [],
  }) {
    if (!enforce) return true;
    if (!spreadFirst) return true;
    final town = normalizeMunicipalityName(spot.location);
    if (town.isEmpty) return true;
    final same = _spotsInTownOnDay(daySpots, town);
    if (same < 1) return true;

    final used = <String>{
      for (final s in daySpots)
        if (s.type != 'hotel') normalizeMunicipalityName(s.location),
    }..removeWhere((t) => t.isEmpty);
    final hasUnusedTown = remainingCandidates.any((s) {
      if (s.type == 'hotel') return false;
      final t = normalizeMunicipalityName(s.location);
      return t.isNotEmpty && !used.contains(t);
    });
    // Still towns left to seed → take those before another stop here.
    return !hasUnusedTown;
  }

  /// Pack spots into [days] using visit + road travel + final leg to end.
  ///
  /// No fixed spot count. A stop is added only when the full day (including
  /// travel to the ending point by 5:00 PM) still fits. Multi-day plans keep
  /// each municipality on a single day; same-town stops may fill the clock.
  List<List<TouristSpot>> _packSpotsIntoSelectedDays({
    required List<TouristSpot> ordered,
    required int days,
    bool diversifyMunicipalities = false,
    bool bandByRouteProgress = false,
  }) {
    final n = days < 1 ? 1 : days;
    final buckets = List.generate(n, (_) => <TouristSpot>[]);
    if (ordered.isEmpty) return buckets;
    if (bandByRouteProgress && n > 1) {
      return _packSpotsByRouteProgressBands(
        ordered: ordered,
        days: n,
        diversifyMunicipalities: diversifyMunicipalities,
      );
    }

    // Suggest packing uses the planned corridor origin (municipality /
    // previous-day last stop), not live GPS — so future days still progress
    // along the route. Live GPS is applied in timelines / road estimates.
    ({LatLng point, String place})? originFor(int dayIndex) {
      if (dayIndex <= 0) {
        final o = _plannedDayOriginPoint(0);
        return o == null ? null : (point: o.point, place: o.place);
      }
      final prev = buckets[dayIndex - 1];
      for (var i = prev.length - 1; i >= 0; i--) {
        final s = prev[i];
        if (s.type == 'hotel') continue;
        final lat = s.latitude;
        final lng = s.longitude;
        if (lat == null || lng == null) continue;
        return (point: LatLng(lat, lng), place: s.location);
      }
      final o = _plannedDayOriginPoint(0);
      return o == null ? null : (point: o.point, place: o.place);
    }

    bool fits(int dayIndex, List<TouristSpot> daySpots) {
      return _dayPlanFits(
        dayIndex,
        daySpots,
        originOverride: originFor(dayIndex),
      );
    }

    final ranked = diversifyMunicipalities
        ? _roundRobinMunicipalities(_orderAlongRouteProgress(ordered))
        : ordered;

    void packPass({required bool spreadFirst}) {
      var fillFrom = 0;
      for (final spot in ranked) {
        if (spot.type == 'hotel') continue;
        if (buckets.any((day) => day.any((s) => s.name == spot.name))) {
          continue;
        }
        var placed = false;
        for (var d = fillFrom; d < n; d++) {
          if (n > 1 && !_townAllowedOnDay(buckets, d, spot)) continue;
          if (!_underMunicipalityDayCap(
            buckets[d],
            spot,
            enforce: diversifyMunicipalities,
            spreadFirst: diversifyMunicipalities && spreadFirst,
            remainingCandidates: ranked.where(
              (s) => !buckets.any((day) => day.any((x) => x.name == s.name)),
            ),
          )) {
            continue;
          }
          if (!_isForwardAlongRoute(buckets[d], spot)) continue;
          final trial = [...buckets[d], spot];
          if (fits(d, trial)) {
            buckets[d].add(spot);
            fillFrom = d;
            placed = true;
            break;
          }
        }
        if (!placed) continue;
      }
    }

    // Pass 1: seed municipalities. Pass 2: same-town fill through 5:00 PM.
    packPass(spreadFirst: true);
    packPass(spreadFirst: false);
    return buckets;
  }

  /// Avoid large backtracks when appending [spot] to [daySpots].
  bool _isForwardAlongRoute(List<TouristSpot> daySpots, TouristSpot spot) {
    TouristSpot? last;
    for (var i = daySpots.length - 1; i >= 0; i--) {
      if (daySpots[i].type == 'hotel') continue;
      last = daySpots[i];
      break;
    }
    if (last == null) return true;
    final prev = _routeProgressKm(last) ?? _distanceFromTripStartKm(last);
    final next = _routeProgressKm(spot) ?? _distanceFromTripStartKm(spot);
    if (prev == null || next == null) return true;
    // Allow small GPS/table noise; block clear reverse hops.
    return next >= prev - 3.0;
  }


  /// True when [spot] belongs to the trip's selected ending municipality.
  bool _isTripEndMunicipalitySpot(TouristSpot spot) {
    final e = end;
    if (e == null) return false;
    return touristSpotBelongsToMunicipality(spot, e);
  }

  /// Multi-day corridor pack: progress continuously along any start→end path.
  ///
  /// Soft town bands keep days from racing to the end. One municipality per
  /// day is preferred when practical; nearby towns may share a day when they
  /// fit. Town exclusivity across days; end-municipality only on the last day.
  /// No fixed max stops per municipality — schedule fit decides.
  List<List<TouristSpot>> _packSpotsByRouteProgressBands({
    required List<TouristSpot> ordered,
    required int days,
    bool diversifyMunicipalities = false,
  }) {
    final n = days < 1 ? 1 : days;
    final buckets = List.generate(n, (_) => <TouristSpot>[]);
    final attractions = [
      for (final s in ordered)
        if (s.type != 'hotel') s,
    ];
    if (attractions.isEmpty) return buckets;

    final progressOf = <String, double>{};
    var maxProgress = 0.0;
    for (final s in attractions) {
      final p = _routeProgressKm(s) ?? _distanceFromTripStartKm(s) ?? 0.0;
      progressOf[s.name] = p;
      if (p > maxProgress) maxProgress = p;
    }
    if (maxProgress < 1) maxProgress = 1;

    ({LatLng point, String place})? originFor(int dayIndex) {
      if (dayIndex <= 0) {
        final o = _plannedDayOriginPoint(0);
        return o == null ? null : (point: o.point, place: o.place);
      }
      final prev = buckets[dayIndex - 1];
      for (var i = prev.length - 1; i >= 0; i--) {
        final s = prev[i];
        if (s.type == 'hotel') continue;
        final lat = s.latitude;
        final lng = s.longitude;
        if (lat == null || lng == null) continue;
        return (point: LatLng(lat, lng), place: s.location);
      }
      final o = _plannedDayOriginPoint(0);
      return o == null ? null : (point: o.point, place: o.place);
    }

    bool fits(int dayIndex, List<TouristSpot> daySpots) {
      return _dayPlanFits(
        dayIndex,
        daySpots,
        originOverride: originFor(dayIndex),
      );
    }

    final townProgressSum = <String, double>{};
    final townProgressCount = <String, int>{};
    for (final spot in attractions) {
      final town = normalizeMunicipalityName(spot.location);
      if (town.isEmpty) continue;
      final p = progressOf[spot.name] ?? 0.0;
      townProgressSum[town] = (townProgressSum[town] ?? 0) + p;
      townProgressCount[town] = (townProgressCount[town] ?? 0) + 1;
    }
    final townsSorted = townProgressSum.keys.toList()
      ..sort((a, b) {
        final avgA = townProgressSum[a]! / townProgressCount[a]!;
        final avgB = townProgressSum[b]! / townProgressCount[b]!;
        return avgA.compareTo(avgB);
      });

    final townPreferredDay = <String, int>{};
    final endTowns = <String>{};
    for (final town in townsSorted) {
      final sample = attractions.firstWhere(
        (s) => normalizeMunicipalityName(s.location) == town,
        orElse: () => attractions.first,
      );
      if (_isTripEndMunicipalitySpot(sample)) endTowns.add(town);
    }
    final nonEndTowns = [
      for (final t in townsSorted)
        if (!endTowns.contains(t)) t,
    ];
    // Prefer ~1 municipality per day when there are enough towns; allow denser
    // bands only when towns outnumber early travel days.
    final bandDays = n <= 1 ? 1 : (endTowns.isEmpty ? n : n - 1);
    final chunkSizes = _evenChunkSizes(
      nonEndTowns.length,
      bandDays,
      minPerPart: 1,
    );
    var cursor = 0;
    for (var d = 0; d < bandDays; d++) {
      final take = d < chunkSizes.length ? chunkSizes[d] : 0;
      for (var k = 0; k < take && cursor < nonEndTowns.length; k++) {
        townPreferredDay[nonEndTowns[cursor++]] = d;
      }
    }
    for (final town in endTowns) {
      townPreferredDay[town] = n - 1;
    }

    int preferredDayFor(TouristSpot spot) {
      if (_isTripEndMunicipalitySpot(spot)) return n - 1;
      final town = normalizeMunicipalityName(spot.location);
      if (town.isNotEmpty && townPreferredDay.containsKey(town)) {
        return townPreferredDay[town]!;
      }
      final p = progressOf[spot.name] ?? 0.0;
      final frac = (p / maxProgress).clamp(0.0, 0.999999);
      return (frac * n).floor().clamp(0, n - 1);
    }

    bool alreadyPlaced(TouristSpot spot) =>
        buckets.any((day) => day.any((s) => s.name == spot.name));

    Iterable<TouristSpot> unplaced() =>
        attractions.where((s) => !alreadyPlaced(s));

    int attractionCount(int dayIndex) => buckets[dayIndex]
        .where((s) => s.type != 'hotel')
        .length;

    Set<String> dayTowns(int dayIndex) => _municipalityKeysOf(buckets[dayIndex]);

    /// Towns still available for [dayIndex]'s preferred band (unplaced).
    Set<String> unplacedTownsForDay(int dayIndex) {
      return {
        for (final s in unplaced())
          if (preferredDayFor(s) == dayIndex &&
              (!_isTripEndMunicipalitySpot(s) || dayIndex == n - 1))
            normalizeMunicipalityName(s.location),
      }..removeWhere((t) => t.isEmpty);
    }

    void fillDay({
      required int dayIndex,
      required bool spreadFirst,
      required int minPrefer,
      required int maxPrefer,
      int? maxNewMunicipalities,
    }) {
      var newTownsAdded = 0;
      var guard = 0;
      while (guard++ < 100) {
        final remaining = unplaced().toList();
        if (remaining.isEmpty) break;

        var candidates = _orderAlongRouteProgress([
          for (final s in remaining)
            if (!_isTripEndMunicipalitySpot(s) || dayIndex == n - 1) s,
        ]);
        candidates = [
          for (final s in candidates)
            if (preferredDayFor(s) >= minPrefer &&
                preferredDayFor(s) <= maxPrefer)
              s,
        ];
        if (diversifyMunicipalities) {
          candidates = _roundRobinMunicipalities(candidates);
        }

        TouristSpot? chosen;
        for (final spot in candidates) {
          if (alreadyPlaced(spot)) continue;
          if (_isTripEndMunicipalitySpot(spot) && dayIndex < n - 1) continue;
          if (!_townAllowedOnDay(buckets, dayIndex, spot)) continue;
          if (!_underMunicipalityDayCap(
            buckets[dayIndex],
            spot,
            enforce: diversifyMunicipalities,
            spreadFirst: diversifyMunicipalities && spreadFirst,
            remainingCandidates: candidates.where((s) => !alreadyPlaced(s)),
          )) {
            continue;
          }
          if (!_isForwardAlongRoute(buckets[dayIndex], spot)) continue;
          final trial = [...buckets[dayIndex], spot];
          if (!fits(dayIndex, trial)) continue;

          final town = normalizeMunicipalityName(spot.location);
          final isNewTown =
              town.isNotEmpty && !dayTowns(dayIndex).contains(town);
          if (maxNewMunicipalities != null &&
              isNewTown &&
              newTownsAdded >= maxNewMunicipalities) {
            continue;
          }
          chosen = spot;
          if (isNewTown) newTownsAdded++;
          break;
        }
        if (chosen == null) break;
        buckets[dayIndex].add(chosen);
      }
    }

    // Pass 1: each day fills its own town band (same-town OK through 5:00 PM).
    for (var d = 0; d < n; d++) {
      fillDay(
        dayIndex: d,
        spreadFirst: true,
        minPrefer: d,
        maxPrefer: d,
      );
      fillDay(
        dayIndex: d,
        spreadFirst: false,
        minPrefer: d,
        maxPrefer: d,
      );
    }

    // Pass 2: rescue empty middle days from their own remaining band first.
    for (var d = 0; d < n; d++) {
      if (attractionCount(d) > 0) continue;
      fillDay(
        dayIndex: d,
        spreadFirst: true,
        minPrefer: d,
        maxPrefer: d,
      );
      fillDay(
        dayIndex: d,
        spreadFirst: false,
        minPrefer: d,
        maxPrefer: d,
      );
    }

    // Pass 3: still-empty day may take one adjacent band without stripping
    // the neighbor bare (avoids blank days, not multi-LGU forcing).
    for (var d = 0; d < n - 1; d++) {
      if (attractionCount(d) > 0) continue;
      final nextTowns = unplacedTownsForDay(d + 1);
      if (nextTowns.isEmpty) continue;
      if (attractionCount(d + 1) == 0 && nextTowns.length <= 1) continue;
      fillDay(
        dayIndex: d,
        spreadFirst: true,
        minPrefer: d + 1,
        maxPrefer: d + 1,
        maxNewMunicipalities: 1,
      );
      fillDay(
        dayIndex: d,
        spreadFirst: false,
        minPrefer: d + 1,
        maxPrefer: d + 1,
        maxNewMunicipalities: 1,
      );
    }

    // Pass 4: leftover schedule time — own band first; last day may also take
    // leftover earlier-corridor spots so it is not stuck with only end stops.
    for (var d = 0; d < n; d++) {
      fillDay(
        dayIndex: d,
        spreadFirst: false,
        minPrefer: d,
        maxPrefer: d,
      );
      if (d == n - 1) {
        fillDay(
          dayIndex: d,
          spreadFirst: true,
          minPrefer: 0,
          maxPrefer: n - 1,
        );
        fillDay(
          dayIndex: d,
          spreadFirst: false,
          minPrefer: 0,
          maxPrefer: n - 1,
        );
      }
    }

    return buckets;
  }

  /// Split [total] items into [parts] contiguous chunks as evenly as possible.
  List<int> _evenChunkSizes(int total, int parts, {int minPerPart = 1}) {
    final p = parts < 1 ? 1 : parts;
    if (total <= 0) return List.filled(p, 0);
    final minWant = minPerPart < 1 ? 1 : minPerPart;
    if (minWant > 1 && total >= p * minWant) {
      final sizes = List.filled(p, minWant);
      var left = total - (p * minWant);
      var i = 0;
      while (left > 0) {
        sizes[i % p]++;
        left--;
        i++;
      }
      return sizes;
    }
    final base = total ~/ p;
    final rem = total % p;
    return [for (var i = 0; i < p; i++) base + (i < rem ? 1 : 0)];
  }

  /// Order by distance along the start→end road corridor.
  List<TouristSpot> _orderAlongRouteProgress(List<TouristSpot> spots) {
    final copy = List<TouristSpot>.from(spots);
    copy.sort((a, b) {
      final da = _routeProgressKm(a) ?? _distanceFromTripStartKm(a) ?? 9999;
      final db = _routeProgressKm(b) ?? _distanceFromTripStartKm(b) ?? 9999;
      final byProgress = da.compareTo(db);
      if (byProgress != 0) return byProgress;
      return a.name.compareTo(b.name);
    });
    return copy;
  }

  /// Take one stop per municipality in corridor order, then repeat.
  List<TouristSpot> _roundRobinMunicipalities(List<TouristSpot> ranked) {
    if (ranked.length <= 2) return List<TouristSpot>.from(ranked);
    final queues = <String, List<TouristSpot>>{};
    final townOrder = <String>[];
    for (final spot in ranked) {
      final town = normalizeMunicipalityName(spot.location);
      final key = town.isEmpty ? '_other' : town;
      if (!queues.containsKey(key)) {
        queues[key] = [];
        townOrder.add(key);
      }
      queues[key]!.add(spot);
    }
    if (townOrder.length <= 1) return List<TouristSpot>.from(ranked);

    final out = <TouristSpot>[];
    var guard = 0;
    while (out.length < ranked.length && guard < ranked.length * 3) {
      guard++;
      var added = false;
      for (final town in townOrder) {
        final q = queues[town];
        if (q == null || q.isEmpty) continue;
        out.add(q.removeAt(0));
        added = true;
      }
      if (!added) break;
    }
    return out;
  }

  /// True when [daySpots] finish by the day-end target (default 5:00 PM),
  /// including the end-leg on the last day.
  ///
  /// Packing uses max visit length ([kMaxVisitMinutesPerSpot]) so the day can
  /// be filled through the afternoon instead of ending mid-morning on short
  /// base stays. Pass [endMinutesOverride] (e.g. evening horizon) when checking
  /// auto-extensions past the 5:00 PM *target*.
  bool _dayPlanFits(
    int dayIndex,
    List<TouristSpot> daySpots, {
    ({LatLng point, String place})? originOverride,
    bool useMaxVisits = true,
    int? endMinutesOverride,
  }) {
    // Empty day still "fits" so trim can clear overpacked stops; the direct
    // origin → end leg is always kept in routing/timeline separately.
    if (daySpots.isEmpty) return true;
    final startMin = dayStartMinutesFor(dayIndex);
    final endMin = endMinutesOverride ?? dayEndMinutesFor(dayIndex);
    final budget = (endMin - startMin).clamp(60, 14 * 60);
    final origin = originOverride ??
        () {
          final o = _dayOriginPoint(dayIndex);
          return o == null ? null : (point: o.point, place: o.place);
        }();
    final dest =
        _reservesEndLeg(dayIndex) ? _tripEndPoint() : null;
    final minutes = estimatePackedDayMinutes(
      spots: daySpots,
      transportMode: transportMode,
      travelers: travelers,
      dayOrigin: origin?.point,
      dayOriginPlace: origin?.place,
      dayDestination: dest?.point,
      dayDestinationPlace: dest?.place,
      forceVisitMinutes: useMaxVisits ? kMaxVisitMinutesPerSpot : null,
    );
    return minutes <= budget;
  }

  int _dayBudgetMinutes(int dayIndex) {
    final startMin = dayStartMinutesFor(dayIndex);
    return (dayEndMinutesFor(dayIndex) - startMin).clamp(60, 14 * 60);
  }

  int _dayPackedMinutesAtMaxVisits(
    int dayIndex, {
    List<TouristSpot>? spotsOverride,
    ({LatLng point, String place})? originOverride,
  }) {
    final attractions = spotsOverride ??
        [
          for (final s in daySpotAssignments[dayIndex])
            if (s.type != 'hotel') s,
        ];
    final origin = originOverride ??
        () {
          final o = _dayOriginPoint(dayIndex);
          return o == null ? null : (point: o.point, place: o.place);
        }();
    final dest = _reservesEndLeg(dayIndex) ? _tripEndPoint() : null;
    return estimatePackedDayMinutes(
      spots: attractions,
      transportMode: transportMode,
      travelers: travelers,
      dayOrigin: origin?.point,
      dayOriginPlace: origin?.place,
      dayDestination: dest?.point,
      dayDestinationPlace: dest?.place,
      forceVisitMinutes: kMaxVisitMinutesPerSpot,
    );
  }

  bool get _isPrivateRoadTransport {
    final m = transportMode.trim().toLowerCase();
    return m == 'car' || m == 'motorcycle';
  }

  /// Keep adding suitable corridor stops until each day is full through 5:00 PM.
  /// Prefers same-municipality / nearby stops; no fixed max stops per day.
  void _fillDaysUntilDeadline() {
    for (var d = 0; d < daySpotAssignments.length; d++) {
      var guard = 0;
      final maxGuard = _isPrivateRoadTransport ? 120 : 80;
      while (guard++ < maxGuard) {
        final budget = _dayBudgetMinutes(d);
        final load = _dayPackedMinutesAtMaxVisits(d);
        // Need room for another ~visit + travel hop (≤30 min visit).
        final minSpare = _isPrivateRoadTransport ? 25 : 35;
        if (budget - load < minSpare) break;
        final next = _nextSpotToFillDayUntilDeadline(d);
        if (next == null) break;
        final day = daySpotAssignments[d];
        final hotels = [for (final s in day) if (s.type == 'hotel') s];
        final attractions = [
          for (final s in day)
            if (s.type != 'hotel') s,
          next,
        ];
        daySpotAssignments[d] = [
          ..._orderAlongRouteProgress(attractions),
          ...hotels,
        ];
        if (!selectedSpots.any((s) => s.name == next.name)) {
          selectedSpots.add(next);
        }
      }
    }
  }

  /// When an early Car/Moto day still ends well before 5:00 PM because the
  /// start LGU has almost no corridor stock, pull surplus attractions from
  /// later days (keeping ≥1 attraction on the donor day).
  void _rebalanceEarlyDaysTowardDeadline() {
    if (!_isPrivateRoadTransport) return;
    if (daySpotAssignments.length < 2) return;
    for (var d = 0; d < daySpotAssignments.length - 1; d++) {
      var guard = 0;
      while (guard++ < 40) {
        final spare =
            _dayBudgetMinutes(d) - _dayPackedMinutesAtMaxVisits(d);
        if (spare < 90) break;

        TouristSpot? stolen;
        var fromDay = -1;
        for (var later = daySpotAssignments.length - 1; later > d; later--) {
          final attractions = [
            for (final s in daySpotAssignments[later])
              if (s.type != 'hotel') s,
          ];
          if (attractions.length <= 1) continue;
          attractions.sort((a, b) {
            final pa =
                _routeProgressKm(a) ?? _distanceFromTripStartKm(a) ?? 9999;
            final pb =
                _routeProgressKm(b) ?? _distanceFromTripStartKm(b) ?? 9999;
            return pa.compareTo(pb);
          });
          for (final candidate in attractions) {
            final trial = [
              for (final s in daySpotAssignments[d])
                if (s.type != 'hotel') s,
              candidate,
            ];
            if (!_dayPlanFits(d, trial, useMaxVisits: true)) continue;
            stolen = candidate;
            fromDay = later;
            break;
          }
          if (stolen != null) break;
        }
        if (stolen == null || fromDay < 0) break;

        daySpotAssignments[fromDay]
            .removeWhere((s) => s.name == stolen!.name);
        final hotels = [
          for (final s in daySpotAssignments[d])
            if (s.type == 'hotel') s,
        ];
        final attractions = [
          for (final s in daySpotAssignments[d])
            if (s.type != 'hotel') s,
          stolen,
        ];
        daySpotAssignments[d] = [
          ..._orderAlongRouteProgress(attractions),
          ...hotels,
        ];
      }
    }
  }

  /// True when [spot] lies inside this day's corridor span (same-town top-ups
  /// and nearby forward stops while filling toward 5:00 PM).
  bool _spotWithinDayProgressBand(
    List<TouristSpot> daySpots,
    TouristSpot spot, {
    bool sameTown = false,
  }) {
    if (daySpots.isEmpty) return true;
    final progresses = <double>[];
    for (final s in daySpots) {
      final p = _routeProgressKm(s) ?? _distanceFromTripStartKm(s);
      if (p != null) progresses.add(p);
    }
    final next = _routeProgressKm(spot) ?? _distanceFromTripStartKm(spot);
    if (progresses.isEmpty || next == null) {
      return _isForwardAlongRoute(daySpots, spot);
    }
    progresses.sort();
    final minP = progresses.first;
    final maxP = progresses.last;
    // Same-town top-up may sit slightly earlier than the day's latest stop.
    if (sameTown) {
      return next >= minP - 8.0 && next <= maxP + 8.0;
    }
    final slack = _isPrivateRoadTransport ? 28.0 : 12.0;
    return next >= minP - 5.0 && next <= maxP + slack;
  }

  TouristSpot? _nextSpotToFillDayUntilDeadline(int dayIndex) {
    final assigned = {
      for (final day in daySpotAssignments)
        for (final s in day) s.name,
    };
    final daySpots = [
      for (final s in daySpotAssignments[dayIndex])
        if (s.type != 'hotel') s,
    ];
    final dayTowns = _municipalityKeysOf(daySpots);
    final spare =
        _dayBudgetMinutes(dayIndex) - _dayPackedMinutesAtMaxVisits(dayIndex);
    final isLastDay = dayIndex >= daySpotAssignments.length - 1;
    // Borrow from later-day towns only when this day still ends well early.
    final borrowLaterTowns = spare >= (_isPrivateRoadTransport ? 50 : 70);
    final laterDayMinSpots = 1;
    final laterDaysHaveContent = isLastDay ||
        [
          for (var i = dayIndex + 1; i < daySpotAssignments.length; i++) i,
        ].every(
          (i) => daySpotAssignments[i].where((s) => s.type != 'hotel').length >=
              laterDayMinSpots,
        );

    // Prefer current-day municipalities first (nearest / forward), then new
    // nearby towns — no fixed max stops per municipality.
    final pool = _orderAlongRouteProgress(
      _suggestPlanCandidates(preferNearby: isLocalMunicipalityTrip),
    )..sort((a, b) {
        final ta = normalizeMunicipalityName(a.location);
        final tb = normalizeMunicipalityName(b.location);
        final aSame = dayTowns.contains(ta) ? 0 : 1;
        final bSame = dayTowns.contains(tb) ? 0 : 1;
        if (aSame != bSame) return aSame.compareTo(bSame);
        final pa = _routeProgressKm(a) ?? _distanceFromTripStartKm(a) ?? 9999;
        final pb = _routeProgressKm(b) ?? _distanceFromTripStartKm(b) ?? 9999;
        return pa.compareTo(pb);
      });

    TouristSpot? pick({
      required bool requireNewTown,
      bool ignoreTownExclusivity = false,
      bool allowEndTown = false,
    }) {
      for (final spot in pool) {
        if (assigned.contains(spot.name)) continue;
        if (spot.type == 'hotel') continue;
        // Never fill the day with a spot that failed the interest filter.
        if (!InterestMatching.matches(spot, interests)) continue;
        if (!_spotOnTripCorridor(spot) && !isLocalMunicipalityTrip) continue;
        if (_isTripEndMunicipalitySpot(spot) &&
            dayIndex < daySpotAssignments.length - 1 &&
            !allowEndTown) {
          continue;
        }
        if (!ignoreTownExclusivity &&
            tripDays > 1 &&
            !_townAllowedOnDay(daySpotAssignments, dayIndex, spot)) {
          continue;
        }
        final town = normalizeMunicipalityName(spot.location);
        final isNew = town.isNotEmpty && !dayTowns.contains(town);
        if (requireNewTown && !isNew) continue;
        if (!requireNewTown && isNew) continue;
        final okProgress = isNew
            ? _isForwardAlongRoute(daySpots, spot)
            : _spotWithinDayProgressBand(daySpots, spot, sameTown: true);
        if (!okProgress) continue;
        final trial = [...daySpots, spot];
        if (!_dayPlanFits(dayIndex, trial, useMaxVisits: true)) continue;
        return spot;
      }
      return null;
    }

    // 1) Same municipality (unlimited while it fits).
    // 2) Nearby new corridor towns still free for this day.
    // 3) If clock is still open, carefully borrow forward / last-day towns.
    return pick(requireNewTown: false) ??
        pick(requireNewTown: true) ??
        (borrowLaterTowns && laterDaysHaveContent
            ? pick(
                requireNewTown: true,
                ignoreTownExclusivity: true,
                allowEndTown: isLastDay || spare >= 90,
              )
            : null) ??
        (borrowLaterTowns && isLastDay
            ? pick(requireNewTown: false, ignoreTownExclusivity: true)
            : null) ??
        (borrowLaterTowns && isLastDay && spare >= 70
            ? pick(
                requireNewTown: true,
                ignoreTownExclusivity: true,
                allowEndTown: true,
              )
            : null);
  }

  /// Soft 5:00 PM target: when a day still finishes at/before the target and
  /// the evening horizon has spare time, append nearby interest-matched stops
  /// that have *verified* operating hours and are open at the estimated ETA.
  /// Does nothing when hours cannot be verified or no suitable stop fits.
  /// Suggest already runs this; exposed for tests and manual re-pack.
  void extendItineraryWithEveningActivities() {
    _extendDaysPastTargetWithEveningActivities();
    for (var d = 0; d < daySpotAssignments.length; d++) {
      _refillVisitDurations(d);
    }
    notifyListeners();
  }

  void _extendDaysPastTargetWithEveningActivities() {
    for (var d = 0; d < daySpotAssignments.length; d++) {
      var guard = 0;
      final maxGuard = _isPrivateRoadTransport ? 40 : 24;
      while (guard++ < maxGuard) {
        final targetEnd = dayEndMinutesFor(d);
        final startMin = dayStartMinutesFor(d);
        final loadToTarget = _dayPackedMinutesAtMaxVisits(d);
        final targetBudget = (targetEnd - startMin).clamp(60, 14 * 60);
        // Only extend when the day would otherwise end at/before the target.
        if (loadToTarget > targetBudget) break;

        final eveningBudget =
            (kEveningHorizonMinutes - startMin).clamp(60, 16 * 60);
        final minSpare = _isPrivateRoadTransport ? 30 : 40;
        if (eveningBudget - loadToTarget < minSpare) break;

        final next = _nextEveningSpotToExtendDay(d);
        if (next == null) break;

        final day = daySpotAssignments[d];
        final hotels = [for (final s in day) if (s.type == 'hotel') s];
        final attractions = [
          for (final s in day)
            if (s.type != 'hotel') s,
        ];
        // Append after the last attraction so ETA/hours stay valid (no reorder
        // that would pull an evening stop into midday).
        daySpotAssignments[d] = [...attractions, next, ...hotels];
        if (!selectedSpots.any((s) => s.name == next.name)) {
          selectedSpots.add(next);
        }

        // Keep the planned day-end in sync with the extended schedule so trim /
        // refill / ETA use the real arrival (still capped at evening horizon).
        final packed = _dayPackedMinutesAtMaxVisits(d);
        final plannedArrival = startMin + packed;
        if (plannedArrival > targetEnd) {
          dayEndMinutesByDay[d] =
              plannedArrival.clamp(targetEnd, kEveningHorizonMinutes);
        }
      }
    }
  }

  /// Estimated arrival (minutes from midnight) at [spot] if appended after
  /// [daySpots] on [dayIndex] (includes travel + arrival buffer, not the visit).
  int? _estimatedArrivalIfAppended(
    int dayIndex,
    List<TouristSpot> daySpots,
    TouristSpot spot,
  ) {
    final startMin = dayStartMinutesFor(dayIndex);
    final origin = _dayOriginPoint(dayIndex);
    if (daySpots.isEmpty) {
      if (origin == null ||
          spot.latitude == null ||
          spot.longitude == null) {
        return startMin;
      }
      final travel = estimatePackedDayMinutes(
        spots: const [],
        transportMode: transportMode,
        travelers: travelers,
        dayOrigin: origin.point,
        dayOriginPlace: origin.place,
        dayDestination: LatLng(spot.latitude!, spot.longitude!),
        dayDestinationPlace: spot.location,
      );
      return startMin + travel + kArrivalBufferMinutes;
    }

    final loadWithoutEnd = estimatePackedDayMinutes(
      spots: daySpots,
      transportMode: transportMode,
      travelers: travelers,
      dayOrigin: origin?.point,
      dayOriginPlace: origin?.place,
      forceVisitMinutes: kMaxVisitMinutesPerSpot,
    );
    final last = daySpots.last;
    final hop = estimatePackedDayMinutes(
      spots: const [],
      transportMode: transportMode,
      travelers: travelers,
      dayOrigin: last.latitude != null && last.longitude != null
          ? LatLng(last.latitude!, last.longitude!)
          : null,
      dayOriginPlace: last.location,
      dayDestination: spot.latitude != null && spot.longitude != null
          ? LatLng(spot.latitude!, spot.longitude!)
          : null,
      dayDestinationPlace: spot.location,
    );
    return startMin + loadWithoutEnd + hop + kArrivalBufferMinutes;
  }

  TouristSpot? _nextEveningSpotToExtendDay(int dayIndex) {
    final assigned = {
      for (final day in daySpotAssignments)
        for (final s in day) s.name,
    };
    final daySpots = [
      for (final s in daySpotAssignments[dayIndex])
        if (s.type != 'hotel') s,
    ];
    final dayTowns = _municipalityKeysOf(daySpots);
    final last = daySpots.isEmpty ? null : daySpots.last;
    final isLastDay = dayIndex >= daySpotAssignments.length - 1;

    final pool = _suggestPlanCandidates(preferNearby: isLocalMunicipalityTrip);
    final ranked = [...pool]..sort((a, b) {
        // Prefer near the last scheduled stop, then forward along the route.
        double distToLast(TouristSpot s) {
          if (last?.latitude == null ||
              last?.longitude == null ||
              s.latitude == null ||
              s.longitude == null) {
            return 9999;
          }
          return haversineDistanceKm(
            last!.latitude!,
            last.longitude!,
            s.latitude!,
            s.longitude!,
          );
        }

        final byNear = distToLast(a).compareTo(distToLast(b));
        if (byNear != 0) return byNear;
        final pa = _routeProgressKm(a) ?? _distanceFromTripStartKm(a) ?? 9999;
        final pb = _routeProgressKm(b) ?? _distanceFromTripStartKm(b) ?? 9999;
        return pa.compareTo(pb);
      });

    for (final spot in ranked) {
      if (assigned.contains(spot.name)) continue;
      if (spot.type == 'hotel') continue;
      if (!InterestMatching.matches(spot, interests)) continue;

      // Never assume open — only destinations with explicit hours.
      final hours = verifiedOpeningWindow(spot);
      if (hours == null) continue;
      // Must still be open in the evening window (past or through 5:00 PM).
      if (hours.close <= dayEndMinutesFor(dayIndex)) continue;

      if (!_spotOnTripCorridor(spot) && !isLocalMunicipalityTrip) continue;
      if (_isTripEndMunicipalitySpot(spot) && !isLastDay) continue;
      if (tripDays > 1 &&
          !_townAllowedOnDay(daySpotAssignments, dayIndex, spot)) {
        // Allow same-town / near-last evening top-ups without stealing later days.
        final town = normalizeMunicipalityName(spot.location);
        if (town.isEmpty || !dayTowns.contains(town)) continue;
      }

      final okProgress = daySpots.isEmpty
          ? true
          : _spotWithinDayProgressBand(daySpots, spot, sameTown: true) ||
              _isForwardAlongRoute(daySpots, spot);
      if (!okProgress) continue;

      var arrive = _estimatedArrivalIfAppended(dayIndex, daySpots, spot);
      if (arrive == null) continue;
      // Short wait until open is OK; multi-hour idle gaps are not evening fills.
      if (arrive < hours.open) {
        final wait = hours.open - arrive;
        if (wait > 75) continue;
        arrive = hours.open;
      }
      if (arrive >= kEveningHorizonMinutes) continue;

      final stay = estimatedStayMinutes(spot).clamp(5, kMaxVisitMinutesPerSpot);
      if (!spotOpenForVisitAt(
        hours: hours,
        arriveMinutes: arrive,
        stayMinutes: stay,
      )) {
        continue;
      }

      final trial = [...daySpots, spot];
      if (!_dayPlanFits(
        dayIndex,
        trial,
        useMaxVisits: true,
        endMinutesOverride: kEveningHorizonMinutes,
      )) {
        continue;
      }
      return spot;
    }
    return null;
  }

  /// Last touring day always reserves travel to the selected ending point.
  bool _reservesEndLeg(int dayIndex) {
    final last = (tripDays < 1 ? 1 : tripDays) - 1;
    return dayIndex >= last;
  }

  ({LatLng point, String place, String label})? _tripEndPoint() {
    final e = end;
    if (e == null) return null;
    final c = getMunicipalityCoordinates(e);
    if (c == null) return null;
    final label =
        e.shortName.trim().isNotEmpty ? e.shortName.trim() : e.name.trim();
    return (point: c, place: e.name, label: label);
  }


  LatLng? _lastLiveRoadRefreshOrigin;
  DateTime? _lastLiveRoadRefreshAt;
  bool _liveLocationAttached = false;

  /// Start listening to device GPS so each day's first leg uses the tourist's
  /// real position (not only the selected start municipality).
  void attachLiveLocationOrigin() {
    if (_liveLocationAttached) return;
    _liveLocationAttached = true;
    final tracker = LiveLocationTracker.instance;
    tracker.addListener(_onLiveLocationForItinerary);
    tracker.retain();
    unawaited(tracker.retry(clearPosition: false));
  }

  void detachLiveLocationOrigin() {
    if (!_liveLocationAttached) return;
    _liveLocationAttached = false;
    final tracker = LiveLocationTracker.instance;
    tracker.removeListener(_onLiveLocationForItinerary);
    tracker.release();
  }

  void _onLiveLocationForItinerary() {
    notifyListeners();
    final live = _liveGpsOrigin();
    if (live == null) return;
    final now = DateTime.now();
    final last = _lastLiveRoadRefreshOrigin;
    final movedM = last == null
        ? double.infinity
        : haversineDistanceKm(
              last.latitude,
              last.longitude,
              live.point.latitude,
              live.point.longitude,
            ) *
            1000;
    final aged = _lastLiveRoadRefreshAt == null ||
        now.difference(_lastLiveRoadRefreshAt!) >= const Duration(seconds: 12);
    // Recalc road times + remaining schedule when the tourist has moved ~80m+.
    if (movedM >= 80 && aged) {
      _lastLiveRoadRefreshOrigin = live.point;
      _lastLiveRoadRefreshAt = now;
      unawaited(_onMeaningfulLiveMove(live.point));
    }
  }

  Future<void> _onMeaningfulLiveMove(LatLng livePoint) async {
    if (_liveRecalcInFlight) return;
    _liveRecalcInFlight = true;
    try {
      _updateRouteDeviation(livePoint);
      await refreshRoadTravelEstimates();
      if (activeTravelDayIndex >= 0) {
        _recalculateActiveScheduleFromLive();
      }
    } finally {
      _liveRecalcInFlight = false;
    }
  }

  /// Mark deviation when live GPS is far from the next planned stop / legs.
  void _updateRouteDeviation(LatLng livePoint) {
    final day = activeTravelDayIndex;
    if (day < 0 || day >= daySpotAssignments.length) {
      routeDeviationActive = false;
      return;
    }
    final next = _nextUnvisitedSpot(day);
    if (next == null || next.latitude == null || next.longitude == null) {
      routeDeviationActive = false;
      return;
    }
    final estimate = dayRouteEstimate(day);
    var offRoute = false;
    if (estimate.legs.isNotEmpty) {
      // Prefer distance to next stop vs remaining first-leg estimate.
      final legKm = estimate.legs.isNotEmpty ? estimate.legs.first.distanceKm : 0;
      final straight = haversineDistanceKm(
        livePoint.latitude,
        livePoint.longitude,
        next.latitude!,
        next.longitude!,
      );
      // If tourist is much farther than the routed next-leg, treat as deviation.
      if (legKm > 0.2 && straight > legKm * 1.6 + 0.35) {
        offRoute = true;
      }
    } else {
      final toNext = LiveLocationTracker.metersToPolyline(
        livePoint.latitude,
        livePoint.longitude,
        [(lat: next.latitude!, lng: next.longitude!)],
      );
      offRoute = toNext > 400;
    }
    if (offRoute != routeDeviationActive) {
      routeDeviationActive = offRoute;
      if (offRoute) {
        liveScheduleNotice =
            'You appear off the planned route — distances and arrival times were recalculated from your live GPS.';
      }
      notifyListeners();
    }
  }

  TouristSpot? _nextUnvisitedSpot(int dayIndex) {
    final now = DateTime.now();
    final nowMin = now.hour * 60 + now.minute;
    final timeline = dayTimeline(dayIndex);
    for (final block in timeline) {
      if (block.kind != DayTimelineKind.visit || block.spot == null) continue;
      if (block.endMinutes > nowMin) return block.spot;
    }
    final spots = [
      for (final s in daySpotAssignments[dayIndex])
        if (s.type != 'hotel') s,
    ];
    return spots.isEmpty ? null : spots.first;
  }

  /// Shift remaining visit starts from "now" using live-updated road ETAs.
  /// Does not trim destinations to the 5:00 PM target — overtime is allowed.
  void _recalculateActiveScheduleFromLive({DateTime? now}) {
    final dayIndex = activeTravelDayIndex;
    if (dayIndex < 0 || dayIndex >= daySpotAssignments.length) return;
    if (dayEndOvertimeEndedDays.contains(dayIndex)) return;
    final beforeEnd = dayTimeline(dayIndex).isEmpty
        ? null
        : dayTimeline(dayIndex).last.endMinutes;
    recalculateDayFromNow(
      dayIndex,
      now: now,
      enforceDayEndDeadline: false,
    );
    final afterEnd = dayTimeline(dayIndex).isEmpty
        ? null
        : dayTimeline(dayIndex).last.endMinutes;
    if (beforeEnd != null && afterEnd != null) {
      final shift = afterEnd - beforeEnd;
      if (shift.abs() >= 20 && _lastNotifiedScheduleEndMin != afterEnd) {
        _lastNotifiedScheduleEndMin = afterEnd;
        final mins = shift.abs();
        liveScheduleNotice = shift > 0
            ? 'Schedule slipped by about $mins min based on your live location.'
            : 'Schedule is about $mins min earlier based on your live location.';
        // After Continue, surface a soft update when estimated ending moves a lot.
        if (dayEndOvertimeContinueDays.contains(dayIndex) &&
            shift.abs() >= 30 &&
            _lastOvertimeUpdateEndMin != afterEnd) {
          _lastOvertimeUpdateEndMin = afterEnd;
          final snap = dayEndOvertimeSnapshot(dayIndex, now: now);
          if (snap != null) {
            liveScheduleNotice =
                'Updated estimated ending: ${snap.updatedEndingLabel} '
                '(${snap.exceededLabel} past ${_fmtMinutesClock(snap.plannedEndMinutes)}). '
                '${snap.remainingDestinations} destination'
                '${snap.remainingDestinations == 1 ? '' : 's'} still ahead.';
          }
        }
        notifyListeners();
      }
    }
  }

  /// Snapshot of overtime vs the planned day-end target (usually 5:00 PM).
  DayEndOvertimeSnapshot? dayEndOvertimeSnapshot(
    int dayIndex, {
    DateTime? now,
  }) {
    if (dayIndex < 0 || dayIndex >= daySpotAssignments.length) return null;
    final n = now ?? DateTime.now();
    final nowMin = n.hour * 60 + n.minute;
    final plannedEnd = dayEndMinutesFor(dayIndex);
    final timeline = dayTimeline(dayIndex);
    if (timeline.isEmpty) return null;
    final estimatedEnd = timeline.last.endMinutes;
    var visitCount = 0;
    var remainingLive = 0;
    var visitsPastTarget = 0;
    for (final block in timeline) {
      if (block.kind != DayTimelineKind.visit || block.spot == null) continue;
      visitCount++;
      if (block.endMinutes > nowMin) remainingLive++;
      if (block.endMinutes > plannedEnd || block.startMinutes >= plannedEnd) {
        visitsPastTarget++;
      }
    }
    final clockPast = nowMin > plannedEnd;
    final schedulePast = estimatedEnd > plannedEnd;
    if (!clockPast && !schedulePast) return null;

    // Live: remaining by wall clock. Planning: stops that push past target
    // (fallback to all visits so the card still appears when the day runs late).
    final remaining = clockPast
        ? remainingLive
        : (visitsPastTarget > 0 ? visitsPastTarget : visitCount);
    if (remaining <= 0 &&
        !dayEndOvertimeContinueDays.contains(dayIndex) &&
        !schedulePast) {
      return null;
    }
    // Still show schedule-past banner even if wall-clock "remaining" is 0.
    final shownRemaining =
        remaining > 0 ? remaining : (schedulePast ? visitCount : 0);
    if (shownRemaining <= 0 && !dayEndOvertimeContinueDays.contains(dayIndex)) {
      return null;
    }

    final exceeded = (nowMin > plannedEnd ? nowMin - plannedEnd : 0)
        .clamp(0, 24 * 60);
    final scheduleOver = (estimatedEnd - plannedEnd).clamp(0, 24 * 60);
    return DayEndOvertimeSnapshot(
      dayIndex: dayIndex,
      plannedEndMinutes: plannedEnd,
      currentMinutes: nowMin,
      exceededMinutes: exceeded > 0 ? exceeded : scheduleOver,
      remainingDestinations: shownRemaining,
      updatedEndingMinutes: estimatedEnd,
      clockPastTarget: clockPast,
      schedulePastTarget: schedulePast,
    );
  }

  /// True when a Continue/End prompt should be offered for [dayIndex].
  bool shouldPromptDayEndOvertime(int dayIndex, {DateTime? now}) {
    if (dayEndOvertimeContinueDays.contains(dayIndex)) return false;
    if (dayEndOvertimeEndedDays.contains(dayIndex)) return false;
    final snap = dayEndOvertimeSnapshot(dayIndex, now: now);
    if (snap == null) return false;
    if (snap.remainingDestinations <= 0) return false;
    // Only when the planned schedule itself runs past the ending target.
    // Wall-clock past 5:00 PM alone is not overtime if the day finished earlier.
    return snap.schedulePastTarget;
  }

  /// Tourist chose Continue Trip past the 5:00 PM target.
  void continueTripPastDayEnd(int dayIndex, {DateTime? now}) {
    if (dayIndex < 0 || dayIndex >= daySpotAssignments.length) return;
    dayEndOvertimeContinueDays.add(dayIndex);
    dayEndOvertimeEndedDays.remove(dayIndex);
    if (activeTravelDayIndex < 0) {
      activeTravelDayIndex = dayIndex;
    }
    recalculateDayFromNow(
      dayIndex,
      now: now,
      enforceDayEndDeadline: false,
    );
    liveScheduleNotice =
        'Continuing past ${_fmtMinutesClock(dayEndMinutesFor(dayIndex))}. '
        'Remaining destinations stay on your itinerary.';
    notifyListeners();
  }

  /// Tourist chose End Trip — keep completed stops, skip the rest.
  void endTripPastDayEnd(int dayIndex, {DateTime? now}) {
    if (dayIndex < 0 || dayIndex >= daySpotAssignments.length) return;
    final n = now ?? DateTime.now();
    final nowMin = n.hour * 60 + n.minute;
    final timeline = dayTimeline(dayIndex);
    final skipped = <String>[];
    for (final block in timeline) {
      if (block.kind != DayTimelineKind.visit || block.spot == null) continue;
      if (block.startMinutes > nowMin) {
        skipped.add(block.spot!.displayName);
      }
    }
    skippedSpotsByDay[dayIndex] = skipped;
    dayEndOvertimeEndedDays.add(dayIndex);
    dayEndOvertimeContinueDays.remove(dayIndex);
    pauseDayForReview(dayIndex, now: n);
    if (activeTravelDayIndex == dayIndex) {
      endDayTravel();
    }
    liveScheduleNotice = skipped.isEmpty
        ? 'Trip ended. Completed destinations were kept.'
        : 'Trip ended. Skipped ${skipped.length} remaining destination'
            '${skipped.length == 1 ? '' : 's'} '
            '(${skipped.take(3).join(', ')}'
            '${skipped.length > 3 ? '…' : ''}).';
    notifyListeners();
  }

  static String _fmtMinutesClock(int minutes) {
    final h24 = (minutes ~/ 60) % 24;
    final m = minutes % 60;
    final period = h24 >= 12 ? 'PM' : 'AM';
    final h12 = h24 == 0 ? 12 : (h24 > 12 ? h24 - 12 : h24);
    return '$h12:${m.toString().padLeft(2, '0')} $period';
  }

  void clearLiveScheduleNotice() {
    if (liveScheduleNotice == null) return;
    liveScheduleNotice = null;
    notifyListeners();
  }

  /// True when [dayIndex] already has a captured day-start origin.
  bool isDayTravelBegun(int dayIndex) =>
      capturedDayStartByDay.containsKey(dayIndex);

  /// Calendar day index within the trip that matches "today", else 0.
  int currentTripDayIndex() {
    final days = tripDays < 1 ? 1 : tripDays;
    final arrival = arrivalDate;
    if (arrival == null) return 0;
    final today = DateTime.now();
    for (var i = 0; i < days; i++) {
      final d = arrival.add(Duration(days: i));
      if (d.year == today.year &&
          d.month == today.month &&
          d.day == today.day) {
        return i;
      }
    }
    return 0;
  }

  /// Begin traveling [dayIndex]: capture start (GPS > confirmed stay > planned)
  /// and enable live recalculation for that day.
  Future<void> beginDayTravel(int dayIndex) async {
    if (dayIndex < 0 || dayIndex >= (tripDays < 1 ? 1 : tripDays)) return;
    activeTravelDayIndex = dayIndex;
    routeDeviationActive = false;
    liveScheduleNotice = null;
    _lastNotifiedScheduleEndMin = null;
    _lastOvertimeUpdateEndMin = null;
    // Re-arm overtime prompt for a freshly begun day.
    dayEndOvertimeContinueDays.remove(dayIndex);
    dayEndOvertimeEndedDays.remove(dayIndex);
    TripScheduleNotifier.instance.clearDayEndOvertimeFired(dayIndex);

    // Prefer a fresh GPS fix when starting the day.
    await LiveLocationTracker.instance.retry(clearPosition: false);
    final live = _liveGpsOrigin();
    if (live != null) {
      capturedDayStartByDay[dayIndex] = live;
    } else {
      final planned = _plannedDayOriginPoint(dayIndex);
      if (planned != null) {
        capturedDayStartByDay[dayIndex] = planned;
      }
    }
    _lastLiveRoadRefreshOrigin = capturedDayStartByDay[dayIndex]?.point;
    _lastLiveRoadRefreshAt = DateTime.now();
    await refreshRoadTravelEstimates();
    notifyListeners();
  }

  /// Automatically begin every trip day: capture each day's start origin and
  /// enable live tracking on the current calendar day (or Day 1).
  ///
  /// GPS is preferred only for the active day; other days use confirmed stay /
  /// previous-day end / trip start so later days are not pinned to "here now".
  Future<void> beginAllDaysTravel() async {
    final days = tripDays < 1 ? 1 : tripDays;
    routeDeviationActive = false;
    liveScheduleNotice = null;
    _lastNotifiedScheduleEndMin = null;
    _lastOvertimeUpdateEndMin = null;

    await LiveLocationTracker.instance.retry(clearPosition: false);
    final live = _liveGpsOrigin();
    final active = currentTripDayIndex().clamp(0, days - 1);
    dayEndOvertimeContinueDays.remove(active);
    dayEndOvertimeEndedDays.remove(active);
    TripScheduleNotifier.instance.clearDayEndOvertimeFired(active);

    for (var d = 0; d < days; d++) {
      if (d == active && live != null) {
        capturedDayStartByDay[d] = live;
        continue;
      }
      final planned = _plannedDayOriginPoint(d);
      if (planned != null) {
        capturedDayStartByDay[d] = planned;
      } else if (d == 0 && live != null) {
        capturedDayStartByDay[d] = live;
      }
    }

    activeTravelDayIndex = active;
    _lastLiveRoadRefreshOrigin = capturedDayStartByDay[active]?.point;
    _lastLiveRoadRefreshAt = DateTime.now();
    await refreshRoadTravelEstimates();
    notifyListeners();
  }

  /// Force a GPS refresh and recalculate the active (or given) day from here.
  Future<void> refreshLiveLocationAndRecalculate({int? dayIndex}) async {
    await LiveLocationTracker.instance.retry(clearPosition: false);
    final day = dayIndex ?? activeTravelDayIndex;
    final live = _liveGpsOrigin();
    if (live != null && day >= 0) {
      // Do not overwrite a captured start — only drive live routing.
      if (!capturedDayStartByDay.containsKey(day) &&
          activeTravelDayIndex != day) {
        // Beginning-of-day planning: allow GPS to seed capture.
        capturedDayStartByDay[day] = live;
      }
      _lastLiveRoadRefreshOrigin = live.point;
      _lastLiveRoadRefreshAt = DateTime.now();
      await _onMeaningfulLiveMove(live.point);
    } else {
      await refreshRoadTravelEstimates();
      notifyListeners();
    }
  }

  void endDayTravel() {
    activeTravelDayIndex = -1;
    routeDeviationActive = false;
    notifyListeners();
  }

  /// Device GPS origin when a usable fix exists.
  ({LatLng point, String place, String label})? _liveGpsOrigin() {
    final t = LiveLocationTracker.instance;
    final lat = t.latitude;
    final lng = t.longitude;
    if (lat == null || lng == null) return null;
    if (!t.hasFix) return null;
    // Prefer a reliable fix; still use a provisional reading rather than
    // silently falling back to the municipality center.
    final label = t.hasReliableFix
        ? 'Your current location'
        : 'Your location (approx.)';
    return (
      point: LatLng(lat, lng),
      place: 'Current location',
      label: label,
    );
  }

  /// Confirmed overnight stay coordinates for starting [nextDayIndex].
  ({LatLng point, String place, String label})? _confirmedStayOriginForNextDay(
    int nextDayIndex,
  ) {
    if (nextDayIndex <= 0) return null;
    final overnightDay = nextDayIndex - 1;
    if (!overnightStartConfirmedDays.contains(overnightDay)) return null;
    final stay = chosenStayByDay[overnightDay];
    if (stay == null) return null;
    final lat = stay.latitude ?? stay.mapLatitude;
    final lng = stay.longitude ?? stay.mapLongitude;
    if (lat == null || lng == null) return null;
    return (
      point: LatLng(lat, lng),
      place: stay.location.isNotEmpty ? stay.location : stay.name,
      label: stay.name,
    );
  }

  /// Planned corridor origin — packing / fallback when GPS is unavailable.
  ///
  /// Priority for day N>0: confirmed overnight stay → previous day last stop
  /// → trip start. Never reuses the trip start municipality for every day.
  ({LatLng point, String place, String label})? _plannedDayOriginPoint(
    int dayIndex,
  ) {
    if (dayIndex <= 0) {
      final s = start;
      if (s == null) return null;
      final c = getMunicipalityCoordinates(s);
      if (c == null) return null;
      final label =
          s.shortName.trim().isNotEmpty ? s.shortName.trim() : s.name.trim();
      return (point: c, place: s.name, label: label);
    }
    final stayOrigin = _confirmedStayOriginForNextDay(dayIndex);
    if (stayOrigin != null) return stayOrigin;

    final prev = daySpotAssignments.length > dayIndex - 1
        ? daySpotAssignments[dayIndex - 1]
        : const <TouristSpot>[];
    for (var i = prev.length - 1; i >= 0; i--) {
      final spot = prev[i];
      if (spot.type == 'hotel') continue;
      final lat = spot.latitude;
      final lng = spot.longitude;
      if (lat == null || lng == null) continue;
      return (
        point: LatLng(lat, lng),
        place: spot.location,
        label: spot.displayName,
      );
    }
    return _plannedDayOriginPoint(0);
  }

  /// Routing / timeline origin for [dayIndex].
  ///
  /// While a day is active, live GPS drives remaining legs without wiping
  /// [capturedDayStartByDay]. Before travel: live GPS → captured → planned
  /// (confirmed stay / previous end / trip start).
  ({LatLng point, String place, String label})? _dayOriginPoint(int dayIndex) {
    final live = _liveGpsOrigin();
    if (activeTravelDayIndex == dayIndex && live != null) {
      return live;
    }
    if (live != null && !capturedDayStartByDay.containsKey(dayIndex)) {
      // Planning / not yet begun — prefer actual GPS for first-leg estimates.
      return live;
    }
    return capturedDayStartByDay[dayIndex] ?? _plannedDayOriginPoint(dayIndex);
  }

  /// Closest lodging hint per day. Never overwrites or removes [chosenStayByDay].
  Future<void> _refreshSuggestedStaysForDays() async {
    suggestedStayByDay.clear();
    if (!needsAccommodation) return;
    final finder = NearbyStayFinder.instance;
    final lastTouring = (tripDays < 1 ? 1 : tripDays) - 1;
    for (var day = 0; day < daySpotAssignments.length; day++) {
      // No overnight after the final day — trip ends at the selected endpoint.
      if (day >= lastTouring) continue;
      final spots = daySpotAssignments[day];
      if (spots.isEmpty) continue;
      final anchor = spots.lastWhere(
        (s) => s.type != 'hotel',
        orElse: () => spots.last,
      );
      // Do not suggest day-visit attractions (e.g. "Beach Resort" stops) as lodging.
      final exclude = <String>{
        for (final s in spots)
          if (s.type != 'hotel') ...[s.name, s.displayName],
      };
      final stay = await finder.closest(anchor, excludeNames: exclude);
      if (stay != null) suggestedStayByDay[day] = stay;
    }
  }

  void chooseStayForDay(int dayIndex, NearbyStay stay) {
    chosenStayByDay[dayIndex] = stay;
    // Choosing lodging is not the same as confirming next-day start.
    overnightStartConfirmedDays.remove(dayIndex);
    // Drop a captured next-day start so it can re-resolve from stay if confirmed.
    capturedDayStartByDay.remove(dayIndex + 1);
    showNearbyStays = true;
    notifyListeners();
  }

  void clearChosenStayForDay(int dayIndex) {
    if (!chosenStayByDay.containsKey(dayIndex)) return;
    chosenStayByDay.remove(dayIndex);
    overnightStartConfirmedDays.remove(dayIndex);
    capturedDayStartByDay.remove(dayIndex + 1);
    notifyListeners();
    unawaited(refreshRoadTravelEstimates());
  }

  /// Confirm (or revoke) using the chosen overnight stay as Day [dayIndex]+1 start.
  ///
  /// Does not invent a stay — requires [chosenStayByDay]. Uses stay coordinates
  /// only; if GPS is available when Day N+1 begins, [beginDayTravel] prefers GPS.
  void confirmOvernightAsNextDayStart(int dayIndex, {required bool confirmed}) {
    if (!chosenStayByDay.containsKey(dayIndex)) return;
    final stay = chosenStayByDay[dayIndex]!;
    final lat = stay.latitude ?? stay.mapLatitude;
    final lng = stay.longitude ?? stay.mapLongitude;
    if (confirmed && (lat == null || lng == null)) {
      liveScheduleNotice =
          'This stay has no map coordinates — Day ${dayIndex + 2} will use GPS or the previous stop instead.';
      overnightStartConfirmedDays.remove(dayIndex);
      notifyListeners();
      return;
    }
    if (confirmed) {
      overnightStartConfirmedDays.add(dayIndex);
      // Seed next day's planned capture only if that day has not begun yet.
      final next = dayIndex + 1;
      if (!capturedDayStartByDay.containsKey(next) &&
          activeTravelDayIndex != next) {
        capturedDayStartByDay[next] = (
          point: LatLng(lat!, lng!),
          place: stay.location.isNotEmpty ? stay.location : stay.name,
          label: stay.name,
        );
      }
    } else {
      overnightStartConfirmedDays.remove(dayIndex);
      // Remove stay-seeded capture if it still points at this stay.
      final next = dayIndex + 1;
      final cap = capturedDayStartByDay[next];
      if (cap != null && cap.label == stay.name) {
        capturedDayStartByDay.remove(next);
      }
    }
    notifyListeners();
    unawaited(refreshRoadTravelEstimates());
  }

  NearbyStay? stayForDay(int dayIndex) =>
      chosenStayByDay[dayIndex] ?? suggestedStayByDay[dayIndex];

  void setShowNearbyStays(bool value) {
    if (showNearbyStays == value) return;
    showNearbyStays = value;
    notifyListeners();
  }

  void setShowAllNearbyStays(bool value) {
    if (showAllNearbyStays == value) return;
    showAllNearbyStays = value;
    notifyListeners();
  }

  void clearAllDayAssignments() {
    _ensureDayBuckets();
    for (final day in daySpotAssignments) {
      day.clear();
    }
    _endedDays.clear();
    _clearOrderLocks();
    _trimAddedEmptyDays();
    suggestedStayByDay.clear();
    // Do not clear chosenStayByDay — lodging picks stay until the user removes them.
    overnightStartConfirmedDays.clear();
    capturedDayStartByDay.clear();
    activeTravelDayIndex = -1;
    routeDeviationActive = false;
    liveScheduleNotice = null;
    showAllNearbyStays = false;
    algorithmInsight = null;
    _roadEstimatesByDay.clear();
    notifyListeners();
    _scheduleRoadRefresh();
  }

  Future<void> calculateRouteAndSuggestions() async {
    final s = start;
    final e = end;
    if (s == null || e == null) return;

    loadingRoute = true;
    routeError = null;
    notifyListeners();

    final requestId = ++_routeRequestId;
    try {
      // Local loop: stay within the selected municipality only.
      if (s.name.trim().toLowerCase() == e.name.trim().toLowerCase()) {
        final route = await fetchRoadRoute(s, e);
        if (requestId != _routeRequestId) return;
        roadRoute = route;
        routePoints = route?.polyline ?? const [];
        municipalitiesOnRoute = [s];
        routeSuggestions = _buildLocalMunicipalitySuggestions(s);
        _logRouteSpots(0);
        return;
      }

      final route = await fetchRoadRoute(
        s,
        e,
        direction: selectedRouteDirection,
      );
      // A newer request (other start / end / direction) owns the results.
      if (requestId != _routeRequestId) return;
      roadRoute = route;
      // Only a real road polyline may filter spots by distance; a straight
      // fallback line cuts through the mountains and drops valid towns.
      final roadPoints = route != null && route.followsRoads
          ? route.polyline
          : const <LatLng>[];
      routePoints = route?.polyline ?? const [];
      if (route != null && !route.followsRoads) {
        debugPrint('calculateRouteAndSuggestions: no road polyline');
      }

      final byRoad = municipalitiesOnRoadBetween(
        s,
        e,
        direction: selectedRouteDirection,
      );
      if (byRoad != null && byRoad.isNotEmpty) {
        // Prefer the road-table corridor so Suggest follows the chosen
        // start→end path for any municipality pair.
        municipalitiesOnRoute = byRoad;
      } else if (roadPoints.isNotEmpty) {
        municipalitiesOnRoute = municipalitiesAlongRoute(
          start: s,
          end: e,
          routePoints: roadPoints,
        );
      } else {
        municipalitiesOnRoute = route?.municipalities ?? [s, e];
      }

      routeSuggestions = _buildSuggestions(
        municipalitiesOnRoute,
        roadPoints,
      );
      _logRouteSpots(roadPoints.length);
    } catch (err, st) {
      debugPrint('calculateRouteAndSuggestions: $err\n$st');
      if (requestId != _routeRequestId) return;
      roadRoute = null;
      if (s.name.trim().toLowerCase() == e.name.trim().toLowerCase()) {
        municipalitiesOnRoute = [s];
        routeSuggestions = _buildLocalMunicipalitySuggestions(s);
        _logRouteSpots(0);
        return;
      }
      final byRoadTable = municipalitiesOnRoadBetween(
        s,
        e,
        direction: selectedRouteDirection,
      );
      if (byRoadTable == null) {
        routeError = 'Could not calculate the full road route. '
            'Showing spots near your start and end points.';
      }
      municipalitiesOnRoute = byRoadTable ?? [s, e];
      routeSuggestions = _buildSuggestions(municipalitiesOnRoute, const []);
      _logRouteSpots(0);
    } finally {
      if (requestId == _routeRequestId) {
        loadingRoute = false;
        notifyListeners();
        final along = municipalitiesOnRoute.map((m) => m.name).toList();
        unawaited(
          TripPreferencesStore.instance.recordRouteContext(
            startMunicipality: s.name,
            endMunicipality: e.name,
            alongMunicipalities: along,
          ),
        );
        if (selectedSpots.isNotEmpty) {
          unawaited(
            SpotInteractionHistoryStore.instance
                .recordItinerarySpots(selectedSpots),
          );
        }
      }
    }
  }

  int _routeRequestId = 0;

  void _logRouteSpots(int roadPointCount) {
    if (!kDebugMode) return;
    final shown = routeSuggestions.map((r) => r.spot.name).toSet();
    final skipped = [
      for (final spot in allSpots)
        if (!shown.contains(spot.name))
          '${spot.name} [${spot.location}]',
    ];
    debugPrint(
      'Route spots ${start?.name} -> ${end?.name}: ${shown.length} of '
      '${allSpots.length} loaded, road points: $roadPointCount, towns: '
      '${municipalitiesOnRoute.map((m) => m.shortName).join(', ')}\n'
      '  on route: ${shown.join('; ')}\n'
      '  not on route: ${skipped.join('; ')}',
    );
  }

  /// Spots belonging to a single municipality (same start/end local trip).
  List<RouteSpotSuggestion> _buildLocalMunicipalitySuggestions(
    Municipality muni,
  ) {
    final out = <RouteSpotSuggestion>[];
    final seen = <String>{};
    for (final spot in allSpots) {
      if (!touristSpotBelongsToMunicipality(spot, muni)) continue;
      if (!seen.add(spot.name)) continue;
      out.add(
        RouteSpotSuggestion(
          spot: spot,
          distanceFromRouteKm: _distanceFromTripStartKm(spot) ?? 0,
          municipality: muni,
        ),
      );
    }
    // Hard-filter by selected interests before distance / rating ranking.
    final filtered = [
      for (final r in out)
        if (InterestMatching.matches(r.spot, interests)) r,
    ];
    filtered.sort((a, b) {
      final interest = _interestScore(b.spot).compareTo(_interestScore(a.spot));
      if (interest != 0) return interest;
      final d = a.distanceFromRouteKm.compareTo(b.distanceFromRouteKm);
      if (d != 0) return d;
      return b.spot.rating.compareTo(a.spot.rating);
    });
    return filtered;
  }

  List<RouteSpotSuggestion> _buildSuggestions(
    List<Municipality> onRoute,
    List<LatLng> points,
  ) {
    final aliases = <String>{};
    for (final m in onRoute) {
      aliases.addAll(municipalityAliases(m));
    }
    final maxKm = maxDistanceFromRouteKm;
    final out = <RouteSpotSuggestion>[];
    final seen = <String>{};

    Municipality? muniFor(TouristSpot spot) {
      final loc = normalizeMunicipalityName(spot.location);
      final spotIdx = roadTableIndexFor(spot.location);
      if (spotIdx != null) {
        for (final m in onRoute) {
          if (_roadIndexOf(m) == spotIdx) return m;
        }
        for (final m in municipalities) {
          if (_roadIndexOf(m) == spotIdx) return m;
        }
      }
      for (final m in onRoute) {
        if (municipalityAliases(m).any(
          (a) =>
              a.isNotEmpty && (loc == a || loc.contains(a) || a.contains(loc)),
        )) {
          return m;
        }
      }
      for (final m in municipalities) {
        if (municipalityAliases(m).any(
          (a) =>
              a.isNotEmpty && (loc == a || loc.contains(a) || a.contains(loc)),
        )) {
          return m;
        }
      }
      return null;
    }

    final requireCorridor =
        _routeHasMultipleMunicipalities && !isLocalMunicipalityTrip;

    void addSuggestion(TouristSpot spot, double distKm, Municipality? muni) {
      if (requireCorridor && !_spotOnTripCorridor(spot)) return;
      if (!seen.add(spot.name)) return;
      out.add(
        RouteSpotSuggestion(
          spot: spot,
          distanceFromRouteKm: distKm,
          municipality: muni,
        ),
      );
    }

    // 1) Road polyline near spots — still limited to start→end corridor towns
    //    on multi-LGU trips so northern beaches do not leak into a southbound plan.
    if (points.isNotEmpty) {
      for (final spot in allSpots) {
        final p = _spotRoutePoint(spot);
        if (p == null) continue;
        final distKm = _minDistanceToPolylineKm(p, points);
        if (distKm > maxKm) continue;
        addSuggestion(spot, distKm, muniFor(spot));
      }
    }

    // 2) Corridor municipalities (covers spots missing coords, or when
    //    Directions polyline is unavailable).
    for (final spot in allSpots) {
      if (seen.contains(spot.name)) continue;
      final loc = normalizeMunicipalityName(spot.location);
      if (loc.isEmpty) continue;
      final onCorridor = aliases.any(
        (a) => a.isNotEmpty && (loc == a || loc.contains(a) || a.contains(loc)),
      );
      if (!onCorridor) continue;
      final muni = muniFor(spot);
      if (muni == null) continue;
      var distKm = 0.0;
      final p = _spotRoutePoint(spot);
      if (points.isNotEmpty && p != null) {
        distKm = _minDistanceToPolylineKm(p, points);
        if (distKm > maxKm) continue;
      }
      addSuggestion(spot, distKm, muni);
    }

    // Interest filter first — popularity must not admit unrelated spots.
    final filtered = [
      for (final r in out)
        if (InterestMatching.matches(r.spot, interests)) r,
    ];
    filtered.sort((a, b) {
      final interestA = _interestScore(a.spot);
      final interestB = _interestScore(b.spot);
      if (interestA != interestB) return interestB.compareTo(interestA);
      final visits = b.spot.visitors.compareTo(a.spot.visitors);
      if (visits != 0) return visits;
      return b.spot.rating.compareTo(a.spot.rating);
    });
    return filtered;
  }

  int _interestScore(TouristSpot spot) =>
      InterestMatching.score(spot, interests);

  List<RouteSpotSuggestion> get visibleSuggestions {
    var list = List<RouteSpotSuggestion>.from(routeSuggestions);

    // Strict interest filter. "Show all nearby" can reveal corridor spots
    // outside the selection for manual browse — never used by Suggest plan.
    if (!showAllNearby && interests.isNotEmpty) {
      list = [
        for (final s in list)
          if (InterestMatching.matches(s.spot, interests)) s,
      ];
    }

    list.sort((a, b) {
      final byInterest =
          _interestScore(b.spot).compareTo(_interestScore(a.spot));
      if (byInterest != 0) return byInterest;
      return a.distanceFromRouteKm.compareTo(b.distanceFromRouteKm);
    });
    return list;
  }

  /// Spots not on corridor - for manual "Add another stop".
  List<TouristSpot> get offRouteSpotsForPicker {
    final selectedNames = selectedSpots.map((s) => s.name).toSet();
    final onRouteNames = routeSuggestions.map((s) => s.spot.name).toSet();
    return allSpots
        .where(
          (s) =>
              !selectedNames.contains(s.name) && !onRouteNames.contains(s.name),
        )
        .toList()
      ..sort((a, b) => a.name.compareTo(b.name));
  }

  TouristRouteEstimate get routeEstimate {
    final days = spotsByDay;
    final legs = <TouristLegEstimate>[
      for (var i = 0; i < days.length; i++) ...dayRouteEstimate(i).legs,
    ];
    return TouristRouteEstimate(
      legs: legs,
      mode: transportMode,
      tourists: travelers,
      loading: loadingRoadTravel,
      routeError: roadTravelError,
    );
  }

  int get entranceFeesTotal {
    final per = selectedSpots.fold<int>(
      0,
      (sum, s) => sum + parseSpotEntranceFee(s),
    );
    return per * travelers;
  }

  int get foodEstimatePhp {
    // Soft estimate from spot food fields or ₱250/person/day as fallback.
    var fromSpots = 0;
    for (final s in selectedSpots) {
      final v = parsePesoAmountFromText(s.foodAndDrinksPrice);
      if (v != null) fromSpots += v.round();
    }
    if (fromSpots > 0) return fromSpots * travelers;
    return 250 * travelers * tripDays;
  }

  int get activityEstimatePhp {
    var fromSpots = 0;
    for (final s in selectedSpots) {
      final v = parsePesoAmountFromText(s.otherSouvenirsPrice);
      if (v != null) fromSpots += v.round();
    }
    return fromSpots * travelers;
  }

  int get accommodationEstimatePhp {
    if (!needsAccommodation) return 0;
    // Soft provincial mid-range estimate when hotels not selected.
    final hotels = selectedSpots.where((s) => s.isHotel).toList();
    if (hotels.isNotEmpty) {
      final rooms = travelers < 1 ? 1 : ((travelers + 1) ~/ 2);
      if (hotels.length == 1) {
        final rate = parsePesoAmountFromText(hotels.first.priceRange) ?? 1500;
        final nightCount = nights < 1 ? 1 : nights;
        return rate.round() * nightCount * rooms;
      }
      var sum = 0;
      for (final spot in hotels) {
        sum += (parsePesoAmountFromText(spot.priceRange) ?? 1500).round();
      }
      return sum * rooms;
    }
    return (1200 * nights * ((travelers + 1) ~/ 2));
  }

  int get transportTotalPhp => routeEstimate.totalTransportFeePhp;

  int get estimatedTotalPhp =>
      transportTotalPhp +
      entranceFeesTotal +
      foodEstimatePhp +
      activityEstimatePhp +
      accommodationEstimatePhp;

  /// Spots the user assigned to each day.
  List<List<TouristSpot>> get spotsByDay {
    final days = tripDays;
    if (days < 1) return const [];
    if (daySpotAssignments.length == days) {
      return [
        for (final day in daySpotAssignments) List<TouristSpot>.from(day),
      ];
    }
    // Length mismatch (e.g. dates changed mid-flow) — show a safe view.
    if (daySpotAssignments.isEmpty) {
      return List.generate(days, (_) => <TouristSpot>[]);
    }
    final copy = [
      for (final day in daySpotAssignments) List<TouristSpot>.from(day),
    ];
    while (copy.length < days) {
      copy.add(<TouristSpot>[]);
    }
    if (copy.length > days) return copy.sublist(0, days);
    return copy;
  }

  int dayTotalMinutes(int dayIndex) {
    final origin = _dayOriginPoint(dayIndex);
    final dest = _reservesEndLeg(dayIndex) ? _tripEndPoint() : null;
    return estimatePackedDayMinutes(
      spots: [
        for (final s in spotsByDay[dayIndex])
          if (s.type != 'hotel') s,
      ],
      transportMode: transportMode,
      travelers: travelers,
      dayOrigin: origin?.point,
      dayOriginPlace: origin?.place,
      dayDestination: dest?.point,
      dayDestinationPlace: dest?.place,
    );
  }

  TouristRouteEstimate dayRouteEstimate(int dayIndex) {
    final cached = _roadEstimatesByDay[dayIndex];
    if (cached != null) return cached;
    final ordered = _stopsWithDayOrigin(dayIndex, spotsByDay[dayIndex]);
    if (ordered.length < 2) {
      return TouristRouteEstimate(
        legs: const [],
        mode: transportMode,
        tourists: travelers,
        loading: loadingRoadTravel,
      );
    }
    // Sync view from road cache (pending legs until refresh finishes).
    return buildRouteEstimate(
      orderedStops: ordered,
      mode: transportMode,
      tourists: travelers,
    );
  }

  int dayActivityMinutes(int dayIndex) {
    var total = 0;
    for (final s in spotsByDay[dayIndex]) {
      total += estimatedStayMinutes(s);
    }
    return total;
  }

  int dayEntranceFeesPhp(int dayIndex) {
    final per = spotsByDay[dayIndex].fold<int>(
      0,
      (sum, s) => sum + parseSpotEntranceFee(s),
    );
    return per * travelers;
  }

  int dayEstimatedExpensePhp(int dayIndex) {
    final route = dayRouteEstimate(dayIndex);
    final foodShare = tripDays > 0 ? (foodEstimatePhp / tripDays).round() : 0;
    return route.totalTransportFeePhp +
        dayEntranceFeesPhp(dayIndex) +
        foodShare;
  }

  int get assignedSpotCount {
    var n = 0;
    for (final d in daySpotAssignments) {
      n += d.length;
    }
    return n;
  }

  int get totalAssignedTravelMinutes {
    var n = 0;
    for (var i = 0; i < tripDays; i++) {
      n += dayRouteEstimate(i).totalTravelMinutes;
    }
    return n;
  }

  double get totalAssignedDistanceKm {
    var n = 0.0;
    for (var i = 0; i < tripDays; i++) {
      n += dayRouteEstimate(i).totalDistanceKm;
    }
    return n;
  }

  int get totalAssignedTransportPhp {
    var n = 0;
    for (var i = 0; i < tripDays; i++) {
      n += dayRouteEstimate(i).totalTransportFeePhp;
    }
    return n;
  }

  /// Full day timeline (travel / visit / meal / end) for UI.
  List<DayTimelineBlock> dayTimeline(int dayIndex) {
    final spots = [
      for (final s in spotsByDay[dayIndex])
        if (s.type != 'hotel') s,
    ];
    final overrides = <int?>[
      for (final s in spots) spotStartOverride(dayIndex, s),
    ];
    final origin = _dayOriginPoint(dayIndex);
    final dest = _reservesEndLeg(dayIndex) ? _tripEndPoint() : null;
    final stayMap = <String, int>{
      for (final s in spots) s.name: stayMinutesFor(s),
    };
    return buildDayTimeline(
      spots: spots,
      transportMode: transportMode,
      dayStartMinutes: dayStartMinutesFor(dayIndex),
      startOverrides: overrides,
      dayEndMinutes: dayEndMinutesFor(dayIndex),
      travelers: travelers,
      dayOrigin: origin?.point,
      dayOriginLabel: origin?.label,
      dayOriginPlace: origin?.place,
      dayDestination: dest?.point,
      dayDestinationLabel: dest?.label,
      dayDestinationPlace: dest?.place,
      stayMinutesBySpot: stayMap,
      allowMealBreak: true,
    );
  }

  /// Suggested visit start times for a day (minutes from midnight).
  /// Uses overrides when set; otherwise chains stay + travel + breaks.
  List<int> suggestedStartMinutesForDay(int dayIndex) {
    return visitStartMinutesFromTimeline(dayTimeline(dayIndex));
  }


  /// Set visit durations ≤ [kMaxVisitMinutesPerSpot]. Does not invent waiting
  /// or stretch stays past 30 minutes to fake a 5:00 PM finish — leftover time
  /// is filled by adding more suitable destinations when they exist.
  void _refillVisitDurations(int dayIndex) {
    if (dayIndex < 0 || dayIndex >= daySpotAssignments.length) return;
    final attractions = [
      for (final s in daySpotAssignments[dayIndex])
        if (s.type != 'hotel') s,
    ];
    if (attractions.isEmpty) return;
    final startMin = dayStartMinutesFor(dayIndex);
    final endMin = dayEndMinutesFor(dayIndex);
    final budget = (endMin - startMin).clamp(60, 14 * 60);
    final origin = _dayOriginPoint(dayIndex);
    final dest = _reservesEndLeg(dayIndex) ? _tripEndPoint() : null;
    const visitCap = kMaxVisitMinutesPerSpot;
    final withMaxVisits = estimatePackedDayMinutes(
      spots: attractions,
      transportMode: transportMode,
      travelers: travelers,
      dayOrigin: origin?.point,
      dayOriginPlace: origin?.place,
      dayDestination: dest?.point,
      dayDestinationPlace: dest?.place,
      forceVisitMinutes: visitCap,
    );
    final nonVisit =
        (withMaxVisits - attractions.length * visitCap).clamp(0, withMaxVisits);
    final allocated = allocateVisitMinutesToFillDay(
      spots: attractions,
      nonVisitMinutes: nonVisit,
      budgetMinutes: budget,
      maxVisitMinutes: visitCap,
    );
    for (final e in allocated.entries) {
      spotStayMinutesOverride[e.key] = e.value;
    }
  }

  void _refreshPendingDestinationSuggestions() {
    pendingDestinationSuggestions.clear();
    for (var d = 0; d < daySpotAssignments.length; d++) {
      final extra = _nextFeasibleCorridorSpot(d);
      if (extra == null) continue;
      final origin = _dayOriginPoint(d);
      final from = daySpotAssignments[d].isEmpty
          ? null
          : daySpotAssignments[d].lastWhere(
              (s) => s.type != 'hotel',
              orElse: () => daySpotAssignments[d].last,
            );
      final fromLat = from?.latitude ?? origin?.point.latitude;
      final fromLng = from?.longitude ?? origin?.point.longitude;
      double? km;
      int? mins;
      if (fromLat != null &&
          fromLng != null &&
          extra.latitude != null &&
          extra.longitude != null) {
        km = haversineDistanceKm(
              fromLat,
              fromLng,
              extra.latitude!,
              extra.longitude!,
            ) *
            1.25;
        mins = travelMinutesForKm(km, transportMode);
      }
      pendingDestinationSuggestions.add(
        PendingDestinationSuggestion(
          dayIndex: d,
          spot: extra,
          distanceKm: km,
          travelMinutes: mins,
          visitMinutes: estimatedStayMinutes(extra),
        ),
      );
    }
  }

  TouristSpot? _nextFeasibleCorridorSpot(int dayIndex) {
    if (dayIndex < 0 || dayIndex >= daySpotAssignments.length) return null;
    final assigned = {
      for (final day in daySpotAssignments)
        for (final s in day) s.name,
    };
    final day = [
      for (final s in daySpotAssignments[dayIndex])
        if (s.type != 'hotel') s,
    ];
    // Only suggest when leftover time after maxed visits still fits another stop.
    final startMin = dayStartMinutesFor(dayIndex);
    final endMin = dayEndMinutesFor(dayIndex);
    final budget = (endMin - startMin).clamp(60, 14 * 60);
    final origin = _dayOriginPoint(dayIndex);
    final dest = _reservesEndLeg(dayIndex) ? _tripEndPoint() : null;
    final currentLoad = estimatePackedDayMinutes(
      spots: day,
      transportMode: transportMode,
      travelers: travelers,
      dayOrigin: origin?.point,
      dayOriginPlace: origin?.place,
      dayDestination: dest?.point,
      dayDestinationPlace: dest?.place,
      forceVisitMinutes: kMaxVisitMinutesPerSpot,
    );
    if (budget - currentLoad < 40) return null;

    final pool = _suggestPlanCandidates(preferNearby: isLocalMunicipalityTrip);
    final dayTowns = _municipalityKeysOf(day);
    // Prefer same municipality first, then nearby corridor towns.
    final ranked = _orderAlongRouteProgress([
      for (final spot in pool)
        if (!assigned.contains(spot.name) &&
            (_spotOnTripCorridor(spot) || isLocalMunicipalityTrip))
          spot,
    ])
      ..sort((a, b) {
        final ta = normalizeMunicipalityName(a.location);
        final tb = normalizeMunicipalityName(b.location);
        final aSame = dayTowns.contains(ta) ? 0 : 1;
        final bSame = dayTowns.contains(tb) ? 0 : 1;
        if (aSame != bSame) return aSame.compareTo(bSame);
        final pa = _routeProgressKm(a) ?? _distanceFromTripStartKm(a) ?? 9999;
        final pb = _routeProgressKm(b) ?? _distanceFromTripStartKm(b) ?? 9999;
        return pa.compareTo(pb);
      });
    for (final spot in ranked) {
      if (tripDays > 1 &&
          !_townAllowedOnDay(daySpotAssignments, dayIndex, spot)) {
        continue;
      }
      final trial = [...day, spot];
      if (!_dayPlanFits(dayIndex, trial)) continue;
      return spot;
    }
    return null;
  }

  /// Confirm a pending destination suggestion and recalc the day.
  String? confirmPendingDestination(PendingDestinationSuggestion suggestion) {
    final err = assignSpotToDay(suggestion.spot, suggestion.dayIndex);
    pendingDestinationSuggestions
        .removeWhere((p) => p.spot.name == suggestion.spot.name);
    if (err != null) return err;
    _trimDaysToReachEndByDeadline();
    _refillVisitDurations(suggestion.dayIndex);
    _refreshPendingDestinationSuggestions();
    unawaited(refreshRoadTravelEstimates());
    notifyListeners();
    return null;
  }

  void declinePendingDestination(PendingDestinationSuggestion suggestion) {
    pendingDestinationSuggestions
        .removeWhere((p) => p.spot.name == suggestion.spot.name);
    notifyListeners();
  }

  /// After an overstay / overtime "Continue" — shift remaining visit starts
  /// from [now]. By default does **not** drop stops to force a 5:00 PM arrival;
  /// set [enforceDayEndDeadline] only for planning-time packing.
  void recalculateDayFromNow(
    int dayIndex, {
    DateTime? now,
    bool enforceDayEndDeadline = false,
  }) {
    if (dayIndex < 0 || dayIndex >= daySpotAssignments.length) return;
    final n = now ?? DateTime.now();
    final nowMin = n.hour * 60 + n.minute;
    final spots = [
      for (final s in daySpotAssignments[dayIndex])
        if (s.type != 'hotel') s,
    ];
    if (spots.isEmpty) return;
    // Find first visit that has not finished yet; lock prior visits.
    final timeline = dayTimeline(dayIndex);
    var cursor = nowMin;
    var seenActive = false;
    for (final block in timeline) {
      if (block.kind != DayTimelineKind.visit || block.spot == null) continue;
      final spot = block.spot!;
      if (!seenActive && block.endMinutes <= nowMin) {
        // Already completed — keep historical start.
        continue;
      }
      seenActive = true;
      setSpotStartOverride(dayIndex, spot, cursor);
      cursor += stayMinutesFor(spot);
      // Rough travel buffer to next — refined by timeline rebuild.
      cursor += 15;
    }
    // 5:00 PM is a target, not a live hard stop — keep remaining destinations.
    if (enforceDayEndDeadline) {
      _trimDaysToReachEndByDeadline();
    }
    _refillVisitDurations(dayIndex);
    _refreshPendingDestinationSuggestions();
    unawaited(refreshRoadTravelEstimates());
    notifyListeners();
  }

  /// Drop remaining unvisited stops after overstay "No / review".
  void pauseDayForReview(int dayIndex, {DateTime? now}) {
    if (dayIndex < 0 || dayIndex >= daySpotAssignments.length) return;
    final n = now ?? DateTime.now();
    final nowMin = n.hour * 60 + n.minute;
    final timeline = dayTimeline(dayIndex);
    final keepNames = <String>{};
    for (final block in timeline) {
      if (block.kind != DayTimelineKind.visit || block.spot == null) continue;
      if (block.startMinutes <= nowMin) {
        keepNames.add(block.spot!.name);
      }
    }
    final hotels = [
      for (final s in daySpotAssignments[dayIndex])
        if (s.type == 'hotel') s,
    ];
    final kept = [
      for (final s in daySpotAssignments[dayIndex])
        if (s.type != 'hotel' && keepNames.contains(s.name)) s,
    ];
    daySpotAssignments[dayIndex] = [...kept, ...hotels];
    selectedSpots
      ..clear()
      ..addAll([for (final day in daySpotAssignments) ...day]);
    pendingDestinationSuggestions
        .removeWhere((p) => p.dayIndex == dayIndex);
    _refillVisitDurations(dayIndex);
    notifyListeners();
  }

  static double _minDistanceToPolylineKm(LatLng p, List<LatLng> line) {
    var best = double.infinity;
    for (final q in line) {
      final km = haversineDistanceKm(
        p.latitude,
        p.longitude,
        q.latitude,
        q.longitude,
      );
      if (km < best) best = km;
    }
    return best;
  }
}
