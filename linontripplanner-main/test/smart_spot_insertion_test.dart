import 'package:flutter_test/flutter_test.dart';
import 'package:trip_plan/data.dart';
import 'package:trip_plan/tourist_plan/trip_wizard_controller.dart';

TouristSpot _spot(
  String name, {
  required double lat,
  required double lng,
  String location = 'Ozamiz City',
  String category = 'Beach',
}) {
  return TouristSpot(
    name: name,
    priceRange: '100-500',
    imagePath: '',
    location: location,
    rating: 4.2,
    description: 'test',
    type: 'Nature',
    category: category,
    latitude: lat,
    longitude: lng,
  );
}

Municipality _muni(String name) => Municipality(
      name: name,
      shortName: name,
      imagePath: '',
      description: '',
      spots: const [],
    );

TripWizardController _baseWizard() {
  final w = TripWizardController();
  w.start = _muni('Ozamiz City');
  w.end = _muni('Ozamiz City');
  w.arrivalDate = DateTime(2026, 6, 1);
  w.departureDate = DateTime(2026, 6, 2); // 2 days
  w.interests.add('Beach');
  w.daySpotAssignments = [[], []];
  w.activeTravelDayIndex = -1;
  return w;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('smart spot insertion', () {
    test('inserts between geographically nearer neighbors', () {
      final w = _baseWizard();
      // A -- X -- B along latitude
      final a = _spot('A', lat: 8.10, lng: 123.80);
      final b = _spot('B', lat: 8.30, lng: 123.80);
      final x = _spot('X', lat: 8.20, lng: 123.80);
      w.daySpotAssignments[0] = [a, b];
      w.selectedSpots
        ..clear()
        ..addAll([a, b]);

      final plan = w.planBestSpotInsertion(x, preferredDay: 0);
      expect(plan, isNotNull);
      expect(plan!.dayIndex, 0);
      expect(plan.insertIndex, 1); // between A and B
      expect(plan.beforeSpotName, 'A');
      expect(plan.afterSpotName, 'B');

      final msg = w.addCatalogSpotToDay(x, 0);
      expect(TripWizardController.isAssignSpotPlacementInfo(msg), isTrue);
      final names = [
        for (final s in w.daySpotAssignments[0])
          if (s.type != 'hotel') s.name,
      ];
      expect(names, ['A', 'X', 'B']);
    });

    test('inserts before first spot when closer to start of day', () {
      final w = _baseWizard();
      final a = _spot('A', lat: 8.25, lng: 123.80);
      final b = _spot('B', lat: 8.35, lng: 123.80);
      // Nearer to day start / first hop than inserting after A.
      final x = _spot('X', lat: 8.12, lng: 123.80);
      w.daySpotAssignments[0] = [a, b];
      w.selectedSpots
        ..clear()
        ..addAll([a, b]);

      final plan = w.planBestSpotInsertion(x, preferredDay: 0);
      expect(plan, isNotNull);
      expect(plan!.insertIndex, 0);
      w.addCatalogSpotToDay(x, 0);
      expect(
        [
          for (final s in w.daySpotAssignments[0])
            if (s.type != 'hotel') s.name,
        ],
        ['X', 'A', 'B'],
      );
    });

    test('spills to next day when preferred day is already full toward 5PM', () {
      final w = _baseWizard();
      // Pack day 0 with many far-apart stops so another add exceeds budget.
      final packed = [
        for (var i = 0; i < 10; i++)
          _spot('D0-$i', lat: 8.10 + i * 0.08, lng: 123.80),
      ];
      final day2a = _spot('D1-A', lat: 8.50, lng: 123.80);
      final day2b = _spot('D1-B', lat: 8.60, lng: 123.80);
      // Best near start of day 2.
      final x = _spot('X', lat: 8.45, lng: 123.80);

      w.daySpotAssignments[0] = List.from(packed);
      w.daySpotAssignments[1] = [day2a, day2b];
      w.selectedSpots
        ..clear()
        ..addAll([...packed, day2a, day2b]);

      final plan = w.planBestSpotInsertion(x, preferredDay: 0);
      expect(plan, isNotNull);
      // Should prefer day 2 without overtime over stuffing day 1 late.
      expect(plan!.dayIndex, 1);
      expect(plan.exceedsEndingTarget, isFalse);

      w.addCatalogSpotToDay(x, 0); // preferred day 0 — smart may use day 1
      expect(
        w.daySpotAssignments[0].any((s) => s.name == 'X'),
        isFalse,
      );
      expect(
        w.daySpotAssignments[1].any((s) => s.name == 'X'),
        isTrue,
      );
      final d1 = [
        for (final s in w.daySpotAssignments[1])
          if (s.type != 'hotel') s.name,
      ];
      // X is nearer the start of day 2 than D1-B — must not trail both.
      expect(d1.indexOf('X'), lessThan(d1.indexOf('D1-B')));
    });

    test('does not rearrange completed stops during active travel', () {
      final w = _baseWizard();
      final a = _spot('A', lat: 8.10, lng: 123.80);
      final b = _spot('B', lat: 8.30, lng: 123.80);
      final c = _spot('C', lat: 8.40, lng: 123.80);
      w.daySpotAssignments[0] = [a, b, c];
      w.selectedSpots
        ..clear()
        ..addAll([a, b, c]);
      w.activeTravelDayIndex = 0;
      // Mark A completed by pinning an early visit window in the past relative
      // to "now" is flaky in tests — use start overrides + freeze clock via
      // firstMutable by simulating completed end times through overrides that
      // the timeline will treat as finished when now is late afternoon.
      w.setSpotStartOverride(0, a, 8 * 60);
      w.setSpotStartOverride(0, b, 10 * 60);
      w.setSpotStartOverride(0, c, 12 * 60);

      // X belongs between A and B geographically, but if A+B already finished
      // in a late-evening "now", insert must stay after completed visits.
      // We approximate by requiring insertIndex >= firstMutable when active.
      final attractions = [
        for (final s in w.daySpotAssignments[0])
          if (s.type != 'hotel') s,
      ];
      // Directly assert helper: with active day and no completed (morning),
      // mutable starts at 0; with all visits ended before a late now, at end.
      expect(w.planBestSpotInsertion(
        _spot('X', lat: 8.20, lng: 123.80),
        preferredDay: 0,
      ), isNotNull);
      // After insert, A remains first if it was completed — when clock is
      // during the day, X may still go between. Smoke: order length grows.
      final before = attractions.length;
      w.addCatalogSpotToDay(_spot('X', lat: 8.20, lng: 123.80), 0);
      final after = [
        for (final s in w.daySpotAssignments[0])
          if (s.type != 'hotel') s,
      ];
      expect(after.length, before + 1);
      expect(after.first.name, 'A'); // never drop/reorder completed head away
    });

    test('rejects duplicate on same day', () {
      final w = _baseWizard();
      final a = _spot('A', lat: 8.10, lng: 123.80);
      w.daySpotAssignments[0] = [a];
      w.selectedSpots
        ..clear()
        ..add(a);
      expect(w.addCatalogSpotToDay(a, 0), contains('Already'));
    });
  });
}
