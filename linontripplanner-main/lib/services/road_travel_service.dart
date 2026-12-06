import 'dart:async';

import 'package:google_maps_flutter/google_maps_flutter.dart';

import '../directions_service.dart';
import '../road_route_service.dart';

/// One road-network leg from the routing stack (ORS → OSRM → Google).
///
/// [distanceKm] / [durationMinutes] come from the provider. This is **not**
/// live traffic; OSRM/ORS return free-flow driving estimates.
class RoadLegResult {
  final double distanceKm;
  final int durationMinutes;
  final double? distanceMeters;
  final double? durationSeconds;
  final List<LatLng>? polyline;
  final bool fromRouting;
  final bool unreachable;
  final String? error;
  final String mode;

  const RoadLegResult({
    required this.distanceKm,
    required this.durationMinutes,
    required this.mode,
    this.distanceMeters,
    this.durationSeconds,
    this.polyline,
    this.fromRouting = true,
    this.unreachable = false,
    this.error,
  });

  const RoadLegResult.unreachable(String message, {required this.mode})
      : distanceKm = 0,
        durationMinutes = 0,
        distanceMeters = null,
        durationSeconds = null,
        polyline = null,
        fromRouting = false,
        unreachable = true,
        error = message;

  bool get isResolved => fromRouting && !unreachable;
}

/// Shared road distance / duration cache for Trip Planner itinerary + map.
///
/// Reuses [getDirectionsRoute] / [getRoadRouteThroughStops] (ORS primary,
/// then OSRM, then Google). Never invents Haversine as a successful result.
class RoadTravelService {
  RoadTravelService._();
  static final RoadTravelService instance = RoadTravelService._();

  final Map<String, RoadLegResult> _cache = {};
  final Map<String, Future<RoadLegResult>> _inFlight = {};

  static const int _maxCacheEntries = 200;

  void clearCache() {
    _cache.clear();
    _inFlight.clear();
  }

  /// Sync cache hit only — null when not yet routed.
  RoadLegResult? cachedBetweenPoints(
    LatLng from,
    LatLng to, {
    required String mode,
  }) {
    return _cache[_key(from, to, mode)];
  }

  RoadLegResult? cachedBetweenSpots({
    required double? fromLat,
    required double? fromLng,
    required double? toLat,
    required double? toLng,
    required String mode,
  }) {
    if (!_valid(fromLat, fromLng) || !_valid(toLat, toLng)) return null;
    return cachedBetweenPoints(
      LatLng(fromLat!, fromLng!),
      LatLng(toLat!, toLng!),
      mode: mode,
    );
  }

  Future<RoadLegResult> legBetweenPoints(
    LatLng from,
    LatLng to, {
    required String mode,
    String? fromPlace,
    String? toPlace,
  }) async {
    if (!_valid(from.latitude, from.longitude) ||
        !_valid(to.latitude, to.longitude)) {
      return RoadLegResult.unreachable(
        'Invalid coordinates for routing.',
        mode: mode,
      );
    }
    if (_nearlySame(from, to)) {
      return RoadLegResult(
        distanceKm: 0,
        durationMinutes: 0,
        distanceMeters: 0,
        durationSeconds: 0,
        polyline: [from, to],
        mode: mode,
      );
    }

    final key = _key(from, to, mode);
    final hit = _cache[key];
    if (hit != null) return hit;
    final pending = _inFlight[key];
    if (pending != null) return pending;

    final future = _fetchLeg(
      from: from,
      to: to,
      mode: mode,
      fromPlace: fromPlace,
      toPlace: toPlace,
    );
    _inFlight[key] = future;
    try {
      final result = await future;
      _remember(key, result);
      return result;
    } finally {
      if (identical(_inFlight[key], future)) {
        _inFlight.remove(key);
      }
    }
  }

  Future<RoadLegResult> _fetchLeg({
    required LatLng from,
    required LatLng to,
    required String mode,
    String? fromPlace,
    String? toPlace,
  }) async {
    DirectionsResult raw;
    final aPlace = (fromPlace ?? '').trim();
    final bPlace = (toPlace ?? '').trim();
    if (aPlace.isNotEmpty && bPlace.isNotEmpty) {
      raw = await getRoadRouteThroughStops(
        [
          (place: aPlace, point: from),
          (place: bPlace, point: to),
        ],
      );
    } else {
      raw = await getDirectionsRoute([from, to]);
    }

    // Direct retry if town-anchored routing failed.
    if ((raw.polyline == null || raw.polyline!.length < 2) &&
        aPlace.isNotEmpty) {
      raw = await getDirectionsRoute([from, to]);
    }

    final line = raw.polyline;
    final meters = raw.distanceMeters;
    final seconds = raw.durationSeconds;
    if (line == null ||
        line.length < 2 ||
        meters == null ||
        meters <= 0 ||
        seconds == null ||
        seconds < 0) {
      return RoadLegResult.unreachable(
        raw.errorMessage ??
            raw.errorStatus ??
            'No road route between these points.',
        mode: mode,
      );
    }

    // Snap ends to the requested pins so itinerary matches the map.
    final poly = List<LatLng>.from(line);
    if (!_nearlySame(poly.first, from)) poly.insert(0, from);
    if (!_nearlySame(poly.last, to)) poly.add(to);

    final minutes = _minutesForMode(
      drivingSeconds: seconds,
      mode: mode,
    );
    return RoadLegResult(
      distanceKm: meters / 1000.0,
      durationMinutes: minutes,
      distanceMeters: meters,
      durationSeconds: seconds,
      polyline: poly,
      mode: mode,
    );
  }

  /// Prefetch consecutive spot-to-spot legs (parallel).
  Future<List<RoadLegResult>> prefetchSpotLegs({
    required List<({double? lat, double? lng, String place})> stops,
    required String mode,
  }) async {
    if (stops.length < 2) return const [];
    final futures = <Future<RoadLegResult>>[];
    for (var i = 0; i < stops.length - 1; i++) {
      final a = stops[i];
      final b = stops[i + 1];
      if (!_valid(a.lat, a.lng) || !_valid(b.lat, b.lng)) {
        futures.add(
          Future.value(
            RoadLegResult.unreachable(
              'Missing coordinates for a destination.',
              mode: mode,
            ),
          ),
        );
        continue;
      }
      futures.add(
        legBetweenPoints(
          LatLng(a.lat!, a.lng!),
          LatLng(b.lat!, b.lng!),
          mode: mode,
          fromPlace: a.place,
          toPlace: b.place,
        ),
      );
    }
    return Future.wait(futures);
  }

  /// Driving-profile seconds → mode-aware minutes.
  /// Providers return free-flow **driving** time (not live traffic).
  static int _minutesForMode({
    required double drivingSeconds,
    required String mode,
  }) {
    var seconds = drivingSeconds;
    switch (mode) {
      case 'Motorcycle':
        // Same road geometry; typically a bit quicker on provincial roads.
        seconds *= 0.9;
        break;
      case 'Public Transport':
        // Same roads + transfers / waiting.
        seconds = seconds * 1.35 + 12 * 60;
        break;
      case 'Car':
      default:
        break;
    }
    return (seconds / 60).round().clamp(1, 24 * 60);
  }

  static bool _valid(double? lat, double? lng) {
    if (lat == null || lng == null) return false;
    if (lat.isNaN || lng.isNaN) return false;
    return lat.abs() <= 90 && lng.abs() <= 180;
  }

  static bool _nearlySame(LatLng a, LatLng b) {
    return (a.latitude - b.latitude).abs() < 1e-5 &&
        (a.longitude - b.longitude).abs() < 1e-5;
  }

  static String _key(LatLng from, LatLng to, String mode) {
    String f(double v) => v.toStringAsFixed(5);
    return '${f(from.latitude)},${f(from.longitude)}>'
        '${f(to.latitude)},${f(to.longitude)}|$mode';
  }

  void _remember(String key, RoadLegResult result) {
    // Cache successes and hard failures so we do not hammer the API.
    _cache.remove(key);
    if (_cache.length >= _maxCacheEntries) {
      _cache.remove(_cache.keys.first);
    }
    _cache[key] = result;
  }
}
