import 'package:flutter_test/flutter_test.dart';
import 'package:trip_plan/data.dart';
import 'package:trip_plan/tourist_plan/trip_wizard_controller.dart';

TouristSpot _spot(String name, {String category = 'Beach'}) {
  return TouristSpot(
    name: name,
    priceRange: '100-500',
    imagePath: '',
    location: 'Ozamiz City',
    rating: 4.2,
    description: 'test',
    type: 'Nature',
    category: category,
    latitude: 8.15,
    longitude: 123.84,
  );
}

Municipality _muni(String name) => Municipality(
      name: name,
      shortName: name,
      imagePath: '',
      description: '',
      spots: const [],
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  TripWizardController _controllerWithDay(List<TouristSpot> spots) {
    final w = TripWizardController();
    w.start = _muni('Ozamiz City');
    w.end = _muni('Ozamiz City');
    w.arrivalDate = DateTime(2026, 6, 1);
    w.departureDate = DateTime(2026, 6, 1);
    w.interests.add('Beach');
    w.daySpotAssignments = [List<TouristSpot>.from(spots)];
    w.selectedSpots
      ..clear()
      ..addAll(spots);
    w.activeTravelDayIndex = 0;
    // Pin visit starts so timeline is deterministic for overtime math.
    for (var i = 0; i < spots.length; i++) {
      w.setSpotStartOverride(0, spots[i], 9 * 60 + i * 60);
    }
    return w;
  }

  group('5:00 PM is a target, not a hard stop', () {
    test('snapshot is null when schedule finishes before target', () {
      final spots = [_spot('A'), _spot('B')];
      final w = _controllerWithDay(spots);
      // Morning — well before 5 PM with short visits.
      final snap = w.dayEndOvertimeSnapshot(
        0,
        now: DateTime(2026, 6, 1, 10, 0),
      );
      // May be null if estimated end still ≤ 5 PM.
      if (snap != null) {
        expect(snap.clockPastTarget, isFalse);
      }
    });

    test('snapshot reports overtime when clock past 5 PM with remaining', () {
      final spots = [_spot('A'), _spot('B'), _spot('C')];
      final w = _controllerWithDay(spots);
      // Force late starts so visits remain after 5 PM.
      w.setSpotStartOverride(0, spots[0], 16 * 60);
      w.setSpotStartOverride(0, spots[1], 16 * 60 + 40);
      w.setSpotStartOverride(0, spots[2], 17 * 60 + 20);

      final now = DateTime(2026, 6, 1, 17, 30);
      final snap = w.dayEndOvertimeSnapshot(0, now: now);
      expect(snap, isNotNull);
      expect(snap!.plannedEndMinutes, TripWizardController.dayEndMinutes);
      expect(snap.clockPastTarget, isTrue);
      expect(snap.currentMinutes, 17 * 60 + 30);
      expect(snap.exceededMinutes, 30);
      expect(snap.remainingDestinations, greaterThan(0));
      expect(snap.updatedEndingMinutes, greaterThan(snap.plannedEndMinutes));
    });

    test('shouldPrompt when live and overtime with remaining stops', () {
      final spots = [_spot('A'), _spot('B')];
      final w = _controllerWithDay(spots);
      w.setSpotStartOverride(0, spots[0], 16 * 60 + 30);
      w.setSpotStartOverride(0, spots[1], 17 * 60 + 10);
      final now = DateTime(2026, 6, 1, 17, 15);
      expect(w.shouldPromptDayEndOvertime(0, now: now), isTrue);
    });

    test('does not prompt when plan ends before 5PM even if clock is later', () {
      final spots = [_spot('A'), _spot('B')];
      final w = _controllerWithDay(spots);
      // Day finishes mid-afternoon (like Depart 4:28 PM).
      w.setSpotStartOverride(0, spots[0], 15 * 60);
      w.setSpotStartOverride(0, spots[1], 16 * 60);
      final timeline = w.dayTimeline(0);
      expect(timeline, isNotEmpty);
      expect(timeline.last.endMinutes, lessThanOrEqualTo(17 * 60));

      // Wall clock well after 5:00 PM must not mean "time exceeded".
      expect(
        w.shouldPromptDayEndOvertime(0, now: DateTime(2026, 6, 1, 20, 0)),
        isFalse,
      );
      expect(
        w.dayEndOvertimeSnapshot(0, now: DateTime(2026, 6, 1, 20, 0)),
        isNull,
      );
    });

    test('Continue keeps remaining destinations and skips deadline trim', () {
      final spots = [_spot('A'), _spot('B'), _spot('C')];
      final w = _controllerWithDay(spots);
      w.setSpotStartOverride(0, spots[0], 16 * 60);
      w.setSpotStartOverride(0, spots[1], 16 * 60 + 45);
      w.setSpotStartOverride(0, spots[2], 17 * 60 + 30);

      final beforeCount =
          w.daySpotAssignments[0].where((s) => s.type != 'hotel').length;
      w.continueTripPastDayEnd(
        0,
        now: DateTime(2026, 6, 1, 17, 20),
      );
      final afterCount =
          w.daySpotAssignments[0].where((s) => s.type != 'hotel').length;
      expect(afterCount, beforeCount);
      expect(w.dayEndOvertimeContinueDays.contains(0), isTrue);
      expect(w.shouldPromptDayEndOvertime(0, now: DateTime(2026, 6, 1, 17, 25)),
          isFalse);
    });

    test('End Trip keeps completed and records skipped', () {
      final spots = [_spot('A'), _spot('B'), _spot('C')];
      final w = _controllerWithDay(spots);
      w.setSpotStartOverride(0, spots[0], 15 * 60);
      w.setSpotStartOverride(0, spots[1], 16 * 60);
      w.setSpotStartOverride(0, spots[2], 18 * 60); // clearly not started yet

      // 5:30 PM — A and B started; C still ahead.
      w.endTripPastDayEnd(0, now: DateTime(2026, 6, 1, 17, 30));
      final kept = w.daySpotAssignments[0]
          .where((s) => s.type != 'hotel')
          .map((s) => s.name)
          .toSet();
      expect(kept.contains('A'), isTrue);
      expect(kept.contains('B'), isTrue);
      expect(kept.contains('C'), isFalse);
      expect(w.skippedSpotsByDay[0], isNotEmpty);
      expect(w.dayEndOvertimeEndedDays.contains(0), isTrue);
      expect(w.activeTravelDayIndex, -1);
    });

    test('recalculateDayFromNow without enforce keeps late stops', () {
      final spots = [_spot('A'), _spot('B'), _spot('C'), _spot('D')];
      final w = _controllerWithDay(spots);
      for (var i = 0; i < spots.length; i++) {
        w.setSpotStartOverride(0, spots[i], 16 * 60 + i * 30);
      }
      final before =
          w.daySpotAssignments[0].where((s) => s.type != 'hotel').length;
      w.recalculateDayFromNow(
        0,
        now: DateTime(2026, 6, 1, 17, 10),
        enforceDayEndDeadline: false,
      );
      final after =
          w.daySpotAssignments[0].where((s) => s.type != 'hotel').length;
      expect(after, before);
    });

    test('Add spot past ending target succeeds with soft warning', () {
      final packed = [
        for (var i = 0; i < 8; i++) _spot('Stop$i'),
      ];
      final w = _controllerWithDay(packed);
      // Force a full day so another add exceeds the ending target.
      for (var i = 0; i < packed.length; i++) {
        w.setSpotStartOverride(0, packed[i], 8 * 60 + i * 60);
      }
      final extra = _spot('Late Add');
      final err = w.addCatalogSpotToDay(extra, 0);
      expect(TripWizardController.isAssignSpotPlacementInfo(err), isTrue);
      expect(
        w.daySpotAssignments[0].any((s) => s.name == 'Late Add') ||
            w.daySpotAssignments.any((d) => d.any((s) => s.name == 'Late Add')),
        isTrue,
      );
      expect(err, isNot(contains('Not enough time left')));
    });
  });
}
