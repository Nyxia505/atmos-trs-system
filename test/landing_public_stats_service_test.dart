import 'package:atmos_trs_system/services/landing_public_stats_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('counts active Misamis Occidental spots the two modules show', () {
    final counts = LandingPublicStatsService.countsFromSpotRows(const [
      {
        'id': 'lake_duminagat',
        'name': 'Lake Duminagat',
        'status': 'Active',
        'municipality': 'Don Victoriano Chiongbian',
      },
      {
        'id': 'closed_park',
        'name': 'Closed Park',
        'status': 'Inactive',
        'municipalityId': 'oroquieta',
      },
      {
        'id': 'outside',
        'name': 'Other Province Beach',
        'status': 'Active',
        'municipalityId': 'cagayan-de-oro',
        'municipality': 'Cagayan de Oro',
      },
    ]);

    expect(counts.touristSpots, 1);
    expect(counts.vrTours, 5);
  });

  test('counts the shared Clear Pano catalog plus other launchable tours', () {
    final counts = LandingPublicStatsService.countsFromSpotRows(const [
      {
        'id': 'oroquieta_city_boulevard_and_peoples_park',
        'name': 'Oroquieta City Boulevard And People\u2019s Park',
        'status': 'Active',
        'municipalityId': 'oroquieta',
      },
      {
        'id': 'custom_lookout',
        'name': 'Custom Lookout',
        'status': 'published',
        'municipality': 'Jimenez',
        'vr_link': 'https://tours.clearpano.com/custom',
      },
      {
        'id': 'owner_preview',
        'name': 'Owner Preview',
        'status': 'Active',
        'municipalityId': 'clarin',
        'vr_link': 'https://tiiny.host/manage/abc',
      },
    ]);

    expect(counts.touristSpots, 3);
    expect(counts.vrTours, 6);
  });

  test('treats a missing status as active when the LGU is known', () {
    final counts = LandingPublicStatsService.countsFromSpotRows(const [
      {
        'id': 'panaon_seaside',
        'name': 'Panaon Seaside',
        'municipalityId': 'panaon',
      },
    ]);

    expect(counts.touristSpots, 1);
    expect(counts.vrTours, 5);
  });
}
