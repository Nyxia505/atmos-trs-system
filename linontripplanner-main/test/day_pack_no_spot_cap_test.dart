import 'package:flutter_test/flutter_test.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:trip_plan/data.dart';
import 'package:trip_plan/tourist_plan/day_timeline_schedule.dart';
import 'package:trip_plan/tourist_plan/tourist_travel_estimates.dart';

TouristSpot _spot(String name, {double lat = 8.48, double lng = 123.80}) =>
    TouristSpot(
      name: name,
      priceRange: '',
      imagePath: '',
      location: 'Oroquieta City',
      rating: 4,
      description: 'Open 8:00 AM - 5:00 PM',
      type: 'Culture',
      latitude: lat,
      longitude: lng,
    );

void main() {
  test('packed minutes include final leg to the ending point', () {
    final spots = [_spot('A'), _spot('B', lat: 8.481, lng: 123.801)];
    final withoutEnd = estimatePackedDayMinutes(
      spots: spots,
      transportMode: 'Car',
      dayOrigin: const LatLng(8.493, 123.798),
      dayOriginPlace: 'Oroquieta City',
    );
    final withEnd = estimatePackedDayMinutes(
      spots: spots,
      transportMode: 'Car',
      dayOrigin: const LatLng(8.493, 123.798),
      dayOriginPlace: 'Oroquieta City',
      dayDestination: const LatLng(8.493, 123.798),
      dayDestinationPlace: 'Oroquieta City',
    );
    expect(withEnd, greaterThanOrEqualTo(withoutEnd));
  });

  test('timeline ends with travel to the ending point', () {
    final blocks = buildDayTimeline(
      spots: [_spot('A'), _spot('B', lat: 8.482, lng: 123.802)],
      transportMode: 'Car',
      dayStartMinutes: 8 * 60,
      startOverrides: const [null, null],
      dayOrigin: const LatLng(8.493, 123.798),
      dayOriginLabel: 'Oroquieta',
      dayOriginPlace: 'Oroquieta City',
      dayDestination: const LatLng(8.493, 123.798),
      dayDestinationLabel: 'Oroquieta',
      dayDestinationPlace: 'Oroquieta City',
    );
    expect(blocks.where((b) => b.kind == DayTimelineKind.visit).length, 2);
    expect(blocks.last.kind, DayTimelineKind.travel);
    expect(blocks.last.label.toLowerCase(), contains('to oroquieta'));
  });

  test('visit stays stay within 30 minutes while packing many stops', () {
    final many = [
      for (var i = 0; i < 12; i++)
        _spot('Spot $i', lat: 8.48 + i * 0.001, lng: 123.80 + i * 0.001),
    ];
    for (final s in many) {
      expect(estimatedStayMinutes(s), lessThanOrEqualTo(kMaxVisitMinutesPerSpot));
    }
    final mins = estimatePackedDayMinutes(
      spots: many.take(3).toList(),
      transportMode: 'Car',
      dayOrigin: const LatLng(8.493, 123.798),
      dayDestination: const LatLng(8.493, 123.798),
    );
    // 8:00–5:00 = 540 minutes; a short local loop must fit.
    expect(mins, lessThanOrEqualTo(9 * 60));
  });
}
