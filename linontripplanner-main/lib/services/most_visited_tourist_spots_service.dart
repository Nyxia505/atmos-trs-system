import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';

import '../data.dart';
import 'reports/report_check_ins.dart';

/// One destination ranked by verified QR check-in visits.
class MostVisitedSpotRank {
  final TouristSpot spot;
  final int visitCount;
  final String municipality;

  const MostVisitedSpotRank({
    required this.spot,
    required this.visitCount,
    required this.municipality,
  });
}

/// Unique verified visit key: one tourist → one spot → one calendar day.
String mostVisitedDedupKey({
  required String identity,
  required String spotKey,
  required DateTime at,
}) {
  final day =
      '${at.year.toString().padLeft(4, '0')}-${at.month.toString().padLeft(2, '0')}-${at.day.toString().padLeft(2, '0')}';
  return '${identity.trim().toLowerCase()}|$spotKey|$day';
}

String? mostVisitedSpotKeyFromRecord(CheckInRecord record) {
  final linked = record.spot ??
      (record.spotName.trim().isEmpty
          ? null
          : findTouristSpotByNameFuzzy(record.spotName));
  if (linked != null) {
    final docId = (linked.firestoreDocId ?? '').trim();
    if (docId.isNotEmpty) return docId;
    final nameKey = normalizeTourismNameKey(linked.name);
    if (nameKey.isNotEmpty) return nameKey;
  }
  final raw = normalizeTourismNameKey(record.spotName);
  return raw.isEmpty ? null : raw;
}

/// Rank destinations from QR check-in records (no hardcoded order).
///
/// Rules:
/// - Invalid: missing timestamp, or unresolvable empty spot name → skipped.
/// - Duplicate: same identity + spot + calendar day → counted once.
List<MostVisitedSpotRank> rankMostVisitedFromRecords(
  Iterable<CheckInRecord> records, {
  int limit = 20,
}) {
  final uniqueKeys = <String>{};
  final counts = <String, int>{};
  final spotByKey = <String, TouristSpot>{};
  final muniByKey = <String, String>{};

  for (final record in records) {
    final at = record.at;
    if (at == null) continue;
    final spotKey = mostVisitedSpotKeyFromRecord(record);
    if (spotKey == null || spotKey.isEmpty) continue;

    final identity = record.identity.trim();
    if (identity.isEmpty) continue;

    final dedup = mostVisitedDedupKey(
      identity: identity,
      spotKey: spotKey,
      at: at,
    );
    if (!uniqueKeys.add(dedup)) continue;

    counts[spotKey] = (counts[spotKey] ?? 0) + 1;

    final linked = record.spot ??
        findTouristSpotByNameFuzzy(record.spotName) ??
        spotByKey[spotKey];
    if (linked != null) {
      spotByKey[spotKey] = linked;
      if ((muniByKey[spotKey] ?? '').isEmpty) {
        muniByKey[spotKey] = linked.location.trim().isNotEmpty
            ? linked.location.trim()
            : record.municipalityName.trim();
      }
    } else if (record.spotName.trim().isNotEmpty) {
      // Keep a placeholder only when the catalog has not loaded this spot yet.
      spotByKey.putIfAbsent(
        spotKey,
        () => TouristSpot(
          name: record.spotName.trim(),
          priceRange: '',
          imagePath: '',
          location: record.municipalityName.trim(),
          rating: 0,
          description: '',
          type: 'spot',
        ),
      );
      if ((muniByKey[spotKey] ?? '').isEmpty) {
        muniByKey[spotKey] = record.municipalityName.trim();
      }
    }
  }

  final ranked = <MostVisitedSpotRank>[];
  for (final e in counts.entries) {
    final spot = spotByKey[e.key];
    if (spot == null) continue;
    // Prefer live catalog copy when available (image / municipality).
    final live = findTouristSpotByNameFuzzy(spot.name) ??
        liveAuthoritativeTouristSpot(spot) ??
        spot;
    ranked.add(
      MostVisitedSpotRank(
        spot: live,
        visitCount: e.value,
        municipality: (muniByKey[e.key] ?? live.location).trim().isEmpty
            ? live.location
            : (muniByKey[e.key] ?? live.location),
      ),
    );
  }

  ranked.sort((a, b) {
    final byVisits = b.visitCount.compareTo(a.visitCount);
    if (byVisits != 0) return byVisits;
    return a.spot.name.compareTo(b.spot.name);
  });

  if (limit <= 0) return ranked;
  return ranked.take(limit).toList(growable: false);
}

/// Live Most Visited rankings from Firestore `qr_checkins`.
///
/// Rankings recompute whenever the collection snapshot updates.
class MostVisitedTouristSpotsService {
  MostVisitedTouristSpotsService._();

  static final MostVisitedTouristSpotsService instance =
      MostVisitedTouristSpotsService._();

  final ValueNotifier<int> revision = ValueNotifier<int>(0);

  List<MostVisitedSpotRank> _ranked = const [];
  Map<String, int> _visitCountsBySpotKey = const {};
  Object? lastError;
  bool ready = false;

  StreamSubscription<QuerySnapshot<Map<String, dynamic>>>? _sub;
  int _retainCount = 0;

  List<MostVisitedSpotRank> get ranked => _ranked;

  List<MostVisitedSpotRank> top({int limit = 10}) =>
      _ranked.take(limit).toList(growable: false);

  /// Unique verified visit count for a spot (0 when unknown).
  int visitCountForSpot(TouristSpot spot) {
    var best = 0;
    for (final id in _candidateKeys(spot)) {
      final v = _visitCountsBySpotKey[id];
      if (v != null && v > best) best = v;
    }
    // Also match by ranked list name when keys drifted.
    for (final row in _ranked) {
      if (normalizeTourismNameKey(row.spot.name) ==
          normalizeTourismNameKey(spot.name)) {
        if (row.visitCount > best) best = row.visitCount;
      }
    }
    return best;
  }

  Map<String, int> get visitCountsBySpotKey =>
      Map<String, int>.unmodifiable(_visitCountsBySpotKey);

  void retain() {
    _retainCount++;
    if (_retainCount == 1) _start();
  }

  void release() {
    if (_retainCount <= 0) return;
    _retainCount--;
    if (_retainCount == 0) _stop();
  }

  void _start() {
    _sub?.cancel();
    _sub = FirebaseFirestore.instance
        .collection(kQrCheckInsCollection)
        .snapshots()
        .listen(
      (snap) {
        lastError = null;
        ready = true;
        _applyRecords([
          for (final doc in snap.docs)
            CheckInRecord.fromRaw(doc.id, doc.data()),
        ]);
      },
      onError: (Object error, StackTrace stack) {
        debugPrint('MostVisitedTouristSpotsService: $error\n$stack');
        lastError = error;
        ready = true;
        revision.value++;
      },
    );
  }

  void _stop() {
    _sub?.cancel();
    _sub = null;
  }

  /// Test / seed hook — apply pre-parsed records without Firestore.
  @visibleForTesting
  void applyRecordsForTest(List<CheckInRecord> records) {
    ready = true;
    lastError = null;
    _applyRecords(records);
  }

  void _applyRecords(List<CheckInRecord> records) {
    final ranked = rankMostVisitedFromRecords(records, limit: 40);
    final counts = <String, int>{};
    for (final row in ranked) {
      for (final id in _candidateKeys(row.spot)) {
        final prev = counts[id] ?? 0;
        if (row.visitCount > prev) counts[id] = row.visitCount;
      }
    }
    _ranked = ranked;
    _visitCountsBySpotKey = counts;
    revision.value++;
  }

  Set<String> _candidateKeys(TouristSpot spot) {
    final ids = <String>{};
    void add(String? raw) {
      final id = (raw ?? '').trim();
      if (id.isEmpty) return;
      ids.add(id);
      final nk = normalizeTourismNameKey(id);
      if (nk.isNotEmpty) ids.add(nk);
    }

    add(spot.firestoreDocId);
    add(normalizeTourismNameKey(spot.name));
    final linked = findTouristSpotByNameFuzzy(spot.name);
    if (linked != null) {
      add(linked.firestoreDocId);
      add(normalizeTourismNameKey(linked.name));
    }
    return ids;
  }
}
