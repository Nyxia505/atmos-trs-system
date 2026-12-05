import 'package:atmos_trs_system/utils/tourism_dss.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final now = DateTime(2026, 10, 16, 12);

  Map<String, dynamic> visit({
    required DateTime at,
    required String spot,
    String municipality = 'Oroquieta City',
    int visitors = 1,
  }) {
    return {
      'timestamp': at,
      'spot_name': spot,
      'municipality': municipality,
      'visitorCount': visitors,
    };
  }

  test('a small sample stays locked and still reports an open hotel register', () {
    final assessment = TourismDssBuilder.build(
      now: now,
      range: 'This Month',
      rankSpots: true,
      checkIns: [
        visit(at: DateTime(2026, 10, 4, 10), spot: 'Cotta Fort', visitors: 3),
      ],
      lodgingReady: true,
      lodgingPeriodLabel: 'September 2026',
      hotels: const [
        TourismDssHotel(
          name: 'Bay Hotel',
          municipality: 'Oroquieta City',
          status: TourismDssHotelStatus.draft,
          rooms: 12,
        ),
      ],
    );

    expect(assessment.level, TourismDssLevel.locked);
    expect(assessment.hints, hasLength(1));
    expect(assessment.hints.single.title, contains('draft'));
    expect(assessment.hints.single.detail, contains('DAE'));
    expect(assessment.hints.single.title, isNot(contains('Bay Hotel (Oroquieta')));
  });

  test('weekends and a sharp spot drop become visit tips once the sample is large enough', () {
    final checkIns = <Map<String, dynamic>>[
      for (final day in [3, 4, 10, 11])
        visit(at: DateTime(2026, 10, day, 11), spot: 'Hoyohoy', visitors: 5),
      for (var i = 0; i < 20; i++)
        visit(at: DateTime(2026, 9, 8, 11), spot: 'Cotta Fort'),
      for (var i = 0; i < 4; i++)
        visit(at: DateTime(2026, 10, 6, 11), spot: 'Cotta Fort'),
    ];

    final assessment = TourismDssBuilder.build(
      now: now,
      range: 'This Month',
      rankSpots: true,
      checkIns: checkIns,
    );

    expect(assessment.visitors, 24);
    expect(assessment.level, TourismDssLevel.soft);
    expect(
      assessment.hints.map((hint) => hint.title).join(' | '),
      allOf(contains('Weekends'), contains('Cotta Fort'), contains('down')),
    );
  });

  test('a province view names a soft hotel with its municipality', () {
    final assessment = TourismDssBuilder.build(
      now: now,
      range: 'This Month',
      checkIns: const [],
      lodgingReady: true,
      lodgingPeriodLabel: 'September 2026',
      hotels: const [
        TourismDssHotel(
          name: 'Plaza Inn',
          municipality: 'Ozamiz City',
          status: TourismDssHotelStatus.submitted,
          occupancyRate: 0.22,
          rooms: 20,
        ),
        TourismDssHotel(
          name: 'Missing Lodge',
          municipality: 'Tangub City',
          status: TourismDssHotelStatus.missing,
          rooms: 8,
        ),
      ],
    );

    final titles = assessment.hints.map((hint) => hint.title).join('\n');
    expect(titles, contains('not submitted'));
    expect(titles, contains('under 30% occupancy'));
    expect(
      assessment.hints.map((hint) => hint.detail).join('\n'),
      contains('Plaza Inn (Ozamiz City) 22%'),
    );
  });

  test('one attraction dominating provincial visits is called out', () {
    final checkIns = <Map<String, dynamic>>[
      for (var i = 0; i < 40; i++)
        visit(at: DateTime(2026, 10, 5, 9), spot: 'Cotta Fort'),
      for (var i = 0; i < 10; i++)
        visit(
          at: DateTime(2026, 10, 6, 9),
          spot: 'Hoyohoy',
          municipality: 'Tangub City',
        ),
    ];

    final assessment = TourismDssBuilder.build(
      now: now,
      range: 'This Month',
      checkIns: checkIns,
    );

    expect(assessment.level, TourismDssLevel.soft);
    expect(
      assessment.hints.map((hint) => hint.title),
      contains('Cotta Fort is 80% of visits'),
    );
  });
}
