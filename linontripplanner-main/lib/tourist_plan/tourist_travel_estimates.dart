import 'dart:math' as math;

import 'package:google_maps_flutter/google_maps_flutter.dart';

import '../data.dart';
import '../municipal_road_distances.dart';
import '../municipality_bus_terminals.dart';
import '../services/road_travel_service.dart';
import '../trip_route_fare_service.dart';

/// Max attractions a tourist may put on one trip plan.
const int kMaxTouristAttractions = 5;

/// Hard cap for sightseeing / check-in blocks in a day plan (minutes).
const int kMaxVisitMinutesPerSpot = 30;

/// Max visit length when packing / displaying a day plan (always ≤30 min).
/// Leftover clock is filled by adding suitable destinations, not by stretching
/// stays past [kMaxVisitMinutesPerSpot].
int maxVisitMinutesForTransport(String mode) {
  return kMaxVisitMinutesPerSpot;
}

/// Display labels for transport modes (tourist-friendly).
String transportModeLabel(String mode) {
  switch (mode) {
    case 'Public Transport':
      return 'Public Transport';
    default:
      return mode;
  }
}

/// Suggested visit duration at an attraction (minutes).
///
/// Always ≤ [kMaxVisitMinutesPerSpot]. Lodging (`type == hotel`) uses a short
/// check-in buffer — overnight stays are not daytime sightseeing blocks.
/// Note: [TouristSpot.isHotel] also matches Food/Relaxation; do not use it here.
int estimatedStayMinutes(TouristSpot spot) {
  if (spot.type == 'hotel') return kMaxVisitMinutesPerSpot;
  final int minutes;
  switch (spot.type) {
    case 'Food':
      minutes = 20;
      break;
    case 'Culture':
      minutes = 20;
      break;
    case 'Relaxation':
      minutes = 25;
      break;
    case 'Nature':
    case 'Adventure':
      minutes = 30;
      break;
    default:
      minutes = 25;
  }
  return minutes.clamp(1, kMaxVisitMinutesPerSpot);
}

/// Soft ranking hint only — **not** for final itinerary distance labels.
/// Prefer [RoadTravelService] / [buildRouteEstimateFromRouting].
double? spotDistanceKm(TouristSpot a, TouristSpot b) {
  final cached = RoadTravelService.instance.cachedBetweenSpots(
    fromLat: a.latitude,
    fromLng: a.longitude,
    toLat: b.latitude,
    toLng: b.longitude,
    mode: 'Car',
  );
  if (cached != null && cached.isResolved) return cached.distanceKm;

  final road = roadDistanceKmBetween(a.location, b.location);
  if (road != null && road > 0) return road;

  final lat1 = a.latitude;
  final lon1 = a.longitude;
  final lat2 = b.latitude;
  final lon2 = b.longitude;
  if (lat1 == null || lon1 == null || lat2 == null || lon2 == null) return null;
  // Ranking fallback only (never shown as resolved road distance).
  return haversineDistanceKm(lat1, lon1, lat2, lon2) * 1.25;
}

/// Soft minutes from km when only a road-table / haversine km is known.
/// Uses the same transport-mode conversion as [RoadTravelService] so matrix
/// fallbacks stay aligned with routed itinerary legs.
/// Prefer [RoadTravelService] for Trip Planner itinerary labels when cached.
int travelMinutesForKm(double km, String mode) {
  if (km <= 0) return 0;
  // Provincial free-flow car baseline used only to synthesize driving seconds
  // when the routing stack has not returned a duration yet.
  const carSpeedKmh = 38.0;
  final drivingSeconds = (km / carSpeedKmh) * 3600.0;
  return RoadTravelService.minutesForTransportMode(
    drivingSeconds: drivingSeconds,
    distanceKm: km,
    mode: mode,
  );
}

/// Fuel / private vehicle cost per km (PHP).
double _costPerKm(String mode) {
  switch (mode) {
    case 'Motorcycle':
      return 3.5;
    case 'Car':
      return 9.0;
    case 'Public Transport':
      return 0;
    default:
      return 0;
  }
}

int privateTransportCostPhp(double km, String mode, {int tourists = 1}) {
  if (mode == 'Public Transport') return 0;
  final perVehicle = (km * _costPerKm(mode)).round();
  if (mode == 'Car' || mode == 'Motorcycle') {
    return perVehicle;
  }
  return perVehicle * math.max(1, tourists);
}

class TouristLegEstimate {
  final TouristSpot from;
  final TouristSpot to;
  final double distanceKm;
  final int travelMinutes;
  final int transportFeePhp;
  final String mode;
  final String? boardAt;
  final String? getOffAt;
  final String? routeHint;

  /// True when distance/time came from ORS/OSRM/Google road routing.
  final bool fromRouting;

  /// True when the road network could not connect these points.
  final bool unreachable;

  /// True while a routing request has not completed yet.
  final bool pending;

  final List<LatLng>? polyline;

  const TouristLegEstimate({
    required this.from,
    required this.to,
    required this.distanceKm,
    required this.travelMinutes,
    required this.transportFeePhp,
    required this.mode,
    this.boardAt,
    this.getOffAt,
    this.routeHint,
    this.fromRouting = false,
    this.unreachable = false,
    this.pending = false,
    this.polyline,
  });

  String get distanceLabel {
    if (pending) return 'Routing…';
    if (unreachable) return 'No road route';
    if (distanceKm <= 0) return '-';
    return '${distanceKm.toStringAsFixed(1)} km';
  }

  String get timeLabel {
    if (pending) return '…';
    if (unreachable) return '—';
    if (travelMinutes <= 0) return '-';
    if (travelMinutes < 60) return '$travelMinutes min';
    final h = travelMinutes ~/ 60;
    final m = travelMinutes % 60;
    return m == 0 ? '${h}h' : '${h}h ${m}m';
  }
}

class TouristRouteEstimate {
  final List<TouristLegEstimate> legs;
  final String mode;
  final int tourists;
  final bool loading;
  final String? routeError;

  const TouristRouteEstimate({
    required this.legs,
    required this.mode,
    this.tourists = 1,
    this.loading = false,
    this.routeError,
  });

  double get totalDistanceKm => legs
      .where((l) => l.fromRouting && !l.unreachable)
      .fold(0.0, (s, l) => s + l.distanceKm);

  int get totalTravelMinutes => legs
      .where((l) => l.fromRouting && !l.unreachable)
      .fold(0, (s, l) => s + l.travelMinutes);

  int get totalTransportFeePhp =>
      legs.fold(0, (s, l) => s + l.transportFeePhp);

  bool get isEmpty => legs.isEmpty;

  bool get hasUnreachableLeg => legs.any((l) => l.unreachable);

  bool get allFromRouting =>
      legs.isNotEmpty && legs.every((l) => l.fromRouting && !l.unreachable);
}

/// Sync estimate using the road-travel cache when present.
/// Missing cache entries are marked [TouristLegEstimate.pending] — never
/// filled with silent Haversine values for display.
TouristRouteEstimate buildRouteEstimate({
  required List<TouristSpot> orderedStops,
  required String mode,
  int tourists = 1,
  TripRouteFareBreakdown? publicTransportFares,
}) {
  if (orderedStops.length < 2) {
    return TouristRouteEstimate(legs: const [], mode: mode, tourists: tourists);
  }

  final roads = RoadTravelService.instance;
  final legs = <TouristLegEstimate>[];
  for (var i = 0; i < orderedStops.length - 1; i++) {
    final from = orderedStops[i];
    final to = orderedStops[i + 1];
    final cached = roads.cachedBetweenSpots(
      fromLat: from.latitude,
      fromLng: from.longitude,
      toLat: to.latitude,
      toLng: to.longitude,
      mode: mode,
    );
    legs.add(
      _legFromCacheOrPending(
        from: from,
        to: to,
        mode: mode,
        tourists: tourists,
        cached: cached,
        publicTransportFares: publicTransportFares,
      ),
    );
  }

  return TouristRouteEstimate(legs: legs, mode: mode, tourists: tourists);
}

/// Fetches real road distance/duration for each consecutive pair.
Future<TouristRouteEstimate> buildRouteEstimateFromRouting({
  required List<TouristSpot> orderedStops,
  required String mode,
  int tourists = 1,
  TripRouteFareBreakdown? publicTransportFares,
  bool includeReturnToStart = false,
  TouristSpot? returnTo,
}) async {
  if (orderedStops.length < 2 &&
      !(includeReturnToStart && orderedStops.isNotEmpty && returnTo != null)) {
    return TouristRouteEstimate(legs: const [], mode: mode, tourists: tourists);
  }

  final sequence = List<TouristSpot>.from(orderedStops);
  if (includeReturnToStart &&
      returnTo != null &&
      sequence.isNotEmpty &&
      sequence.last.name != returnTo.name) {
    sequence.add(returnTo);
  }

  if (sequence.length < 2) {
    return TouristRouteEstimate(legs: const [], mode: mode, tourists: tourists);
  }

  final roads = RoadTravelService.instance;
  final rawLegs = await roads.prefetchSpotLegs(
    stops: [
      for (final s in sequence)
        (lat: s.latitude, lng: s.longitude, place: s.location),
    ],
    mode: mode,
  );

  final legs = <TouristLegEstimate>[];
  String? firstError;
  for (var i = 0; i < rawLegs.length; i++) {
    final from = sequence[i];
    final to = sequence[i + 1];
    final raw = rawLegs[i];
    if (raw.unreachable && firstError == null) {
      firstError = raw.error ??
          'No road route from ${from.displayName} to ${to.displayName}.';
    }
    legs.add(
      _legFromRoadResult(
        from: from,
        to: to,
        mode: mode,
        tourists: tourists,
        raw: raw,
        publicTransportFares: publicTransportFares,
      ),
    );
  }

  return TouristRouteEstimate(
    legs: legs,
    mode: mode,
    tourists: tourists,
    routeError: firstError,
  );
}

TouristLegEstimate _legFromCacheOrPending({
  required TouristSpot from,
  required TouristSpot to,
  required String mode,
  required int tourists,
  required RoadLegResult? cached,
  TripRouteFareBreakdown? publicTransportFares,
}) {
  if (from.latitude == null ||
      from.longitude == null ||
      to.latitude == null ||
      to.longitude == null) {
    return TouristLegEstimate(
      from: from,
      to: to,
      distanceKm: 0,
      travelMinutes: 0,
      transportFeePhp: 0,
      mode: mode,
      unreachable: true,
      routeHint: 'Missing coordinates — cannot calculate a road route.',
    );
  }
  if (cached == null) {
    return TouristLegEstimate(
      from: from,
      to: to,
      distanceKm: 0,
      travelMinutes: 0,
      transportFeePhp: 0,
      mode: mode,
      pending: true,
      routeHint: 'Calculating road distance…',
    );
  }
  return _legFromRoadResult(
    from: from,
    to: to,
    mode: mode,
    tourists: tourists,
    raw: cached,
    publicTransportFares: publicTransportFares,
  );
}

TouristLegEstimate _legFromRoadResult({
  required TouristSpot from,
  required TouristSpot to,
  required String mode,
  required int tourists,
  required RoadLegResult raw,
  TripRouteFareBreakdown? publicTransportFares,
}) {
  if (raw.unreachable || !raw.fromRouting) {
    return TouristLegEstimate(
      from: from,
      to: to,
      distanceKm: 0,
      travelMinutes: 0,
      transportFeePhp: 0,
      mode: mode,
      unreachable: true,
      routeHint: raw.error ??
          'No accessible road route between these destinations.',
    );
  }

  final km = raw.distanceKm;
  final minutes = raw.durationMinutes;
  var fee = 0;
  String? boardAt;
  String? getOffAt;
  String? hint;

  if (mode == 'Public Transport') {
    fee = _publicFareBetweenSpots(
      from,
      to,
      publicTransportFares,
      tourists: tourists,
      roadKm: km,
    );
    boardAt = _hubNameForSpot(from);
    getOffAt = _hubNameForSpot(to);
    hint = fee > 0
        ? 'Road routing + jeepney/bus hubs (estimated, not live traffic).'
        : 'Road distance from routing; ask locally for jeepney/bus links.';
  } else {
    fee = privateTransportCostPhp(km, mode, tourists: tourists);
    hint = mode == 'Motorcycle'
        ? 'Road distance from routing; motorcycle time estimated from driving profile (not live traffic).'
        : 'Road distance and driving time from routing (not live traffic).';
  }

  return TouristLegEstimate(
    from: from,
    to: to,
    distanceKm: km,
    travelMinutes: minutes,
    transportFeePhp: fee,
    mode: mode,
    boardAt: boardAt,
    getOffAt: getOffAt,
    routeHint: hint,
    fromRouting: true,
    polyline: raw.polyline,
  );
}

int _publicFareBetweenSpots(
  TouristSpot from,
  TouristSpot to,
  TripRouteFareBreakdown? fares, {
  int tourists = 1,
  double? roadKm,
}) {
  if (fares != null && fares.segments.isNotEmpty) {
    final fromLoc = from.location.trim().toLowerCase();
    final toLoc = to.location.trim().toLowerCase();
    for (final seg in fares.segments) {
      final a = seg.from.name.trim().toLowerCase();
      final b = seg.to.name.trim().toLowerCase();
      if ((a.contains(fromLoc) || fromLoc.contains(a)) &&
          (b.contains(toLoc) || toLoc.contains(b))) {
        return scaleTransportFareForTourists(seg.farePhp, tourists);
      }
    }
  }
  final km = roadKm ?? 10;
  final perPerson = math.max(15, (km * 2.5).round());
  return scaleTransportFareForTourists(perPerson, tourists);
}

String? _hubNameForSpot(TouristSpot spot) {
  for (final m in municipalities) {
    if (m.name == spot.location || m.shortName == spot.location) {
      return transportEndpointFor(m)?.name;
    }
  }
  return null;
}

String formatHoursMinutes(int totalMinutes) {
  if (totalMinutes <= 0) return '0 min';
  if (totalMinutes < 60) return '$totalMinutes min';
  final h = totalMinutes ~/ 60;
  final m = totalMinutes % 60;
  if (m == 0) return '$h hr';
  return '$h hr $m min';
}

/// Parse entrance fee string to int when possible.
int parseSpotEntranceFee(TouristSpot spot) {
  final raw = spot.entranceFee.trim();
  if (raw.isEmpty) return 0;
  final digits = raw.replaceAll(RegExp(r'[^\d]'), '');
  return int.tryParse(digits) ?? 0;
}
