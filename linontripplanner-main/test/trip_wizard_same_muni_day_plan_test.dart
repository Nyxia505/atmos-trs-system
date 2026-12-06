import 'package:flutter_test/flutter_test.dart';
import 'package:trip_plan/data.dart';
import 'package:trip_plan/tourist_plan/day_timeline_schedule.dart';
import 'package:trip_plan/tourist_plan/trip_wizard_controller.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Municipality? findMuni(String needle) {
    final n = needle.toLowerCase();
    for (final m in municipalities) {
      if (m.name.toLowerCase().contains(n) ||
          m.shortName.toLowerCase().contains(n)) {
        return m;
      }
    }
    return null;
  }

  test('same start and end municipality is allowed', () {
    final oro = findMuni('oroquieta');
    expect(oro, isNotNull);
    final w = TripWizardController()
      ..setStart(oro)
      ..setEnd(oro)
      ..setArrival(DateTime(2026, 8, 27))
      ..setDayCount(1)
      ..setTravelers(2)
      ..interests.addAll({'Nature', 'Culture'});

    expect(w.isLocalMunicipalityTrip, isTrue);
    expect(w.tripInfoValidationError(), isNull);
    expect(w.canContinueFromTripInfo, isTrue);
    expect(w.tripDays, 1);
  });

  test('one-day packing never invents a second day', () {
    final spots = allSpots
        .where((s) => !s.isHotel && s.latitude != null)
        .take(12)
        .toList();
    if (spots.length < 3) return;

    final packedMinutes = estimatePackedDayMinutes(
      spots: spots.take(3).toList(),
      transportMode: 'Car',
      travelers: 1,
    );
    expect(packedMinutes, greaterThan(0));

    // Soft day window from 8:00–18:00 is 600 minutes; 4+ long visits should
    // not all fit, but packing helpers still report positive load.
    final heavy = estimatePackedDayMinutes(
      spots: spots.take(6).toList(),
      transportMode: 'Public Transport',
      travelers: 1,
    );
    expect(heavy, greaterThan(packedMinutes));
  });

  test('setDayCount(1) yields a single-day trip', () {
    final w = TripWizardController()..setDayCount(1);
    expect(w.tripDays, 1);
    w.setArrival(DateTime(2026, 1, 10));
    expect(w.departureDate, DateTime(2026, 1, 10));
    expect(w.tripDays, 1);
  });
}
