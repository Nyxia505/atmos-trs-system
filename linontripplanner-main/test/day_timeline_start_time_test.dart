import 'package:flutter_test/flutter_test.dart';
import 'package:trip_plan/data.dart';
import 'package:trip_plan/tourist_plan/day_timeline_schedule.dart';

TouristSpot _spot({
  required String name,
  String description = '',
  String category = '',
  String type = 'Nature',
}) {
  return TouristSpot(
    name: name,
    location: 'Ozamiz City',
    description: description,
    category: category,
    type: type,
    rating: 4.5,
    priceRange: 'Free',
    imagePath: '',
  );
}

void main() {
  test('first visit starts at day start (8am), not late afternoon', () {
    final spots = [
      _spot(
        name: 'Asenso Ozamiz Wellness Park – Ozamiz City',
        description: 'A park in Ozamiz. Rating 4.9. Open daily.',
        type: 'Relaxation',
      ),
      _spot(name: 'Cotta Fort & Shrine – Ozamiz City', type: 'Culture'),
    ];
    final blocks = buildDayTimeline(
      spots: spots,
      transportMode: 'Public Transport',
      dayStartMinutes: 8 * 60,
      startOverrides: const [null, null],
    );
    final visits = blocks.where((b) => b.kind == DayTimelineKind.visit).toList();
    expect(visits, isNotEmpty);
    expect(
      visits.first.startMinutes,
      lessThanOrEqualTo(9 * 60),
      reason: 'First arrive should be near 8:00 AM, not ~5:00 PM',
    );
  });

  test('false-positive hour parse must not treat ratings/dashes as 5pm open', () {
    final tricky = [
      'Asenso Ozamiz Wellness Park – Ozamiz City',
      'Rated 4.5 - 5.0 by visitors',
      'Entrance fee 20-50 pesos',
      'Coordinates 8.14-123.85',
    ];
    for (final text in tricky) {
      final spot = _spot(name: 'Test', description: text, type: 'Nature');
      final w = estimatedOpeningWindow(spot);
      expect(w, isNotNull);
      expect(
        w!.open,
        lessThanOrEqualTo(10 * 60),
        reason: 'Parsed open from "$text" should not be afternoon ($w)',
      );
    }
  });

  test('evening opening hours do not idle from 8am until 5pm', () {
    final spot = _spot(
      name: 'Evening Venue',
      description: 'Open 5:00 PM - 10:00 PM daily',
      type: 'Food',
    );
    final blocks = buildDayTimeline(
      spots: [spot],
      transportMode: 'Car',
      dayStartMinutes: 8 * 60,
      startOverrides: const [null],
    );
    final visit =
        blocks.firstWhere((b) => b.kind == DayTimelineKind.visit);
    expect(visit.startMinutes, 8 * 60);
  });
}
