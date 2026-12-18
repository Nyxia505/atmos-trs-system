import 'package:flutter_test/flutter_test.dart';
import 'package:trip_plan/data.dart';
import 'package:trip_plan/tourist_plan/day_timeline_schedule.dart';
import 'package:trip_plan/tourist_plan/tourist_travel_estimates.dart';

TouristSpot _spot(String name, {String type = 'Nature'}) => TouristSpot(
      name: name,
      priceRange: '',
      imagePath: '',
      location: 'Jimenez',
      rating: 4,
      description: 'Open 8:00 AM - 5:00 PM',
      type: type,
      latitude: 8.4,
      longitude: 123.6,
    );

void main() {
  test('visit duration never exceeds 30 minutes', () {
    for (final type in [
      'Nature',
      'Adventure',
      'Culture',
      'Food',
      'Relaxation',
      'spot',
      'hotel',
    ]) {
      final mins = estimatedStayMinutes(_spot(type, type: type));
      expect(
        mins,
        lessThanOrEqualTo(kMaxVisitMinutesPerSpot),
        reason: '$type stay was $mins',
      );
      expect(mins, greaterThan(0));
    }
  });

  test('timeline visit blocks stay within the 30-minute cap', () {
    final blocks = buildDayTimeline(
      spots: [
        _spot('A', type: 'Nature'),
        _spot('B', type: 'Culture'),
      ],
      transportMode: 'Car',
      dayStartMinutes: 8 * 60,
      startOverrides: const [null, null],
    );
    for (final b in blocks.where((x) => x.kind == DayTimelineKind.visit)) {
      expect(b.durationMinutes, lessThanOrEqualTo(kMaxVisitMinutesPerSpot));
    }
  });

  test('packed day minutes include rest when multiple spots', () {
    final one = estimatePackedDayMinutes(
      spots: [_spot('A')],
      transportMode: 'Car',
    );
    final two = estimatePackedDayMinutes(
      spots: [_spot('A'), _spot('B', type: 'Culture')],
      transportMode: 'Car',
    );
    expect(two, greaterThan(one + kLunchBreakMinutes - 1));
  });
}
