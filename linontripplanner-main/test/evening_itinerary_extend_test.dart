import 'package:flutter_test/flutter_test.dart';
import 'package:trip_plan/data.dart';
import 'package:trip_plan/tourist_plan/day_timeline_schedule.dart';
import 'package:trip_plan/tourist_plan/trip_wizard_controller.dart';

TouristSpot _spot(
  String name, {
  required double lat,
  required double lng,
  String location = 'Ozamiz City',
  String description = '',
  String type = 'Nature',
  String category = 'Beach',
}) {
  return TouristSpot(
    name: name,
    priceRange: '100-500',
    imagePath: '',
    location: location,
    rating: 4.2,
    description: description,
    type: type,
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

TripWizardController _localWizard() {
  final w = TripWizardController();
  w.start = _muni('Ozamiz City');
  w.end = _muni('Ozamiz City');
  w.arrivalDate = DateTime(2026, 6, 1);
  w.departureDate = DateTime(2026, 6, 1);
  w.interests.addAll({'Beach', 'Nature', 'Food'});
  w.daySpotAssignments = [[]];
  w.activeTravelDayIndex = -1;
  return w;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('verifiedOpeningWindow', () {
    test('returns null when hours are not stated', () {
      final spot = _spot(
        'Park',
        lat: 8.15,
        lng: 123.84,
        description: 'A scenic park near the bay',
      );
      expect(verifiedOpeningWindow(spot), isNull);
    });

    test('parses explicit am/pm hours from description', () {
      final spot = _spot(
        'Night Market',
        lat: 8.15,
        lng: 123.84,
        description: 'Open 4:00 PM - 10:00 PM daily',
        type: 'Food',
        category: 'Food',
      );
      final hours = verifiedOpeningWindow(spot);
      expect(hours, isNotNull);
      expect(hours!.open, 16 * 60);
      expect(hours.close, 22 * 60);
    });

    test('spotOpenForVisitAt rejects closed or too-late arrivals', () {
      const hours = (open: 16 * 60, close: 21 * 60);
      expect(
        spotOpenForVisitAt(
          hours: hours,
          arriveMinutes: 17 * 60,
          stayMinutes: 30,
        ),
        isTrue,
      );
      expect(
        spotOpenForVisitAt(
          hours: hours,
          arriveMinutes: 21 * 60,
          stayMinutes: 30,
        ),
        isFalse,
      );
      expect(
        spotOpenForVisitAt(
          hours: hours,
          arriveMinutes: 20 * 60 + 50,
          stayMinutes: 30,
        ),
        isFalse,
      );
    });
  });

  group('evening itinerary auto-extend', () {
    test('adds verified evening stop when day ends at/before 5PM', () {
      final w = _localWizard();
      // Short daytime loop that finishes before the 5:00 PM target.
      final daytime = [
        for (var i = 0; i < 3; i++)
          _spot(
            'Day Spot $i',
            lat: 8.150 + i * 0.001,
            lng: 123.840,
            description: 'Open 8:00 AM - 5:00 PM',
          ),
      ];
      // Verified hours stay open past 5:00 PM — eligible for evening extend.
      final evening = _spot(
        'Baywalk Sunset',
        lat: 8.154,
        lng: 123.841,
        description: 'Open 8:00 AM - 9:00 PM · sunset viewing',
        category: 'Beach',
      );

      w.daySpotAssignments[0] = List.from(daytime);
      w.selectedSpots
        ..clear()
        ..addAll(daytime);
      w.routeSuggestions = [
        RouteSpotSuggestion(
          spot: evening,
          distanceFromRouteKm: 0.2,
        ),
      ];

      final beforeEnd = w.dayEndMinutesFor(0);
      w.extendItineraryWithEveningActivities();

      final names = [
        for (final s in w.daySpotAssignments[0])
          if (s.type != 'hotel') s.name,
      ];
      expect(names, contains('Baywalk Sunset'));

      final visits = w
          .dayTimeline(0)
          .where((b) => b.kind == DayTimelineKind.visit)
          .toList();
      final eveningVisit =
          visits.firstWhere((b) => b.spot?.name == 'Baywalk Sunset');
      expect(eveningVisit.startMinutes, greaterThan(0));
      expect(eveningVisit.endMinutes, greaterThan(eveningVisit.startMinutes));
      // Planned end may move past the soft 5:00 PM target when hours allow.
      expect(w.dayEndMinutesFor(0), greaterThanOrEqualTo(beforeEnd));
    });

    test('does not add destinations without verified operating hours', () {
      final w = _localWizard();
      final morning = _spot(
        'Morning Beach',
        lat: 8.150,
        lng: 123.840,
        description: 'Open 8:00 AM - 5:00 PM',
      );
      final unknown = _spot(
        'Mystery Spot',
        lat: 8.151,
        lng: 123.841,
        description: 'Popular scenic area',
      );

      w.daySpotAssignments[0] = [morning];
      w.selectedSpots
        ..clear()
        ..add(morning);
      w.routeSuggestions = [
        RouteSpotSuggestion(
          spot: unknown,
          distanceFromRouteKm: 0.2,
        ),
      ];

      w.extendItineraryWithEveningActivities();

      final names = [
        for (final s in w.daySpotAssignments[0])
          if (s.type != 'hotel') s.name,
      ];
      expect(names, isNot(contains('Mystery Spot')));
      expect(names, ['Morning Beach']);
    });

    test('does not add a spot that is closed at the estimated arrival', () {
      final w = _localWizard();
      // Pack the day so arrival at a 5PM-closing spot would be after close.
      final packed = [
        for (var i = 0; i < 8; i++)
          _spot(
            'Stop $i',
            lat: 8.10 + i * 0.01,
            lng: 123.80,
            description: 'Open 8:00 AM - 5:00 PM',
          ),
      ];
      final closesAtFive = _spot(
        'Closes Early',
        lat: 8.19,
        lng: 123.80,
        description: 'Open 8:00 AM - 5:00 PM',
      );

      w.daySpotAssignments[0] = List.from(packed);
      w.selectedSpots
        ..clear()
        ..addAll(packed);
      w.routeSuggestions = [
        RouteSpotSuggestion(
          spot: closesAtFive,
          distanceFromRouteKm: 0.5,
        ),
      ];

      w.extendItineraryWithEveningActivities();

      final names = [
        for (final s in w.daySpotAssignments[0])
          if (s.type != 'hotel') s.name,
      ];
      expect(names, isNot(contains('Closes Early')));
    });

    test('multi-day does not place end-municipality evening stop on day 0', () {
      final w = TripWizardController();
      w.start = _muni('Ozamiz City');
      w.end = _muni('Oroquieta City');
      w.arrivalDate = DateTime(2026, 6, 1);
      w.departureDate = DateTime(2026, 6, 2);
      w.interests.addAll({'Beach', 'Nature'});
      w.daySpotAssignments = [[], []];
      w.activeTravelDayIndex = -1;

      final day0 = _spot(
        'Ozamiz Park',
        lat: 8.150,
        lng: 123.840,
        location: 'Ozamiz City',
        description: 'Open 8:00 AM - 5:00 PM',
      );
      final endTownEvening = _spot(
        'Oroquieta Night Walk',
        lat: 8.485,
        lng: 123.805,
        location: 'Oroquieta City',
        description: 'Open 4:00 PM - 9:00 PM',
      );

      w.daySpotAssignments[0] = [day0];
      w.daySpotAssignments[1] = [
        _spot(
          'Day2 Spot',
          lat: 8.480,
          lng: 123.800,
          location: 'Oroquieta City',
          description: 'Open 8:00 AM - 5:00 PM',
        ),
      ];
      w.selectedSpots
        ..clear()
        ..addAll([day0, ...w.daySpotAssignments[1]]);
      w.routeSuggestions = [
        RouteSpotSuggestion(
          spot: endTownEvening,
          distanceFromRouteKm: 1.0,
        ),
      ];

      w.extendItineraryWithEveningActivities();

      final day0Names = [
        for (final s in w.daySpotAssignments[0])
          if (s.type != 'hotel') s.name,
      ];
      expect(day0Names, isNot(contains('Oroquieta Night Walk')));
    });
  });
}
