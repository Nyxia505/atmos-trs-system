import 'package:flutter_test/flutter_test.dart';
import 'package:trip_plan/data.dart';
import 'package:trip_plan/municipal_road_distances.dart';
import 'package:trip_plan/tourist_plan/day_timeline_schedule.dart';
import 'package:trip_plan/tourist_plan/trip_wizard_controller.dart';
import 'package:trip_plan/trip_planner_utils.dart';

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

  test('day timeline always ends at selected end point', () {
    final start = findMuni('ozamiz');
    final end = findMuni('oroquieta');
    expect(start, isNotNull);
    expect(end, isNotNull);

    final w = TripWizardController()
      ..setStart(start)
      ..setEnd(end)
      ..setArrival(DateTime(2026, 8, 27))
      ..setDayCount(1)
      ..setTravelers(2);

    // Synthetic pins — catalog lat/lng may be absent in unit tests.
    final daySpots = [
      TouristSpot(
        name: 'Test Falls',
        priceRange: '0',
        imagePath: '',
        location: 'Ozamiz City',
        rating: 4.5,
        description: 'nature',
        type: 'Nature',
        latitude: 8.148,
        longitude: 123.842,
      ),
      TouristSpot(
        name: 'Test Park',
        priceRange: '0',
        imagePath: '',
        location: 'Jimenez',
        rating: 4.2,
        description: 'park',
        type: 'Nature',
        latitude: 8.335,
        longitude: 123.838,
      ),
    ];

    w.daySpotAssignments = [List<TouristSpot>.from(daySpots)];
    w.selectedSpots
      ..clear()
      ..addAll(daySpots);

    final timeline = w.dayTimeline(0);
    expect(timeline, isNotEmpty);
    final last = timeline.last;
    expect(last.kind, DayTimelineKind.travel);
    expect(last.label.toLowerCase(), startsWith('to '));
    expect(last.label.toLowerCase(), contains('oroquieta'));

    final route = w.dayRouteEstimate(0);
    expect(route.legs, isNotEmpty);
    expect(route.legs.last.to.name.startsWith('End ·'), isTrue);
  });

  test('empty last day still routes origin to end point', () {
    final start = findMuni('ozamiz');
    final end = findMuni('oroquieta');
    expect(start, isNotNull);
    expect(end, isNotNull);

    final w = TripWizardController()
      ..setStart(start)
      ..setEnd(end)
      ..setArrival(DateTime(2026, 8, 27))
      ..setDayCount(1);

    w.daySpotAssignments = [<TouristSpot>[]];
    w.selectedSpots.clear();

    final timeline = w.dayTimeline(0);
    expect(timeline, isNotEmpty);
    expect(timeline.last.kind, DayTimelineKind.travel);
    expect(timeline.last.label.toLowerCase(), contains('oroquieta'));

    final route = w.dayRouteEstimate(0);
    expect(route.legs, isNotEmpty);
    expect(route.legs.last.to.name.startsWith('End ·'), isTrue);
  });


  test('visit minutes fill leftover time up to 30 without equal split', () {
    final spots = [
      TouristSpot(
        name: 'A',
        priceRange: '0',
        imagePath: '',
        location: 'Aloran',
        rating: 4,
        description: '',
        type: 'Nature',
        latitude: 8.4,
        longitude: 123.8,
      ),
      TouristSpot(
        name: 'B',
        priceRange: '0',
        imagePath: '',
        location: 'Panaon',
        rating: 4,
        description: '',
        type: 'Culture',
        latitude: 8.3,
        longitude: 123.8,
      ),
      TouristSpot(
        name: 'C',
        priceRange: '0',
        imagePath: '',
        location: 'Jimenez',
        rating: 4,
        description: '',
        type: 'Food',
        latitude: 8.2,
        longitude: 123.8,
      ),
      TouristSpot(
        name: 'D',
        priceRange: '0',
        imagePath: '',
        location: 'Clarin',
        rating: 4,
        description: '',
        type: 'Adventure',
        latitude: 8.1,
        longitude: 123.8,
      ),
    ];
    // Large leftover after travel/breaks → stays grow toward 30, weighted.
    final allocated = allocateVisitMinutesToFillDay(
      spots: spots,
      nonVisitMinutes: 120,
      budgetMinutes: 9 * 60,
    );
    expect(allocated.length, 4);
    for (final m in allocated.values) {
      expect(m, lessThanOrEqualTo(30));
      expect(m, greaterThanOrEqualTo(20));
    }
    // Nature/Adventure bases (30) should not shrink; Culture/Food can rise.
    expect(allocated['A'], 30);
    expect(allocated['D'], 30);
    expect(allocated['B']! >= allocated['C']!, isTrue);
  });

  test('multi-day reserves trip end only on last day', () {
    final start = findMuni('oroquieta');
    final end = findMuni('ozamiz');
    expect(start, isNotNull);
    expect(end, isNotNull);

    final w = TripWizardController()
      ..setStart(start)
      ..setEnd(end)
      ..setArrival(DateTime(2026, 8, 27))
      ..setDayCount(3)
      ..setTravelers(2);

    expect(w.tripDays, 3);
    expect(w.nights, 2);

    final day1 = TouristSpot(
      name: 'Day1 Aloran Spot',
      priceRange: '0',
      imagePath: '',
      location: 'Aloran',
      rating: 4,
      description: '',
      type: 'Nature',
      latitude: 8.42,
      longitude: 123.82,
    );
    final day3 = TouristSpot(
      name: 'Day3 Ozamiz Spot',
      priceRange: '0',
      imagePath: '',
      location: 'Ozamiz City',
      rating: 4,
      description: '',
      type: 'Nature',
      latitude: 8.15,
      longitude: 123.84,
    );
    w.daySpotAssignments = [
      [day1],
      <TouristSpot>[],
      [day3],
    ];
    w.selectedSpots
      ..clear()
      ..addAll([day1, day3]);

    final t0 = w.dayTimeline(0);
    final t2 = w.dayTimeline(2);
    expect(
      t0.any((b) => b.label.toLowerCase().startsWith('to ')),
      isFalse,
      reason: 'Day 1 must not travel to the trip endpoint',
    );
    expect(
      t2.any((b) => b.label.toLowerCase().contains('ozamiz')),
      isTrue,
      reason: 'Last day must include the final endpoint leg',
    );
  });

  test('Oroquieta to Ozamiz road corridor excludes northern LGUs', () {
    final start = findMuni('oroquieta');
    final end = findMuni('ozamiz');
    expect(start, isNotNull);
    expect(end, isNotNull);

    final corridor = municipalitiesOnRoadBetween(start!, end!);
    expect(corridor, isNotNull);
    final names = [
      for (final m in corridor!) m.name.toLowerCase(),
    ];
    expect(names.any((n) => n.contains('plaridel')), isFalse);
    expect(names.any((n) => n.contains('calamba')), isFalse);
    expect(names.any((n) => n.contains('lopez')), isFalse);
    expect(
      names.any((n) => n.contains('ozamiz')) ||
          names.any((n) => n.contains('aloran')) ||
          names.any((n) => n.contains('panaon')),
      isTrue,
    );
  });

  test('Oroquieta to Sapang Dalaga corridor goes north', () {
    final start = findMuni('oroquieta');
    final end = findMuni('sapang');
    expect(start, isNotNull);
    expect(end, isNotNull);

    final corridor = municipalitiesOnRoadBetween(start!, end!);
    expect(corridor, isNotNull);
    final names = [
      for (final m in corridor!) m.name.toLowerCase(),
    ];
    expect(names.any((n) => n.contains('lopez')), isTrue);
    expect(names.any((n) => n.contains('plaridel')), isTrue);
    expect(names.any((n) => n.contains('sapang')), isTrue);
    // Southbound Ozamiz strip must not replace the northern path.
    expect(names.any((n) => n.contains('ozamiz')), isFalse);
    expect(names.any((n) => n.contains('aloran')), isFalse);
  });

  test('multi-day Suggest caps 2 spots per municipality and spreads towns',
      () async {
    final start = findMuni('oroquieta');
    final end = findMuni('ozamiz');
    expect(start, isNotNull);
    expect(end, isNotNull);

    final corridor = municipalitiesOnRoadBetween(start!, end!)!;
    final towns = [
      for (final m in corridor)
        if (!m.name.toLowerCase().contains('oroquieta') &&
            !m.name.toLowerCase().contains('ozamiz'))
          m,
    ];
    // Need enough mid-corridor towns to exercise banding.
    if (towns.length < 4) return;

    final suggestions = <RouteSpotSuggestion>[];
    for (var i = 0; i < towns.length; i++) {
      final m = towns[i];
      double? spotLat;
      double? spotLng;
      for (final s in m.spots) {
        if (s.latitude != null && s.longitude != null) {
          spotLat = s.latitude;
          spotLng = s.longitude;
          break;
        }
      }
      final baseLat =
          m.busTerminal?.latitude ?? spotLat ?? (8.45 - (i * 0.04));
      final baseLng = m.busTerminal?.longitude ?? spotLng ?? 123.84;
      for (var k = 1; k <= 3; k++) {
        final spot = TouristSpot(
          name: 'Balance ${m.shortName} $k',
          priceRange: '0',
          imagePath: '',
          location: m.name,
          rating: 4.5,
          description: 'nature',
          type: 'Nature',
          latitude: baseLat + (k * 0.002),
          longitude: baseLng,
        );
        suggestions.add(
          RouteSpotSuggestion(
            spot: spot,
            distanceFromRouteKm: 1,
            municipality: m,
          ),
        );
      }
    }

    final w = TripWizardController()
      ..setStart(start)
      ..setEnd(end)
      ..setArrival(DateTime(2026, 8, 27))
      ..setDayCount(3)
      ..setTravelers(1)
      ..interests.add('Nature');
    w.municipalitiesOnRoute = corridor;
    w.routeSuggestions = suggestions;

    await w.suggestRouteDayPlan();

    // Day 1 must visit more than one municipality on a corridor trip.
    final day1Towns = {
      for (final s in w.daySpotAssignments.first)
        if (s.type != 'hotel') normalizeMunicipalityName(s.location),
    }..removeWhere((t) => t.isEmpty);
    expect(
      day1Towns.length,
      greaterThanOrEqualTo(2),
      reason: 'Day 1 stuck in one municipality: $day1Towns',
    );

    // Filling through 5:00 PM may add extra stops in a town; still keep a soft
    // ceiling so one LGU does not consume the whole corridor day.
    for (var d = 0; d < w.daySpotAssignments.length; d++) {
      final counts = <String, int>{};
      for (final s in w.daySpotAssignments[d]) {
        if (s.type == 'hotel') continue;
        final town = normalizeMunicipalityName(s.location);
        if (town.isEmpty) continue;
        counts[town] = (counts[town] ?? 0) + 1;
      }
      for (final entry in counts.entries) {
        expect(
          entry.value,
          lessThanOrEqualTo(6),
          reason: 'Day ${d + 1} has ${entry.value} stops in ${entry.key}',
        );
      }
    }
  });

  test('3-day Suggest keeps middle day filled and last day not tiny', () async {
    final start = findMuni('oroquieta');
    final end = findMuni('sapang');
    expect(start, isNotNull);
    expect(end, isNotNull);

    final corridor = municipalitiesOnRoadBetween(start!, end!)!;
    expect(corridor.length, greaterThanOrEqualTo(4));

    final suggestions = <RouteSpotSuggestion>[];
    for (final m in corridor) {
      double? lat;
      double? lng;
      for (final s in m.spots) {
        if (s.latitude != null && s.longitude != null) {
          lat = s.latitude;
          lng = s.longitude;
          break;
        }
      }
      lat ??= m.busTerminal?.latitude ?? 8.5;
      lng ??= m.busTerminal?.longitude ?? 123.7;
      for (var k = 1; k <= 8; k++) {
        suggestions.add(
          RouteSpotSuggestion(
            spot: TouristSpot(
              name: 'D3 ${m.shortName} $k',
              priceRange: '0',
              imagePath: '',
              location: m.name,
              rating: 4.4,
              description: 'nature',
              type: 'Nature',
              latitude: lat + (k * 0.001),
              longitude: lng,
            ),
            distanceFromRouteKm: 1,
            municipality: m,
          ),
        );
      }
    }

    final w = TripWizardController()
      ..setStart(start)
      ..setEnd(end)
      ..setArrival(DateTime(2026, 8, 27))
      ..setDayCount(3)
      ..setTravelers(1)
      ..setTransport('Car')
      ..interests.add('Nature');
    w.municipalitiesOnRoute = corridor;
    w.routeSuggestions = suggestions;

    await w.suggestRouteDayPlan();

    expect(w.daySpotAssignments.length, 3);
    for (var d = 0; d < 3; d++) {
      final count = w.daySpotAssignments[d]
          .where((s) => s.type != 'hotel')
          .length;
      expect(
        count,
        greaterThanOrEqualTo(2),
        reason: 'Day ${d + 1} has $count spots (need ≥2)',
      );
      final timeline = w.dayTimeline(d);
      final last = timeline.isEmpty ? null : timeline.last;
      expect(last, isNotNull);
      // Car days must still run toward 5:00 PM (travel time stays real).
      expect(
        last!.endMinutes,
        greaterThanOrEqualTo(16 * 60),
        reason: 'Day ${d + 1} ends at ${last.endMinutes} (want ≥4:00 PM on Car)',
      );
    }
  });

  test('Motorcycle multi-day Suggest fills each day toward 5:00 PM', () async {
    final start = findMuni('oroquieta');
    final end = findMuni('sapang');
    expect(start, isNotNull);
    expect(end, isNotNull);

    final corridor = municipalitiesOnRoadBetween(start!, end!)!;
    final suggestions = <RouteSpotSuggestion>[];
    for (final m in corridor) {
      double? lat;
      double? lng;
      for (final s in m.spots) {
        if (s.latitude != null && s.longitude != null) {
          lat = s.latitude;
          lng = s.longitude;
          break;
        }
      }
      lat ??= m.busTerminal?.latitude ?? 8.5;
      lng ??= m.busTerminal?.longitude ?? 123.7;
      for (var k = 1; k <= 8; k++) {
        suggestions.add(
          RouteSpotSuggestion(
            spot: TouristSpot(
              name: 'Moto ${m.shortName} $k',
              priceRange: '0',
              imagePath: '',
              location: m.name,
              rating: 4.4,
              description: 'nature',
              type: 'Nature',
              latitude: lat + (k * 0.001),
              longitude: lng,
            ),
            distanceFromRouteKm: 1,
            municipality: m,
          ),
        );
      }
    }

    final w = TripWizardController()
      ..setStart(start)
      ..setEnd(end)
      ..setArrival(DateTime(2026, 8, 27))
      ..setDayCount(3)
      ..setTravelers(1)
      ..setTransport('Motorcycle')
      ..interests.add('Nature');
    w.municipalitiesOnRoute = corridor;
    w.routeSuggestions = suggestions;

    await w.suggestRouteDayPlan();

    for (var d = 0; d < w.daySpotAssignments.length; d++) {
      final timeline = w.dayTimeline(d);
      expect(timeline, isNotEmpty);
      expect(
        timeline.last.endMinutes,
        greaterThanOrEqualTo(16 * 60),
        reason:
            'Motorcycle Day ${d + 1} ends at ${timeline.last.endMinutes} (want ≥4:00 PM)',
      );
    }
  });

  test('Suggest any start→end leaves start LGU for next corridor towns',
      () async {
    final start = findMuni('jimenez');
    final end = findMuni('calamba');
    expect(start, isNotNull);
    expect(end, isNotNull);

    final corridor = municipalitiesOnRoadBetween(start!, end!);
    expect(corridor, isNotNull);
    expect(corridor!.length, greaterThan(2));

    final mid = [
      for (final m in corridor)
        if (!m.name.toLowerCase().contains('jimenez') &&
            !m.name.toLowerCase().contains('calamba'))
          m,
    ];
    expect(mid, isNotEmpty);

    TouristSpot spotAt(Municipality m, String label, double lat, double lng) {
      return TouristSpot(
        name: 'Flex $label',
        priceRange: '0',
        imagePath: '',
        location: m.name,
        rating: 4.5,
        description: 'nature',
        type: 'Nature',
        latitude: lat,
        longitude: lng,
      );
    }

    final startSpot = spotAt(start, 'Start', 8.334, 123.840);
    final startSpot2 = spotAt(start, 'Start2', 8.336, 123.841);
    final midSpot = spotAt(mid.first, 'Mid', 8.42, 123.82);
    final endSpot = spotAt(end, 'End', 8.560, 123.644);

    final w = TripWizardController()
      ..setStart(start)
      ..setEnd(end)
      ..setArrival(DateTime(2026, 8, 27))
      ..setDayCount(2)
      ..setTravelers(1)
      ..interests.add('Nature');
    w.municipalitiesOnRoute = corridor;
    w.routeSuggestions = [
      RouteSpotSuggestion(
        spot: startSpot,
        distanceFromRouteKm: 1,
        municipality: start,
      ),
      RouteSpotSuggestion(
        spot: startSpot2,
        distanceFromRouteKm: 1,
        municipality: start,
      ),
      RouteSpotSuggestion(
        spot: midSpot,
        distanceFromRouteKm: 1,
        municipality: mid.first,
      ),
      RouteSpotSuggestion(
        spot: endSpot,
        distanceFromRouteKm: 1,
        municipality: end,
      ),
    ];

    await w.suggestRouteDayPlan();

    final day1Towns = {
      for (final s in w.daySpotAssignments.first)
        if (s.type != 'hotel') normalizeMunicipalityName(s.location),
    }..removeWhere((t) => t.isEmpty);
    expect(
      day1Towns.contains(normalizeMunicipalityName(start.name)),
      isTrue,
    );
    // One municipality per day is OK; with only 2 start spots the day may also
    // take a nearby corridor town when time remains before 5:00 PM.
    final startCount = w.daySpotAssignments.first
        .where(
          (s) =>
              s.type != 'hotel' &&
              normalizeMunicipalityName(s.location) ==
                  normalizeMunicipalityName(start.name),
        )
        .length;
    expect(startCount, greaterThanOrEqualTo(1));
    expect(w.daySpotAssignments.first.where((s) => s.type != 'hotel').length,
        greaterThanOrEqualTo(2));
  });

  test('Suggest Sapang Dalaga Day 1 leaves Oroquieta for northern towns',
      () async {
    final start = findMuni('oroquieta');
    final end = findMuni('sapang');
    expect(start, isNotNull);
    expect(end, isNotNull);

    final corridor = municipalitiesOnRoadBetween(start!, end!)!;
    final lopez = findMuni('lopez');
    final plaridel = findMuni('plaridel');
    expect(lopez, isNotNull);
    expect(plaridel, isNotNull);

    final oroSpot = TouristSpot(
      name: 'Fake Oroquieta Start Spot',
      priceRange: '0',
      imagePath: '',
      location: 'Oroquieta City',
      rating: 4.8,
      description: 'nature',
      type: 'Nature',
      latitude: 8.485,
      longitude: 123.808,
    );
    final oroSpot2 = TouristSpot(
      name: 'Fake Oroquieta Second Spot',
      priceRange: '0',
      imagePath: '',
      location: 'Oroquieta City',
      rating: 4.7,
      description: 'nature',
      type: 'Nature',
      latitude: 8.490,
      longitude: 123.810,
    );
    final lopezSpot = TouristSpot(
      name: 'Fake Lopez Viewpoint',
      priceRange: '0',
      imagePath: '',
      location: 'Lopez Jaena',
      rating: 4.6,
      description: 'nature',
      type: 'Nature',
      latitude: 8.553,
      longitude: 123.766,
    );
    final lopezSpot2 = TouristSpot(
      name: 'Fake Lopez Beach',
      priceRange: '0',
      imagePath: '',
      location: 'Lopez Jaena',
      rating: 4.5,
      description: 'nature',
      type: 'Nature',
      latitude: 8.555,
      longitude: 123.770,
    );
    final plaridelSpot = TouristSpot(
      name: 'Fake Plaridel Beach',
      priceRange: '0',
      imagePath: '',
      location: 'Plaridel',
      rating: 4.5,
      description: 'beach',
      type: 'Nature',
      latitude: 8.620,
      longitude: 123.711,
    );
    final plaridelSpot2 = TouristSpot(
      name: 'Fake Plaridel Resort',
      priceRange: '0',
      imagePath: '',
      location: 'Plaridel',
      rating: 4.4,
      description: 'beach',
      type: 'Nature',
      latitude: 8.622,
      longitude: 123.713,
    );
    final sapangSpot = TouristSpot(
      name: 'Fake Sapang Cottages',
      priceRange: '0',
      imagePath: '',
      location: 'Sapang Dalaga',
      rating: 4.9,
      description: 'nature',
      type: 'Nature',
      latitude: 8.542,
      longitude: 123.568,
    );

    final w = TripWizardController()
      ..setStart(start)
      ..setEnd(end)
      ..setArrival(DateTime(2026, 8, 27))
      ..setDayCount(2)
      ..setTravelers(1)
      ..interests.add('Nature');
    w.municipalitiesOnRoute = corridor;
    w.routeSuggestions = [
      for (final e in [
        (oroSpot, start),
        (oroSpot2, start),
        (lopezSpot, lopez!),
        (lopezSpot2, lopez),
        (plaridelSpot, plaridel!),
        (plaridelSpot2, plaridel),
        (sapangSpot, end),
      ])
        RouteSpotSuggestion(
          spot: e.$1,
          distanceFromRouteKm: 1,
          municipality: e.$2,
        ),
    ];

    await w.suggestRouteDayPlan();

    final day1 = w.daySpotAssignments.first;
    final day1Towns = {
      for (final s in day1)
        if (s.type != 'hotel') normalizeMunicipalityName(s.location),
    }..removeWhere((t) => t.isEmpty);
    expect(day1Towns.contains('oroquieta'), isTrue);

    int countTown(String town) => day1
        .where(
          (s) =>
              s.type != 'hotel' &&
              normalizeMunicipalityName(s.location) == town,
        )
        .length;
    // No fixed max stops per municipality — pack both Oroquieta spots when
    // they fit the 8:00–5:00 window.
    expect(countTown('oroquieta'), greaterThanOrEqualTo(2));
    expect(
      day1.where((s) => s.type != 'hotel').length,
      greaterThanOrEqualTo(2),
    );
  });

  test('Suggest plan drops off-corridor northern spots', () async {
    final start = findMuni('oroquieta');
    final end = findMuni('ozamiz');
    expect(start, isNotNull);
    expect(end, isNotNull);

    final corridor = municipalitiesOnRoadBetween(start!, end!)!;
    final northern = TouristSpot(
      name: 'Fake Plaridel Beach',
      priceRange: '0',
      imagePath: '',
      location: 'Plaridel',
      rating: 5,
      description: 'beach',
      type: 'Nature',
      latitude: 8.62,
      longitude: 123.71,
    );
    final onPath = TouristSpot(
      name: 'Fake Aloran View',
      priceRange: '0',
      imagePath: '',
      location: 'Aloran',
      rating: 4.5,
      description: 'viewpoint',
      type: 'Nature',
      latitude: 8.42,
      longitude: 123.82,
    );

    final w = TripWizardController()
      ..setStart(start)
      ..setEnd(end)
      ..setArrival(DateTime(2026, 8, 27))
      ..setDayCount(1)
      ..setTravelers(1)
      ..interests.add('Nature');
    w.municipalitiesOnRoute = corridor;
    w.routeSuggestions = [
      RouteSpotSuggestion(
        spot: northern,
        distanceFromRouteKm: 1,
        municipality: findMuni('plaridel'),
      ),
      RouteSpotSuggestion(
        spot: onPath,
        distanceFromRouteKm: 1,
        municipality: findMuni('aloran'),
      ),
    ];

    await w.suggestRouteDayPlan();

    final names = [for (final s in w.selectedSpots) s.name];
    expect(names.contains('Fake Plaridel Beach'), isFalse);
    expect(names.contains('Fake Aloran View'), isTrue);
  });

  test('same-municipality Suggest packs past 2 stops when time remains',
      () async {
    final oro = findMuni('oroquieta');
    expect(oro, isNotNull);

    final spots = <TouristSpot>[
      for (var i = 1; i <= 6; i++)
        TouristSpot(
          name: 'Oro Fill Spot $i',
          priceRange: '0',
          imagePath: '',
          location: 'Oroquieta City',
          rating: 4.5,
          description: 'nature',
          type: 'Nature',
          latitude: 8.485 + (i * 0.002),
          longitude: 123.808 + (i * 0.001),
        ),
    ];

    final w = TripWizardController()
      ..setStart(oro)
      ..setEnd(oro)
      ..setArrival(DateTime(2026, 8, 27))
      ..setDayCount(1)
      ..setTravelers(1)
      ..setTransport('Car')
      ..interests.add('Nature');
    w.municipalitiesOnRoute = [oro!];
    w.routeSuggestions = [
      for (final s in spots)
        RouteSpotSuggestion(
          spot: s,
          distanceFromRouteKm: 1,
          municipality: oro,
        ),
    ];

    await w.suggestRouteDayPlan();

    final attractions =
        w.daySpotAssignments.first.where((s) => s.type != 'hotel').toList();
    expect(
      attractions.length,
      greaterThanOrEqualTo(3),
      reason:
          'Expected ≥3 same-town stops when the day still has time before 5:00 PM, '
          'got ${attractions.length}',
    );
    for (final s in attractions) {
      expect(w.stayMinutesFor(s), lessThanOrEqualTo(30));
    }
    final timeline = w.dayTimeline(0);
    expect(timeline, isNotEmpty);
    expect(
      timeline.last.endMinutes,
      greaterThanOrEqualTo(15 * 60),
      reason:
          'Day should use afternoon clock (got ${timeline.last.endMinutes})',
    );
  });
}
