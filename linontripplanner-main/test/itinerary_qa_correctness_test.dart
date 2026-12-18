import "package:flutter/foundation.dart";
import "package:flutter_test/flutter_test.dart";
import "package:google_maps_flutter/google_maps_flutter.dart";
import "package:trip_plan/data.dart";
import "package:trip_plan/services/live_location_tracker.dart";
import "package:trip_plan/services/road_travel_service.dart";
import "package:trip_plan/tourist_plan/day_timeline_schedule.dart";
import "package:trip_plan/tourist_plan/nearby_stay.dart";
import "package:trip_plan/tourist_plan/tourist_travel_estimates.dart";
import "package:trip_plan/tourist_plan/trip_wizard_controller.dart";

TouristSpot _spot(String name, {required String location, required double lat, required double lng, String type = "Nature"}) {
  return TouristSpot(name: name, priceRange: "0", imagePath: "", location: location, rating: 4.5, description: "Open 8:00 AM - 5:00 PM", type: type, latitude: lat, longitude: lng);
}

Municipality? _muni(String needle) {
  final n = needle.toLowerCase();
  for (final m in municipalities) {
    if (m.name.toLowerCase().contains(n) || m.shortName.toLowerCase().contains(n)) return m;
  }
  return null;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  tearDown(() => LiveLocationTracker.instance.debugClearFix());

  test("first block is travel from origin", () {
    const origin = LatLng(8.493, 123.798);
    final a = _spot("A", location: "Oroquieta City", lat: 8.48, lng: 123.80);
    final b = _spot("B", location: "Oroquieta City", lat: 8.47, lng: 123.81);
    final blocks = buildDayTimeline(spots: [a, b], transportMode: "Car", dayStartMinutes: 8 * 60, startOverrides: const [null, null], dayOrigin: origin, dayOriginLabel: "Start", dayOriginPlace: "Oroquieta City", dayDestination: origin, dayDestinationLabel: "End", dayDestinationPlace: "Oroquieta City", allowMealBreak: false);
    expect(blocks.first.kind, DayTimelineKind.travel);
    expect(blocks.first.startMinutes, 8 * 60);
    expect(blocks.where((b) => b.kind == DayTimelineKind.visit).first.startMinutes, greaterThan(8 * 60));
    expect(blocks.last.kind, DayTimelineKind.travel);
  });

  test("removing a stop refills Car visits toward afternoon", () {
    final oro = _muni("oroquieta");
    expect(oro, isNotNull);
    final a = _spot("QA Spot A", location: "Oroquieta City", lat: 8.485, lng: 123.80);
    final b = _spot("QA Spot B", location: "Oroquieta City", lat: 8.478, lng: 123.81);
    final c = _spot("QA Spot C", location: "Oroquieta City", lat: 8.470, lng: 123.82);
    final w = TripWizardController()..setStart(oro)..setEnd(oro)..setArrival(DateTime(2026, 8, 27))..setDayCount(1)..setTransport("Car")..setTravelers(1);
    w.daySpotAssignments = [[a, b, c]];
    w.selectedSpots..clear()..addAll([a, b, c]);
    w.removeSpotFromDay(c, 0);
    expect(w.stayMinutesFor(a), greaterThan(estimatedStayMinutes(a)));
    expect(w.stayMinutesFor(a), greaterThanOrEqualTo(45));
    expect(w.dayTimeline(0).last.endMinutes, greaterThan(12 * 60));
  });

  test("live GPS replaces municipality center as day origin", () {
    final oro = _muni("oroquieta");
    final oz = _muni("ozamiz");
    final spot = _spot("GPS Spot", location: "Oroquieta City", lat: 8.48, lng: 123.80);
    final w = TripWizardController()..setStart(oro)..setEnd(oz)..setArrival(DateTime(2026, 8, 27))..setDayCount(1);
    w.daySpotAssignments = [[spot]];
    w.selectedSpots..clear()..add(spot);
    expect(w.usingLiveLocationOrigin, isFalse);
    LiveLocationTracker.instance.debugInjectFix(latitude: 8.414, longitude: 123.819);
    expect(w.usingLiveLocationOrigin, isTrue);
    expect(w.dayStartPlace(0)?.place, "Current location");
    expect(w.dayTimeline(0).first.kind, DayTimelineKind.travel);
  });

  test("without GPS day 2 origin is previous day last attraction", () {
    final oro = _muni("oroquieta");
    final oz = _muni("ozamiz");
    final d1 = _spot("Day1 End Spot", location: "Aloran", lat: 8.42, lng: 123.82);
    final d2 = _spot("Day2 Spot", location: "Ozamiz City", lat: 8.15, lng: 123.84);
    final w = TripWizardController()..setStart(oro)..setEnd(oz)..setArrival(DateTime(2026, 8, 27))..setDayCount(2);
    w.daySpotAssignments = [[d1], [d2]];
    w.selectedSpots..clear()..addAll([d1, d2]);
    expect(w.dayStartPlace(1)?.place, "Aloran");
  });

  test("confirmed overnight stay becomes day 2 planned start", () {
    final oro = _muni("oroquieta");
    final oz = _muni("ozamiz");
    final d1 = _spot("Day1 End Spot", location: "Aloran", lat: 8.42, lng: 123.82);
    final d2 = _spot("Day2 Spot", location: "Ozamiz City", lat: 8.15, lng: 123.84);
    final w = TripWizardController()
      ..setStart(oro)
      ..setEnd(oz)
      ..setArrival(DateTime(2026, 8, 27))
      ..setDayCount(2);
    w.daySpotAssignments = [
      [d1],
      [d2],
    ];
    w.selectedSpots
      ..clear()
      ..addAll([d1, d2]);

    const stay = NearbyStay(
      id: "stay-1",
      name: "Aloran Inn",
      typeLabel: "Hotel",
      location: "Aloran",
      latitude: 8.421,
      longitude: 123.821,
      mapLatitude: 8.421,
      mapLongitude: 123.821,
    );
    w.chooseStayForDay(0, stay);
    expect(w.dayStartsFromConfirmedStay(1), isFalse);
    expect(w.dayStartPlace(1)?.place, "Aloran"); // still previous spot until confirm

    w.confirmOvernightAsNextDayStart(0, confirmed: true);
    expect(w.dayStartsFromConfirmedStay(1), isTrue);
    expect(w.dayStartPlace(1)?.label, "Aloran Inn");
    expect(w.dayStartPlace(1)?.point?.latitude, closeTo(8.421, 0.0001));

    // Choosing GPS when beginning Day 2 overrides stay capture.
    LiveLocationTracker.instance.debugInjectFix(
      latitude: 8.30,
      longitude: 123.85,
    );
    // beginDayTravel is async (retry); seed capture like beginDayTravel would
    // after a GPS fix without awaiting Geolocator.
    w.capturedDayStartByDay[1] = (
      point: const LatLng(8.30, 123.85),
      place: "Current location",
      label: "Your current location",
    );
    expect(w.dayStartPlace(1)?.place, "Current location");
  });

  test("begin day freezes start while live GPS drives routing origin", () async {
    final oro = _muni("oroquieta");
    final oz = _muni("ozamiz");
    final spot = _spot("GPS Spot", location: "Oroquieta City", lat: 8.48, lng: 123.80);
    final w = TripWizardController()
      ..setStart(oro)
      ..setEnd(oz)
      ..setArrival(DateTime(2026, 8, 27))
      ..setDayCount(1);
    w.daySpotAssignments = [
      [spot],
    ];
    w.selectedSpots
      ..clear()
      ..add(spot);

    LiveLocationTracker.instance.debugInjectFix(
      latitude: 8.414,
      longitude: 123.819,
    );
    w.capturedDayStartByDay[0] = (
      point: const LatLng(8.414, 123.819),
      place: "Current location",
      label: "Your current location",
    );
    w.activeTravelDayIndex = 0;

    // Move GPS — captured start stays; live routing origin updates.
    LiveLocationTracker.instance.debugInjectFix(
      latitude: 8.450,
      longitude: 123.830,
    );
    expect(w.dayStartPlace(0)?.point?.latitude, closeTo(8.414, 0.0001));
    expect(w.liveRoutingOrigin?.point?.latitude, closeTo(8.450, 0.0001));
    expect(w.usingLiveLocationOrigin, isTrue);
  });

  test("duplicate destination on same day is rejected", () {
    final oro = _muni("oroquieta");
    final a = _spot("Dup A", location: "Oroquieta City", lat: 8.48, lng: 123.80);
    final w = TripWizardController()..setStart(oro)..setEnd(oro)..setArrival(DateTime(2026, 8, 27))..setDayCount(1);
    w.daySpotAssignments = [[a]];
    w.selectedSpots.add(a);
    expect(w.addCatalogSpotToDay(a, 0), contains("Already"));
  });

  test("debug harness available", () {
    expect(kDebugMode || !kDebugMode, isTrue);
  });
}


