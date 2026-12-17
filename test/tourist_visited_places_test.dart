import 'package:atmos_trs_system/services/user_activity_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final now = DateTime(2026, 12, 9, 23, 30);
  const uid = 'new-tourist';

  VisitRecord place(String id, DateTime at) {
    return VisitRecord(
      spotId: id,
      spotName: id,
      category: 'Spot',
      visitedAt: at,
    );
  }

  test('a new account with no QR scans has no visited places', () {
    final visits = UserActivityService.visitsForTourist(
      uid: uid,
      qrRows: const [],
      checkinRows: const [],
      local: [
        place('beach', now.subtract(const Duration(days: 3))),
        place('falls', now.subtract(const Duration(days: 2))),
        place('church', now.subtract(const Duration(days: 1))),
        place('park', now.subtract(const Duration(hours: 5))),
      ],
      firestoreQueried: true,
      now: now,
    );
    expect(visits, isEmpty);
  });

  test('only this tourist\'s own scans count', () {
    final visits = UserActivityService.visitsForTourist(
      uid: uid,
      qrRows: [
        {
          'userId': uid,
          'spotId': 'hoyohoy',
          'spotName': 'Hoyohoy',
          'timestamp': now.subtract(const Duration(hours: 1)).toIso8601String(),
        },
        {
          'userId': 'someone-else',
          'spotId': 'beach',
          'spotName': 'Beach',
          'timestamp': now.toIso8601String(),
        },
      ],
      checkinRows: const [],
      local: const [],
      firestoreQueried: true,
      now: now,
    );
    expect(visits.map((v) => v.spotId), ['hoyohoy']);
  });

  test('a scan saved seconds ago is kept until Firestore returns it', () {
    final visits = UserActivityService.visitsForTourist(
      uid: uid,
      qrRows: const [],
      checkinRows: const [],
      local: [place('hoyohoy', now.subtract(const Duration(seconds: 20)))],
      firestoreQueried: true,
      now: now,
    );
    expect(visits.map((v) => v.spotId), ['hoyohoy']);
  });

  test('offline keeps the last confirmed list', () {
    final cached = [place('hoyohoy', now.subtract(const Duration(days: 1)))];
    final visits = UserActivityService.visitsForTourist(
      uid: uid,
      qrRows: const [],
      checkinRows: const [],
      local: cached,
      firestoreQueried: false,
      now: now,
    );
    expect(visits.map((v) => v.spotId), ['hoyohoy']);
  });
}
