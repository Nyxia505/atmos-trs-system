import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:trip_plan/data.dart';
import 'package:trip_plan/tourist_plan/trip_wizard_controller.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    allSpots
      ..clear()
      ..addAll([
        const TouristSpot(
          name: 'Beach A',
          priceRange: '100',
          imagePath: '',
          location: 'Ozamiz City',
          rating: 4,
          description: '',
          type: 'Relaxation',
          category: 'Beach',
        ),
        const TouristSpot(
          name: 'Falls B',
          priceRange: '100',
          imagePath: '',
          location: 'Ozamiz City',
          rating: 4,
          description: '',
          type: 'Nature',
          category: 'Falls',
        ),
        const TouristSpot(
          name: 'Fort C',
          priceRange: '100',
          imagePath: '',
          location: 'Ozamiz City',
          rating: 4,
          description: '',
          type: 'Culture',
          category: 'Historical',
        ),
      ]);
  });

  test('first open selects all catalog interests', () async {
    final w = TripWizardController();
    expect(w.interests, isEmpty);
    await w.ensureDefaultInterests();
    expect(
      w.interests,
      unorderedEquals(catalogSpotCategories()),
    );
  });

  test('manual toggle is not overwritten by ensureDefaultInterests', () async {
    final w = TripWizardController();
    await w.ensureDefaultInterests();
    final before = Set<String>.from(w.interests);
    expect(before.length, greaterThan(1));
    w.toggleInterest(before.first);
    expect(w.interests.contains(before.first), isFalse);
    await w.ensureDefaultInterests();
    expect(w.interests.contains(before.first), isFalse);
  });
}
