import 'package:flutter_test/flutter_test.dart';
import 'package:trip_plan/data.dart';
import 'package:trip_plan/tourist_plan/nearby_stay.dart';

NearbyStay _stay(String name, double? km) => NearbyStay(
      id: name,
      name: name,
      typeLabel: 'Hotel',
      location: 'Oroquieta City',
      roadKm: km,
    );

TouristSpot _spot({
  required String name,
  required String type,
  String category = '',
}) {
  return TouristSpot(
    name: name,
    priceRange: '0',
    imagePath: '',
    location: 'Plaridel',
    rating: 4,
    description: '',
    type: type,
    category: category,
  );
}

void main() {
  test('keeps only stays inside the first radius that has results', () {
    final ranked = rankNearbyStays([
      _stay('Far resort', 30),
      _stay('Close inn', 4),
      _stay('Mid hotel', 18),
    ]);
    expect(ranked.map((s) => s.name).toList(), ['Close inn']);
  });

  test('widens the radius when nothing is close', () {
    final ranked = rankNearbyStays([
      _stay('Farther', 70),
      _stay('Still out', 28),
    ]);
    expect(ranked.map((s) => s.name).toList(), ['Still out']);
  });

  test('closest stay is first', () {
    final ranked = rankNearbyStays([
      _stay('B', 9),
      _stay('A', 2),
      _stay('C', 11),
    ]);
    expect(ranked.first.name, 'A');
    expect(ranked.last.name, 'C');
  });

  test('lodging categories match and restaurants do not', () {
    expect(stayTypeMatches('Pension House'), isTrue);
    expect(stayTypeMatches('Homestay'), isTrue);
    expect(stayTypeMatches('Restaurant'), isFalse);
  });

  test('day-visit Beach Resort spots are not lodging for Where to Stay', () {
    expect(
      catalogSpotIsLodging(
        _spot(name: 'Bawbawon Beach Resort', type: 'Nature'),
      ),
      isFalse,
    );
    expect(
      catalogSpotIsLodging(
        _spot(name: 'Day Dream Ranch Resort', type: 'Relaxation'),
      ),
      isFalse,
    );
    expect(
      catalogSpotIsLodging(_spot(name: 'City Inn', type: 'hotel')),
      isTrue,
    );
    expect(
      catalogSpotIsLodging(
        _spot(
          name: 'Seaside Rooms',
          type: 'Relaxation',
          category: 'Hotel',
        ),
      ),
      isTrue,
    );
  });
}
