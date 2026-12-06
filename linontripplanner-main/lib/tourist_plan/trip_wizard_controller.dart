import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';

import '../algorithms/day_itinerary_planner.dart';
import '../algorithms/most_visited_day_plan.dart';
import '../algorithms/nearest_neighbor_itinerary.dart';
import '../data.dart';
import '../municipal_road_distances.dart';
import '../municipality_bus_terminals.dart';
import '../municipality_coordinates.dart';
import '../road_route_service.dart';
import '../services/most_visited_tourist_spots_service.dart';
import '../services/road_travel_service.dart';
import '../services/saved_trip_store.dart';
import '../services/spot_interaction_history.dart';
import '../trip_planner_utils.dart';
import '../trip_route_fare_service.dart';
import '../trip_preferences_store.dart';
import 'day_timeline_schedule.dart';
import 'nearby_stay.dart';
import 'tourist_travel_estimates.dart';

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
  /// When false, interest-matched along-route spots are preferred in lists.
  /// Default true so every corridor spot is discoverable.
  bool showAllNearby = true;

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

  /// Per-day road routing estimates (ORS/OSRM/Google). Indexed by day.
  final Map<int, TouristRouteEstimate> _roadEstimatesByDay = {};
  bool loadingRoadTravel = false;
  String? roadTravelError;
  int _roadTravelRequestId = 0;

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

  /// Refresh road distance / duration for every day from the routing stack.
  Future<void> refreshRoadTravelEstimates() async {
    final requestId = ++_roadTravelRequestId;
    loadingRoadTravel = true;
    roadTravelError = null;
    notifyListeners();
    try {
      final days = spotsByDay;
      final next = <int, TouristRouteEstimate>{};
      String? err;
      for (var i = 0; i < days.length; i++) {
        final spots = days[i];
        if (spots.length < 2 &&
            !(isLocalMunicipalityTrip && spots.isNotEmpty)) {
          next[i] = TouristRouteEstimate(
            legs: const [],
            mode: transportMode,
            tourists: travelers,
          );
          continue;
        }
        final estimate = await buildRouteEstimateFromRouting(
          orderedStops: spots,
          mode: transportMode,
          tourists: travelers,
          includeReturnToStart:
              isLocalMunicipalityTrip && i == days.length - 1,
          returnTo: _startReturnSpot(),
        );
        next[i] = estimate;
        err ??= estimate.routeError;
      }
      if (requestId != _roadTravelRequestId) return;
      _roadEstimatesByDay
        ..clear()
        ..addAll(next);
      roadTravelError = err;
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

  /// Synthetic destination = start municipality center (return journey).
  TouristSpot? _startReturnSpot() {
    final s = start;
    if (s == null) return null;
    final c = getMunicipalityCoordinates(s);
    if (c == null) return null;
    final label =
        s.shortName.trim().isNotEmpty ? s.shortName.trim() : s.name.trim();
    return TouristSpot(
      name: 'Return to $label',
      priceRange: '',
      imagePath: '',
      location: s.name,
      rating: 0,
      description: '',
      type: 'spot',
      latitude: c.latitude,
      longitude: c.longitude,
    );
  }

  void toggleInterest(String interest) {
    if (interests.contains(interest)) {
      if (interests.length > 1) interests.remove(interest);
    } else {
      interests.add(interest);
    }
    notifyListeners();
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
  /// The list covers the whole route, most visited first, so a trip that
  /// starts in one city still offers the other towns along the way.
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
      final visits = b.visitors.compareTo(a.visitors);
      if (visits != 0) return visits;
      final da = from == null ? (_routeProgressKm(a) ?? 999) : (_travelKm(from, a) ?? 999);
      final db = from == null ? (_routeProgressKm(b) ?? 999) : (_travelKm(from, b) ?? 999);
      final c = da.compareTo(db);
      if (c != 0) return c;
      return b.rating.compareTo(a.rating);
    });
    return list;
  }

  /// Along-route suggestions not yet on any day (for discovery UI / map).
  List<RouteSpotSuggestion> get unassignedAlongRouteSuggestions {
    final used = assignedSpotNames;
    return [
      for (final r in visibleSuggestions)
        if (!used.contains(r.spot.name)) r,
    ];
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
        final err = assignSpotToDay(spot, d);
        if (err == null) {
          added++;
          placed = true;
          // Re-sort that day by road progress after insert.
          _sortDayByRouteProgress(d);
          break;
        }
      }
      if (!placed) {
        dayCapacityWarning =
            'Some selected spots need more days (max $absoluteMaxSpotsPerDay/day).';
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

  /// Where [dayIndex] starts: the trip start on Day 1, else the last spot of
  /// the closest earlier day that has spots.
  TripPlace? dayStartPlace(int dayIndex) {
    final days = spotsByDay;
    for (var d = math.min(dayIndex, days.length) - 1; d >= 0; d--) {
      if (days[d].isNotEmpty) return _placeOfSpot(days[d].last);
    }
    return _startPlace;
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

  int get maxSpotsPerDay => absoluteMaxSpotsPerDay;

  /// Comfortable pace suggestion (same as the hard day cap).
  int get suggestedSpotsPerDay => absoluteMaxSpotsPerDay;

  /// Hard cap: each day can have at most 4 tourist spots.
  static const int absoluteMaxSpotsPerDay = 4;

  /// A planned day starts at 8:00 AM and should finish by 6:00 PM.
  static const int dayEndMinutes = 18 * 60;

  /// Load route spots, then open day assignment. A new route is filled
  /// automatically with the most visited spots along the whole route.
  Future<void> goToItinerary() async {
    final err = tripInfoValidationError();
    if (err != null) throw StateError(err);
    step = TripWizardStep.itinerary;
    notifyListeners();
    await calculateRouteAndSuggestions();
    final routeKey = _routeKey;
    if (routeKey != _plannedRouteKey) {
      final onRoute = {for (final r in routeSuggestions) r.spot.name};
      selectedSpots.removeWhere((s) => !onRoute.contains(s.name));
      spotStartMinutesOverride.clear();
      _endedDays.clear();
      _clearOrderLocks();
      _userDayCount = tripDays;
      _applyMostVisitedPlan();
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
    notifyListeners();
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

  /// Add [spot] to [dayIndex]. Moves it if it was on another day.
  /// Soft day length used when auto-packing (stay + travel + meal).
  static const int realisticDayMinutesBudget = 9 * 60; // 9 hours

  /// Hard-stops at [absoluteMaxSpotsPerDay] (4) per day.
  String? assignSpotToDay(TouristSpot spot, int dayIndex) {
    _ensureDayBuckets();
    if (dayIndex < 0 || dayIndex >= daySpotAssignments.length) {
      return 'Invalid day.';
    }
    if (!isSelected(spot)) {
      selectedSpots.add(spot);
    }
    final day = daySpotAssignments[dayIndex];
    if (day.any((s) => s.name == spot.name)) {
      return 'Already on this day.';
    }
    if (day.length >= absoluteMaxSpotsPerDay) {
      return 'Day ${dayIndex + 1} already has $absoluteMaxSpotsPerDay spots. '
          'Move some to another day first.';
    }
    _removeSpotFromAllDays(spot);
    // An ended day keeps the user's chosen last spot at the end.
    if (isDayEnded(dayIndex) && day.isNotEmpty) {
      day.insert(day.length - 1, spot);
    } else {
      day.add(spot);
    }
    notifyListeners();
    _scheduleRoadRefresh();
    return null;
  }

  /// Add a route / catalog spot onto a day (also adds to [selectedSpots] if needed).
  String? addCatalogSpotToDay(TouristSpot spot, int dayIndex) =>
      assignSpotToDay(spot, dayIndex);

  /// Move [spot] from its current day to [toDayIndex].
  String? moveSpotToDay(TouristSpot spot, int toDayIndex) =>
      assignSpotToDay(spot, toDayIndex);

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
    notifyListeners();
    _scheduleRoadRefresh();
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
    notifyListeners();
    _scheduleRoadRefresh();
  }

  void _scheduleRoadRefresh() {
    unawaited(refreshRoadTravelEstimates());
  }

  Future<void> redistributeEvenly() => suggestRouteDayPlan();

  /// Fills the selected travel days with the most visited spots on the route.
  /// Towns are shared so the plan is not only the starting city, and each day
  /// stops at 6:00 PM or at [absoluteMaxSpotsPerDay].
  Future<void> suggestRouteDayPlan() async {
    loadingDayPlan = true;
    notifyListeners();
    final visits = MostVisitedTouristSpotsService.instance;
    visits.retain();
    try {
      if (routeSuggestions.isEmpty && start != null && end != null) {
        await calculateRouteAndSuggestions();
      }
      await _waitForMostVisitedReady(visits);

      final userDays = tripDays < 1 ? 1 : tripDays;
      final local = isLocalMunicipalityTrip;
      final candidates = _suggestPlanCandidates(
        preferNearby: local || userDays == 1,
      );
      final capacity = userDays * absoluteMaxSpotsPerDay;
      var pool = candidates.take(capacity).toList(growable: false);

      final buckets = List.generate(userDays, (_) => <TouristSpot>[]);
      if (pool.isEmpty) {
        daySpotAssignments = buckets;
        selectedSpots.clear();
        _endedDays.clear();
        _clearOrderLocks();
        spotStartMinutesOverride.clear();
        _userDayCount = userDays;
        dayCapacityWarning = null;
        algorithmInsight = local
            ? 'No suitable tourist spots found in ${start?.shortName ?? start?.name ?? 'this municipality'} yet.'
            : 'No most-visited spots with QR check-ins found along this route yet.';
        suggestedStayByDay.clear();
        // Keep chosenStayByDay — user picks are never auto-removed.
        return;
      }

      // Prefetch real road legs so packing uses routing durations, not guesses.
      await RoadTravelService.instance.prefetchSpotLegs(
        stops: [
          for (final s in pool)
            (lat: s.latitude, lng: s.longitude, place: s.location),
        ],
        mode: transportMode,
      );
      if (local || userDays == 1) {
        pool = await _orderSpotsByRoadFromStart(pool);
      }

      final packed = _packSpotsIntoSelectedDays(
        ordered: pool,
        days: userDays,
      );
      for (var d = 0; d < userDays; d++) {
        buckets[d] = List<TouristSpot>.from(packed[d]);
      }

      daySpotAssignments = [
        for (final day in buckets) List<TouristSpot>.from(day),
      ];
      _endedDays.clear();
      _clearOrderLocks();
      spotStartMinutesOverride.clear();
      _userDayCount = userDays;

      selectedSpots
        ..clear()
        ..addAll([for (final d in buckets) ...d]);

      showNearbyStays = true;
      showAllNearbyStays = false;
      await _refreshSuggestedStaysForDays();

      final placed = buckets.fold<int>(0, (sum, day) => sum + day.length);
      final moreAvailable = candidates.length > placed;
      final areaLabel = local
          ? 'in ${start?.shortName.isNotEmpty == true ? start!.shortName : start!.name}'
          : 'along your route';
      dayCapacityWarning = moreAvailable
          ? 'Showing $placed spot${placed == 1 ? '' : 's'} that fit '
              'your $userDays day${userDays == 1 ? '' : 's'} (travel + visit time). '
              'Add more days to include other popular stops $areaLabel.'
          : null;
      algorithmInsight = placed == 0
          ? null
          : 'Suggested $placed destination${placed == 1 ? '' : 's'} $areaLabel '
              'for $userDays day${userDays == 1 ? '' : 's'}, '
              'using road travel time, visit duration, and rest buffers.';
      await refreshRoadTravelEstimates();
    } finally {
      visits.release();
      loadingDayPlan = false;
      notifyListeners();
    }
  }

  /// Firestore id of the generated plan. Finish updates this same document
  /// from draft to completed so an abandoned plan is not counted twice.
  String? draftTripId;

  void _applyMostVisitedPlan() {
    final userDays = tripDays < 1 ? 1 : tripDays;
    final attractions = [
      for (final spot in routeSpotPool)
        if (!spot.isHotel) spot,
    ];
    final planned = planMostVisitedDays<TouristSpot>(
      stops: [
        for (final spot in attractions)
          MostVisitedStop(
            spot: spot,
            visitors: spot.visitors,
            routeIndex: _routeIndexOfSpot(spot),
          ),
      ],
      tripDays: userDays,
      dayStartMinutes: dayStartMinutesFor(0),
      dayEndMinutes: dayEndMinutes,
      maxSpotsPerDay: absoluteMaxSpotsPerDay,
      travelMinutes: (from, to) => _legMinutes(from, to),
      stayMinutes: (spot) => spot.isHotel ? 30 : estimatedStayMinutes(spot),
    );
    daySpotAssignments = [
      for (final day in planned) List<TouristSpot>.from(day),
    ];
    _placeOvernightLodging();
    _fitPlanToBudget();
    _endedDays.clear();
    _clearOrderLocks();
    spotStartMinutesOverride.clear();
    _userDayCount = userDays;
    _syncSelectedFromDays();

    final placed = selectedSpots.where((s) => !s.isHotel).length;
    final towns = selectedSpots.map((s) => s.location.trim()).toSet()
      ..removeWhere((name) => name.isEmpty);
    final cost = estimatedTotalPhp;
    final budget = budgetPhp.round();
    final fit = cost <= budget
        ? 'within the ${formatFarePhp(budget)} budget'
        : '${formatFarePhp(cost - budget)} over the ${formatFarePhp(budget)} budget';
    dayCapacityWarning = null;
    algorithmInsight = placed == 0
        ? null
        : 'From ${start?.shortName ?? start?.name ?? 'start'} to '
            '${end?.shortName ?? end?.name ?? 'end'}: '
            '$placed spot${placed == 1 ? '' : 's'}'
            '${towns.length > 1 ? ' in ${towns.length} towns' : ''}. '
            'Estimated cost ${formatFarePhp(cost)}, $fit.';
    unawaited(_persistDraft());
  }

  void _syncSelectedFromDays() {
    selectedSpots
      ..clear()
      ..addAll([for (final day in daySpotAssignments) ...day]);
  }

  /// One lodging per night in the town where that day ends.
  ///
  /// Constraint greedy: same municipality as the last stop, nightly rate at
  /// or under the budget share for that night, then the lowest rate. This is
  /// the practical choice for lodging (the full orienteering-plus-hotel
  /// problem is not solvable exactly at this size).
  void _placeOvernightLodging() {
    if (!needsAccommodation) return;
    final nightsToCover = math.min(nights, daySpotAssignments.length);
    final perNight = budgetPhp <= 0
        ? 0
        : (budgetPhp / (nights < 1 ? 1 : nights) / math.max(1, (travelers + 1) ~/ 2))
            .floor();
    for (var d = 0; d < nightsToCover; d++) {
      final day = daySpotAssignments[d];
      if (day.isEmpty || day.any((s) => s.isHotel)) continue;
      final hotel = _cheapestLodging(day.last.location, perNight);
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

  void _fitPlanToBudget() {
    final budget = budgetPhp.round();
    if (budget <= 0) return;
    String? startAnchor;
    String? endAnchor;
    for (final day in daySpotAssignments) {
      for (final spot in day) {
        if (spot.isHotel) continue;
        startAnchor ??= spot.name;
        endAnchor = spot.name;
      }
    }
    final protected = {if (startAnchor != null) startAnchor, if (endAnchor != null) endAnchor};
    daySpotAssignments = fitDaysToBudget<TouristSpot>(
      days: daySpotAssignments,
      budget: budget,
      totalCost: _priceDays,
      value: (spot) => spot.isHotel ? -1 : spot.visitors,
      protect: (spot) => protected.contains(spot.name),
    );
  }

  /// Entrance, food, and lodging for [days]. Transport is added in the
  /// displayed estimated total after the plan is chosen.
  int _priceDays(List<List<TouristSpot>> days) {
    final spots = [for (final day in days) ...day];
    var cost = 0;
    var hasFood = false;
    var hasHotel = false;
    final rooms = travelers < 1 ? 1 : ((travelers + 1) ~/ 2);
    for (final spot in spots) {
      cost += parseSpotEntranceFee(spot) * travelers;
      final food = parsePesoAmountFromText(spot.foodAndDrinksPrice);
      if (food != null) {
        hasFood = true;
        cost += food.round() * travelers;
      }
      if (!spot.isHotel) continue;
      hasHotel = true;
      final rate = parsePesoAmountFromText(spot.priceRange)?.round() ?? 1500;
      cost += rate * rooms;
    }
    if (!hasFood) {
      cost += 250 * travelers * (tripDays < 1 ? 1 : tripDays);
    }
    if (!hasHotel && needsAccommodation) {
      final nightCount = nights < 1 ? 1 : nights;
      cost += 1200 * nightCount * rooms;
    }
    return cost;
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

  int _routeIndexOfSpot(TouristSpot spot) {
    final onRoute = municipalitiesOnRoute;
    final spotIdx = roadTableIndexFor(spot.location);
    final loc = normalizeMunicipalityName(spot.location);
    for (var i = 0; i < onRoute.length; i++) {
      if (spotIdx != null && _roadIndexOf(onRoute[i]) == spotIdx) return i;
      if (municipalityAliases(onRoute[i]).any(
        (a) =>
            a.isNotEmpty && (loc == a || loc.contains(a) || a.contains(loc)),
      )) {
        return i;
      }
    }
    return onRoute.length;
  }

  int _legMinutes(TouristSpot? from, TouristSpot to) {
    if (from == null) return 0;
    final km = _travelKm(_placeOfSpot(from), to);
    if (km == null || km <= 0) return 15;
    return travelMinutesForKm(km, transportMode);
  }

  /// Ordered candidate spots for Suggest plan (deduped).
  /// Prefer QR most-visited; fill from route suggestions / local catalog.
  List<TouristSpot> _suggestPlanCandidates({required bool preferNearby}) {
    final visits = MostVisitedTouristSpotsService.instance;
    final seen = <String>{};
    final out = <TouristSpot>[];

    void addAll(Iterable<TouristSpot> spots) {
      for (final s in spots) {
        if (!seen.add(s.name)) continue;
        out.add(s);
      }
    }

    addAll(mostVisitedSpotsAlongRoute());

    // Fallback / fill: corridor or local municipality catalog spots.
    final extras = <({TouristSpot spot, int visits, double nearKm})>[];
    for (final r in routeSuggestions) {
      if (seen.contains(r.spot.name)) continue;
      extras.add((
        spot: r.spot,
        visits: visits.visitCountForSpot(r.spot),
        nearKm: _distanceFromTripStartKm(r.spot) ?? r.distanceFromRouteKm,
      ));
    }
    if (isLocalMunicipalityTrip && start != null) {
      for (final spot in allSpots) {
        if (seen.contains(spot.name)) continue;
        if (!touristSpotBelongsToMunicipality(spot, start!)) continue;
        extras.add((
          spot: spot,
          visits: visits.visitCountForSpot(spot),
          nearKm: _distanceFromTripStartKm(spot) ?? 999,
        ));
      }
    }
    extras.sort((a, b) {
      if (preferNearby) {
        final byNear = a.nearKm.compareTo(b.nearKm);
        if (byNear != 0) return byNear;
      }
      final byVisits = b.visits.compareTo(a.visits);
      if (byVisits != 0) return byVisits;
      final byInterest =
          _interestScore(b.spot).compareTo(_interestScore(a.spot));
      if (byInterest != 0) return byInterest;
      return b.spot.rating.compareTo(a.spot.rating);
    });
    addAll(extras.map((e) => e.spot));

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

  /// Pack spots into exactly [days] buckets using visit + road travel time.
  /// Never creates extra days beyond [days].
  List<List<TouristSpot>> _packSpotsIntoSelectedDays({
    required List<TouristSpot> ordered,
    required int days,
  }) {
    final n = days < 1 ? 1 : days;
    final buckets = List.generate(n, (_) => <TouristSpot>[]);
    if (ordered.isEmpty) return buckets;

    var day = 0;
    for (final spot in ordered) {
      if (day >= n) break;

      bool fits(List<TouristSpot> daySpots) {
        if (daySpots.length >= absoluteMaxSpotsPerDay) return false;
        final startMin = dayStartMinutesFor(day);
        final budget = (kDefaultDayEndMinutes - startMin).clamp(60, 14 * 60);
        final minutes = estimatePackedDayMinutes(
          spots: daySpots,
          transportMode: transportMode,
          travelers: travelers,
        );
        return minutes <= budget;
      }

      final trial = [...buckets[day], spot];
      if (fits(trial)) {
        buckets[day].add(spot);
        continue;
      }
      // Always keep at least one spot on a day (timeline soft-trims stay).
      if (buckets[day].isEmpty) {
        buckets[day].add(spot);
        continue;
      }
      // Current day full — move to next selected day only (never invent days).
      if (day + 1 >= n) break;
      day++;
      buckets[day].add(spot);
    }
    return buckets;
  }

  /// Closest lodging hint per day. Never overwrites or removes [chosenStayByDay].
  Future<void> _refreshSuggestedStaysForDays() async {
    suggestedStayByDay.clear();
    final finder = NearbyStayFinder.instance;
    for (var day = 0; day < daySpotAssignments.length; day++) {
      final spots = daySpotAssignments[day];
      if (spots.isEmpty) continue;
      final stay = await finder.closest(spots.last);
      if (stay != null) suggestedStayByDay[day] = stay;
    }
  }

  void chooseStayForDay(int dayIndex, NearbyStay stay) {
    chosenStayByDay[dayIndex] = stay;
    showNearbyStays = true;
    notifyListeners();
  }

  void clearChosenStayForDay(int dayIndex) {
    if (!chosenStayByDay.containsKey(dayIndex)) return;
    chosenStayByDay.remove(dayIndex);
    notifyListeners();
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

  /// Trip-area spots ranked by verified QR visits (highest first).
  /// Spots with zero check-ins are excluded.
  /// Local loop (start == end): only spots in that municipality.
  List<TouristSpot> mostVisitedSpotsAlongRoute() {
    final visits = MostVisitedTouristSpotsService.instance;
    final local = isLocalMunicipalityTrip;
    final localMuni = local ? start : null;
    final onRouteMunis = <String>{
      for (final m in municipalitiesOnRoute) ...[
        m.name.trim().toLowerCase(),
        if (m.shortName.trim().isNotEmpty) m.shortName.trim().toLowerCase(),
      ],
    };
    if (localMuni != null) {
      onRouteMunis.add(localMuni.name.trim().toLowerCase());
      if (localMuni.shortName.trim().isNotEmpty) {
        onRouteMunis.add(localMuni.shortName.trim().toLowerCase());
      }
    }
    final seen = <String>{};
    final scored = <({TouristSpot spot, int count})>[];

    void consider(TouristSpot spot) {
      if (localMuni != null &&
          !touristSpotBelongsToMunicipality(spot, localMuni)) {
        return;
      }
      if (!seen.add(spot.name)) return;
      final count = visits.visitCountForSpot(spot);
      if (count <= 0) return;
      scored.add((spot: spot, count: count));
    }

    for (final r in routeSuggestions) {
      consider(r.spot);
    }
    // Include QR most-visited destinations in municipalities on this route.
    for (final row in visits.ranked) {
      if (localMuni != null) {
        if (touristSpotBelongsToMunicipality(row.spot, localMuni)) {
          consider(row.spot);
        }
        continue;
      }
      final loc = row.municipality.trim().toLowerCase();
      final spotLoc = row.spot.location.trim().toLowerCase();
      final onRoute = onRouteMunis.any(
        (m) =>
            m.isNotEmpty &&
            (loc.contains(m) ||
                m.contains(loc) ||
                spotLoc.contains(m) ||
                m.contains(spotLoc)),
      );
      if (onRoute) consider(row.spot);
    }

    scored.sort((a, b) {
      final byVisits = b.count.compareTo(a.count);
      if (byVisits != 0) return byVisits;
      if (local || tripDays == 1) {
        final da = _distanceFromTripStartKm(a.spot) ?? 9999;
        final db = _distanceFromTripStartKm(b.spot) ?? 9999;
        final byNear = da.compareTo(db);
        if (byNear != 0) return byNear;
      }
      return a.spot.name.compareTo(b.spot.name);
    });
    return [for (final e in scored) e.spot];
  }

  Future<void> _waitForMostVisitedReady(
    MostVisitedTouristSpotsService visits,
  ) async {
    if (visits.ready) return;
    final completer = Completer<void>();
    void onRev() {
      if (visits.ready && !completer.isCompleted) completer.complete();
    }

    visits.revision.addListener(onRev);
    try {
      await completer.future.timeout(
        const Duration(seconds: 8),
        onTimeout: () {},
      );
    } finally {
      visits.revision.removeListener(onRev);
    }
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

      if (municipalitiesOnRoadBetween(s, e) == null && roadPoints.isNotEmpty) {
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
    out.sort((a, b) {
      final d = a.distanceFromRouteKm.compareTo(b.distanceFromRouteKm);
      if (d != 0) return d;
      final interest = _interestScore(b.spot).compareTo(_interestScore(a.spot));
      if (interest != 0) return interest;
      return b.spot.rating.compareTo(a.spot.rating);
    });
    return out;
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

    void addSuggestion(TouristSpot spot, double distKm, Municipality? muni) {
      if (!seen.add(spot.name)) return;
      out.add(
        RouteSpotSuggestion(
          spot: spot,
          distanceFromRouteKm: distKm,
          municipality: muni,
        ),
      );
    }

    // 1) Road polyline: any catalog spot within [maxDistanceFromRouteKm]
    //    (province-wide — not limited to start/end municipality).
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

    out.sort((a, b) {
      final visits = b.spot.visitors.compareTo(a.spot.visitors);
      if (visits != 0) return visits;
      final interestA = _interestScore(a.spot);
      final interestB = _interestScore(b.spot);
      if (interestA != interestB) return interestB.compareTo(interestA);
      return b.spot.rating.compareTo(a.spot.rating);
    });
    return out;
  }

  int _interestScore(TouristSpot spot) {
    var score = 0;
    final type = spot.type.toLowerCase();
    final category = spot.category.toLowerCase();
    final desc = spot.description.toLowerCase();
    for (final i in interests) {
      final t = i.toLowerCase();
      if (category == t || category.contains(t) || t.contains(category)) {
        score += 4;
      }
      if (type.contains(t) || desc.contains(t) || t.contains(type)) {
        score += 3;
      }
      // Map common interest → spot type
      if (t == 'beaches' &&
          (type.contains('beach') || category.contains('beach'))) {
        score += 3;
      }
      if (t == 'nature' &&
          (type.contains('nature') ||
              type.contains('adventure') ||
              category.contains('nature'))) {
        score += 2;
      }
      if (t == 'food' &&
          (type.contains('food') ||
              type.contains('relaxation') ||
              category.contains('food'))) {
        score += 2;
      }
      if (t == 'historical places' &&
          (type.contains('histor') || category.contains('histor'))) {
        score += 3;
      }
      if (t == 'culture' &&
          (type.contains('cultur') || category.contains('cultur'))) {
        score += 2;
      }
    }
    return score;
  }

  List<RouteSpotSuggestion> get visibleSuggestions {
    var list = List<RouteSpotSuggestion>.from(routeSuggestions);

    // Prefer interest matches first; "show more" reveals the rest.
    if (!showAllNearby) {
      final preferred = list.where((s) => _interestScore(s.spot) > 0).toList();
      if (preferred.isNotEmpty) list = preferred;
    }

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

  bool get overBudget => estimatedTotalPhp > budgetPhp.round();

  double get budgetUsageRatio {
    if (budgetPhp <= 0) return 1;
    return estimatedTotalPhp / budgetPhp;
  }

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
    return estimatePackedDayMinutes(
      spots: spotsByDay[dayIndex],
      transportMode: transportMode,
      travelers: travelers,
    );
  }

  TouristRouteEstimate dayRouteEstimate(int dayIndex) {
    final cached = _roadEstimatesByDay[dayIndex];
    if (cached != null) return cached;
    final spots = spotsByDay[dayIndex];
    if (spots.isEmpty) {
      return TouristRouteEstimate(
        legs: const [],
        mode: transportMode,
        tourists: travelers,
        loading: loadingRoadTravel,
      );
    }
    // Sync view from road cache (pending legs until refresh finishes).
    return buildRouteEstimate(
      orderedStops: spots,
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

  /// Full day timeline (travel / visit / meal) for UI.
  List<DayTimelineBlock> dayTimeline(int dayIndex) {
    final spots = spotsByDay[dayIndex];
    final overrides = <int?>[
      for (final s in spots) spotStartOverride(dayIndex, s),
    ];
    return buildDayTimeline(
      spots: spots,
      transportMode: transportMode,
      dayStartMinutes: dayStartMinutesFor(dayIndex),
      startOverrides: overrides,
      travelers: travelers,
    );
  }

  /// Suggested visit start times for a day (minutes from midnight).
  /// Uses overrides when set; otherwise chains stay + travel + breaks.
  List<int> suggestedStartMinutesForDay(int dayIndex) {
    return visitStartMinutesFromTimeline(dayTimeline(dayIndex));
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
