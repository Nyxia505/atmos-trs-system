import 'package:google_maps_flutter/google_maps_flutter.dart';

import '../data.dart';
import '../municipality_bus_terminals.dart' show haversineDistanceKm;
import '../services/road_travel_service.dart';
import 'tourist_travel_estimates.dart';

/// Recommended lunch / meal stop along the trip corridor.
class MealBreakSuggestion {
  final TouristSpot establishment;
  final double distanceKm;
  final int travelMinutes;
  final int mealDurationMinutes;

  const MealBreakSuggestion({
    required this.establishment,
    required this.distanceKm,
    required this.travelMinutes,
    required this.mealDurationMinutes,
  });
}

/// Finds a Food/Relaxation eatery near [near] that also belongs to [corridor]
/// municipalities when possible (avoids north/south detours).
MealBreakSuggestion? findMealBreakNear({
  required LatLng near,
  required String nearPlace,
  required String transportMode,
  List<Municipality> corridor = const [],
  int mealDurationMinutes = kLunchBreakMinutesDefault,
  double maxDetourKm = 12,
}) {
  final candidates = <({TouristSpot spot, double km})>[];
  for (final spot in allSpots) {
    if (!_isEatery(spot)) continue;
    final lat = spot.latitude;
    final lng = spot.longitude;
    if (lat == null || lng == null) continue;
    if (corridor.isNotEmpty) {
      final onCorridor = corridor.any(
        (m) => touristSpotBelongsToMunicipality(spot, m),
      );
      if (!onCorridor) continue;
    }
    final cached = RoadTravelService.instance.cachedBetweenPoints(
      near,
      LatLng(lat, lng),
      mode: transportMode,
    );
    final km = cached != null && cached.isResolved
        ? cached.distanceKm
        : haversineDistanceKm(near.latitude, near.longitude, lat, lng) * 1.25;
    if (km > maxDetourKm) continue;
    candidates.add((spot: spot, km: km));
  }
  if (candidates.isEmpty) {
    // Fallback: any nearby Food pin even if corridor list is empty / sparse.
    for (final spot in allSpots) {
      if (!_isEatery(spot)) continue;
      final lat = spot.latitude;
      final lng = spot.longitude;
      if (lat == null || lng == null) continue;
      final km = haversineDistanceKm(
            near.latitude,
            near.longitude,
            lat,
            lng,
          ) *
          1.25;
      if (km > maxDetourKm) continue;
      candidates.add((spot: spot, km: km));
    }
  }
  if (candidates.isEmpty) return null;
  candidates.sort((a, b) {
    final byKm = a.km.compareTo(b.km);
    if (byKm != 0) return byKm;
    return b.spot.rating.compareTo(a.spot.rating);
  });
  final best = candidates.first;
  final travel = travelMinutesForKm(best.km, transportMode);
  return MealBreakSuggestion(
    establishment: best.spot,
    distanceKm: best.km,
    travelMinutes: travel,
    mealDurationMinutes: mealDurationMinutes,
  );
}

bool _isEatery(TouristSpot spot) {
  final t = spot.type.toLowerCase();
  final c = spot.category.toLowerCase();
  final n = spot.name.toLowerCase();
  if (t == 'food') return true;
  if (c.contains('food') || c.contains('restaurant') || c.contains('cafe')) {
    return true;
  }
  if (n.contains('restaurant') ||
      n.contains('cafe') ||
      n.contains('eatery') ||
      n.contains('carenderia') ||
      n.contains('grill')) {
    return true;
  }
  return false;
}

/// Default sit-down lunch length (matches timeline constant).
const int kLunchBreakMinutesDefault = 45;
