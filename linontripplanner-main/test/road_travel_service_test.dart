import 'package:flutter_test/flutter_test.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:trip_plan/data.dart';
import 'package:trip_plan/services/road_travel_service.dart';
import 'package:trip_plan/tourist_plan/tourist_travel_estimates.dart';

void main() {
  setUp(() {
    RoadTravelService.instance.clearCache();
  });

  test('invalid coordinates are unreachable (no silent haversine)', () async {
    final leg = await RoadTravelService.instance.legBetweenPoints(
      LatLng(double.nan, 123),
      const LatLng(8.48, 123.8),
      mode: 'Car',
    );
    expect(leg.unreachable, isTrue);
    expect(leg.fromRouting, isFalse);
    expect(leg.distanceKm, 0);
  });

  test('identical points resolve as zero-length road leg', () async {
    const p = LatLng(8.4855, 123.8048);
    final leg = await RoadTravelService.instance.legBetweenPoints(
      p,
      p,
      mode: 'Car',
    );
    expect(leg.unreachable, isFalse);
    expect(leg.fromRouting, isTrue);
    expect(leg.distanceKm, 0);
    expect(leg.durationMinutes, 0);
  });

  test('buildRouteEstimate marks missing cache as pending, not fake km', () {
    // Use spots with coords so we don't hit unreachable-missing-coords path.
    final a = TouristSpot(
      name: 'A',
      priceRange: '',
      imagePath: '',
      location: 'Oroquieta City',
      rating: 4,
      description: '',
      type: 'Nature',
      latitude: 8.4855,
      longitude: 123.8048,
    );
    final b = TouristSpot(
      name: 'B',
      priceRange: '',
      imagePath: '',
      location: 'Oroquieta City',
      rating: 4,
      description: '',
      type: 'Culture',
      latitude: 8.4722,
      longitude: 123.7988,
    );
    final estimate = buildRouteEstimate(
      orderedStops: [a, b],
      mode: 'Car',
    );
    expect(estimate.legs, hasLength(1));
    expect(estimate.legs.first.pending, isTrue);
    expect(estimate.legs.first.distanceKm, 0);
    expect(estimate.legs.first.distanceLabel, 'Routing…');
  });
}
