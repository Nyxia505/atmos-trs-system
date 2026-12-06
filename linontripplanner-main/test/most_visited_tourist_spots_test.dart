import 'package:flutter_test/flutter_test.dart';
import 'package:trip_plan/data.dart';
import 'package:trip_plan/services/most_visited_tourist_spots_service.dart';
import 'package:trip_plan/services/reports/report_check_ins.dart';

TouristSpot _spot(String name, String location) => TouristSpot(
      name: name,
      priceRange: '',
      imagePath: '',
      location: location,
      rating: 4,
      description: '',
      type: 'Nature',
      firestoreDocId: name.toLowerCase().replaceAll(' ', '_'),
    );

CheckInRecord _record({
  required String id,
  required String identity,
  required String spotName,
  DateTime? at,
  TouristSpot? spot,
  String municipality = '',
}) {
  return CheckInRecord(
    docId: id,
    at: at,
    touristName: identity,
    identity: identity,
    spotName: spotName,
    spot: spot,
    municipalityName: municipality,
  );
}

void main() {
  test('ranks by unique verified visits and skips duplicates / invalid', () {
    final beach = _spot('Baliangao Protected Landscape', 'Baliangao');
    final falls = _spot('Tinago Falls', 'Ozamiz City');
    final day = DateTime(2026, 3, 10, 9);
    final sameDayDup = DateTime(2026, 3, 10, 16);
    final nextDay = DateTime(2026, 3, 11, 10);

    final ranked = rankMostVisitedFromRecords([
      _record(
        id: '1',
        identity: 'u1',
        spotName: beach.name,
        at: day,
        spot: beach,
        municipality: 'Baliangao',
      ),
      // Duplicate same tourist + spot + day → ignored.
      _record(
        id: '2',
        identity: 'u1',
        spotName: beach.name,
        at: sameDayDup,
        spot: beach,
        municipality: 'Baliangao',
      ),
      // Same tourist next day → counts.
      _record(
        id: '3',
        identity: 'u1',
        spotName: beach.name,
        at: nextDay,
        spot: beach,
        municipality: 'Baliangao',
      ),
      _record(
        id: '4',
        identity: 'u2',
        spotName: beach.name,
        at: day,
        spot: beach,
        municipality: 'Baliangao',
      ),
      _record(
        id: '5',
        identity: 'u3',
        spotName: falls.name,
        at: day,
        spot: falls,
        municipality: 'Ozamiz City',
      ),
      // Invalid: no timestamp.
      _record(
        id: '6',
        identity: 'u9',
        spotName: beach.name,
        spot: beach,
      ),
      // Invalid: empty spot.
      _record(
        id: '7',
        identity: 'u8',
        spotName: '',
        at: day,
      ),
    ]);

    expect(ranked, isNotEmpty);
    expect(ranked.first.spot.name, beach.name);
    expect(ranked.first.visitCount, 3); // u1 day1, u1 day2, u2 day1
    expect(ranked.any((r) => r.spot.name == falls.name), isTrue);
    expect(
      ranked.firstWhere((r) => r.spot.name == falls.name).visitCount,
      1,
    );
  });

  test('includes destinations outside Oroquieta in ranking order', () {
    final oro = _spot('City Plaza', 'Oroquieta City');
    final jimenez = _spot('Rhodeside', 'Jimenez');
    final day = DateTime(2026, 4, 1);
    final ranked = rankMostVisitedFromRecords([
      for (var i = 0; i < 2; i++)
        _record(
          id: 'o$i',
          identity: 'o$i',
          spotName: oro.name,
          at: day,
          spot: oro,
          municipality: 'Oroquieta City',
        ),
      for (var i = 0; i < 5; i++)
        _record(
          id: 'j$i',
          identity: 'j$i',
          spotName: jimenez.name,
          at: day,
          spot: jimenez,
          municipality: 'Jimenez',
        ),
    ]);

    expect(ranked.first.municipality, 'Jimenez');
    expect(ranked.any((r) => r.municipality.contains('Oroquieta')), isTrue);
  });
}
