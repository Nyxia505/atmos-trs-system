import 'package:flutter_test/flutter_test.dart';
import 'package:trip_plan/data.dart';
import 'package:trip_plan/tourist_plan/day_timeline_schedule.dart';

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
  test('timeline separates travel, visit, and meal without overlap', () {
    final a = _spot('Spot A');
    final b = _spot('Spot B', type: 'Culture');
    final blocks = buildDayTimeline(
      spots: [a, b],
      transportMode: 'Car',
      dayStartMinutes: 8 * 60,
      startOverrides: const [null, null],
    );

    expect(blocks.where((b) => b.kind == DayTimelineKind.visit).length, 2);
    expect(blocks.any((b) => b.kind == DayTimelineKind.travel), isTrue);

    for (var i = 1; i < blocks.length; i++) {
      expect(
        blocks[i].startMinutes >= blocks[i - 1].endMinutes,
        isTrue,
        reason: 'block $i overlaps previous',
      );
    }

    final starts = visitStartMinutesFromTimeline(blocks);
    expect(starts.length, 2);
    expect(starts.first, greaterThanOrEqualTo(8 * 60));
  });

  test('packed day minutes grow with more spots', () {
    final spots = [
      _spot('A'),
      _spot('B'),
      _spot('C'),
    ];
    final one = estimatePackedDayMinutes(
      spots: spots.take(1).toList(),
      transportMode: 'Car',
    );
    final three = estimatePackedDayMinutes(
      spots: spots,
      transportMode: 'Car',
    );
    expect(three, greaterThan(one));
  });
}
