import 'package:flutter/material.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';

/// Trip route line — solid blue (not brand orange), rounded joins.
abstract final class TripRouteStyle {
  static const Color routeBlue = Color(0xFF1565C0);
  static const Color routeBlueDark = Color(0xFF0D47A1);

  static int routeWidth({required bool compact, required bool roadLine}) {
    if (roadLine) return compact ? 3 : 4;
    return compact ? 3 : 4;
  }

  static int routeCasingWidth({required bool compact}) =>
      compact ? 5 : 6;

  /// Road-following route (Directions API) — natural-width solid blue.
  static Set<Polyline> googleRoadPolylines(
    List<LatLng> points, {
    required bool compact,
  }) {
    if (points.length < 2) return const {};
    return {
      Polyline(
        polylineId: const PolylineId('trip_route_roads_casing'),
        points: points,
        color: routeBlueDark,
        width: routeCasingWidth(compact: compact),
        geodesic: false,
        startCap: Cap.roundCap,
        endCap: Cap.roundCap,
        jointType: JointType.round,
        zIndex: 0,
      ),
      Polyline(
        polylineId: const PolylineId('trip_route_roads'),
        points: points,
        color: routeBlue,
        width: routeWidth(compact: compact, roadLine: true),
        geodesic: false,
        startCap: Cap.roundCap,
        endCap: Cap.roundCap,
        jointType: JointType.round,
        zIndex: 1,
      ),
    };
  }

  /// Straight-line fallback while directions load or if API fails.
  static Set<Polyline> googleDirectPolylines(
    List<LatLng> points, {
    required bool compact,
  }) {
    if (points.length < 2) return const {};
    return {
      Polyline(
        polylineId: const PolylineId('trip_route_direct'),
        points: points,
        color: routeBlue,
        width: routeWidth(compact: compact, roadLine: false),
        geodesic: true,
        startCap: Cap.roundCap,
        endCap: Cap.roundCap,
        jointType: JointType.round,
        zIndex: 1,
      ),
    };
  }
}
