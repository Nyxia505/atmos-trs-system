import 'package:flutter_test/flutter_test.dart';
import 'package:trip_plan/data.dart';
import 'package:trip_plan/services/saved_trip_store.dart';
import 'package:trip_plan/tourist_plan/trip_wizard_controller.dart';

void main() {
  test('loadFromSavedPlan restores start, end, days, and spots', () async {
    // Prefer known catalog spots when present; otherwise skip.
    final catalog = allSpots.where((s) => s.type.toLowerCase() != 'hotel').toList();
    if (catalog.length < 2) {
      // Catalog not seeded in unit test isolate — nothing to assert.
      return;
    }

    final a = catalog.first;
    final b = catalog[1];
    final startM = municipalities.cast<Municipality?>().firstWhere(
          (m) => m != null && touristSpotBelongsToMunicipality(a, m),
          orElse: () => municipalities.isEmpty ? null : municipalities.first,
        );
    final endM = municipalities.cast<Municipality?>().firstWhere(
          (m) => m != null && touristSpotBelongsToMunicipality(b, m),
          orElse: () => municipalities.length > 1
              ? municipalities[1]
              : (municipalities.isEmpty ? null : municipalities.first),
        );
    if (startM == null || endM == null) return;

    final trip = SavedTripPlan(
      id: 'test_edit_1',
      createdAt: DateTime(2026, 12, 13),
      startName: startM.name,
      endName: endM.name,
      arrivalDate: DateTime(2026, 12, 13),
      departureDate: DateTime(2026, 12, 14),
      tripDays: 2,
      travelers: 2,
      transportMode: 'Car',
      budgetPhp: 8000,
      estimatedTotalPhp: 1000,
      daySpotNames: [
        [a.name],
        [b.name],
      ],
    );

    final w = TripWizardController();
    await w.loadFromSavedPlan(trip);

    expect(w.draftTripId, 'test_edit_1');
    expect(w.start?.name, startM.name);
    expect(w.end?.name, endM.name);
    expect(w.travelers, 2);
    expect(w.transportMode, 'Car');
    expect(w.tripDays, 2);
    expect(w.step, TripWizardStep.itinerary);
    expect(w.daySpotAssignments.length, 2);
    expect(
      w.daySpotAssignments[0].any((s) => s.name == a.name),
      isTrue,
    );
    expect(
      w.daySpotAssignments[1].any((s) => s.name == b.name),
      isTrue,
    );
    expect(w.interests, isNotEmpty);
    w.dispose();
  });
}
