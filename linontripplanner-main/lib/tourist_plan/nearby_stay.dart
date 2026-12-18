import 'dart:convert';
import 'dart:math' as math;

import 'package:http/http.dart' as http;

import '../data.dart';
import '../municipality_bus_terminals.dart' show haversineDistanceKm;
import '../municipality_coordinates.dart';
import '../services/public_firestore_read.dart';
import 'tourist_travel_estimates.dart';

/// Registered place to stay near the last stop of a day.
/// Distances come from the road table or a road-adjusted estimate.
/// Missing fields stay null — never invented.
class NearbyStay {
  final String id;
  final String name;
  final String typeLabel;
  final String location;
  final String? imageUrl;
  final String? contact;
  final double? rating;
  final int? pricePerNightPhp;
  final double? latitude;
  final double? longitude;

  /// Pin used on the map: the stay itself, or the town center when that is all we have.
  final double? mapLatitude;
  final double? mapLongitude;

  /// Road km from the reference spot when coordinates exist.
  final double? roadKm;

  /// True when [roadKm] uses the municipality center because the stay has no pin.
  final bool distanceFromTownCenter;

  /// `registered`, `catalog`, or `openstreetmap`.
  final String source;

  const NearbyStay({
    required this.id,
    required this.name,
    required this.typeLabel,
    required this.location,
    this.imageUrl,
    this.contact,
    this.rating,
    this.pricePerNightPhp,
    this.latitude,
    this.longitude,
    this.mapLatitude,
    this.mapLongitude,
    this.roadKm,
    this.distanceFromTownCenter = false,
    this.source = 'registered',
  });

  String get distanceLabel {
    final km = roadKm;
    if (km == null) return 'Distance unavailable';
    if (km < 0.15) return 'Nearby';
    final body = km < 1
        ? '${(km * 1000).round()} m'
        : '${km.toStringAsFixed(1)} km';
    if (distanceFromTownCenter) return 'About $body (town center)';
    return body;
  }
}

int compareStayCloseness(NearbyStay a, NearbyStay b) {
  final ak = a.roadKm ?? 9999;
  final bk = b.roadKm ?? 9999;
  final byKm = ak.compareTo(bk);
  if (byKm != 0) return byKm;
  if (a.distanceFromTownCenter != b.distanceFromTownCenter) {
    return a.distanceFromTownCenter ? 1 : -1;
  }
  return a.name.compareTo(b.name);
}

/// Closest stays first. Widens [kStaySearchRadiiKm] until something matches.
List<NearbyStay> rankNearbyStays(List<NearbyStay> stays, {int limit = 6}) {
  final withKm = stays.where((s) => s.roadKm != null).toList()
    ..sort(compareStayCloseness);
  for (final radius in kStaySearchRadiiKm) {
    final inside = withKm.where((s) => s.roadKm! <= radius).toList();
    if (inside.isNotEmpty) return inside.take(limit).toList();
  }
  if (withKm.isNotEmpty) return withKm.take(limit).toList();
  return stays.where((s) => s.roadKm == null).take(limit).toList();
}

const List<double> kStaySearchRadiiKm = [15, 30, 50, 90];

bool stayTypeMatches(String raw) {
  final t = raw.toLowerCase().trim();
  if (t.isEmpty) return true;
  if (_nonLodgingCategory(t)) return false;
  const keys = [
    'hotel',
    'resort',
    'inn',
    'lodging',
    'lodge',
    'homestay',
    'pension',
    'guest',
    'hostel',
    'motel',
    'accommodation',
    'apartment',
    'condo',
    'transient',
    'boarding',
  ];
  return keys.any(t.contains);
}

bool _nonLodgingCategory(String t) {
  const blocked = [
    'restaurant',
    'resto',
    'cafe',
    'coffee',
    'attraction',
    'museum',
    'park',
    'beach',
    'falls',
    'viewpoint',
    'church',
    'mall',
    'shop',
    'store',
    'events place',
    'event place',
    'mice',
  ];
  return blocked.any(t.contains);
}

/// True when a tourist-spot catalog entry is real overnight lodging.
///
/// Day-visit types (Nature / Adventure / Culture / Food) are never shown in
/// "Where to Stay Tonight?" — even if the name contains "Resort".
bool catalogSpotIsLodging(TouristSpot spot) {
  final type = spot.type.trim().toLowerCase();
  if (type == 'hotel') return true;
  if (type == 'nature' ||
      type == 'adventure' ||
      type == 'culture' ||
      type == 'food') {
    return false;
  }
  // Relaxation / other: require an explicit lodging category — not name-only.
  final cat = spot.category.trim();
  if (cat.isEmpty) return false;
  return stayTypeMatches(cat);
}

/// Loads registered accommodations and ranks them near [anchor].
class NearbyStayFinder {
  NearbyStayFinder._();
  static final NearbyStayFinder instance = NearbyStayFinder._();

  List<NearbyStay>? _establishments;
  Future<void>? _loading;

  Future<List<NearbyStay>> near(
    TouristSpot anchor, {
    int limit = 6,
    Set<String> excludeNames = const {},
  }) async {
    await _ensureLoaded();
    final blocked = {
      for (final n in excludeNames) n.trim().toLowerCase(),
    }..removeWhere((n) => n.isEmpty);
    final measured = <NearbyStay>[];
    for (final stay in _establishments ?? const <NearbyStay>[]) {
      if (blocked.contains(stay.name.trim().toLowerCase())) continue;
      // Registered establishments first; skip catalog day-visit leftovers.
      if (stay.source == 'catalog' &&
          !stayTypeMatches(stay.typeLabel) &&
          stay.typeLabel.toLowerCase() != 'accommodation') {
        continue;
      }
      final measuredStay = _withDistance(anchor, stay);
      if (measuredStay != null) measured.add(measuredStay);
    }

    // Same municipality gets a small boost so local lodging wins close ties.
    final boosted = [
      for (final s in measured)
        if (_sameTown(anchor.location, s.location) && s.roadKm != null)
          NearbyStay(
            id: s.id,
            name: s.name,
            typeLabel: s.typeLabel,
            location: s.location,
            imageUrl: s.imageUrl,
            contact: s.contact,
            rating: s.rating,
            pricePerNightPhp: s.pricePerNightPhp,
            latitude: s.latitude,
            longitude: s.longitude,
            mapLatitude: s.mapLatitude,
            mapLongitude: s.mapLongitude,
            roadKm: math.max(0.0, s.roadKm! - 1.5),
            distanceFromTownCenter: s.distanceFromTownCenter,
            source: s.source,
          )
        else
          s,
    ];

    var ranked = rankNearbyStays(boosted, limit: limit * 2);
    // Restore true distances from the unboosted list for display.
    if (ranked.isNotEmpty) {
      final byId = {for (final s in measured) s.id: s};
      ranked = [
        for (final s in ranked) byId[s.id] ?? s,
      ];
    }
    // Prefer registered accommodations over catalog tourist spots.
    ranked.sort((a, b) {
      final as = a.source == 'registered' ? 0 : (a.source == 'openstreetmap' ? 1 : 2);
      final bs = b.source == 'registered' ? 0 : (b.source == 'openstreetmap' ? 1 : 2);
      final bySource = as.compareTo(bs);
      if (bySource != 0) return bySource;
      return compareStayCloseness(a, b);
    });
    ranked = ranked.take(limit).toList();

    if (ranked.isEmpty) {
      ranked = await _osmNear(anchor, limit: limit);
      if (blocked.isNotEmpty) {
        ranked = [
          for (final s in ranked)
            if (!blocked.contains(s.name.trim().toLowerCase())) s,
        ];
      }
    }
    return ranked;
  }

  Future<NearbyStay?> closest(
    TouristSpot anchor, {
    Set<String> excludeNames = const {},
  }) async {
    final list = await near(anchor, limit: 1, excludeNames: excludeNames);
    return list.isEmpty ? null : list.first;
  }

  Future<void> _ensureLoaded() {
    // Reload when catalog was empty on first pass (spots still loading).
    if (_establishments != null &&
        _establishments!.isEmpty &&
        allSpots.isNotEmpty) {
      _loading = null;
      _establishments = null;
    }
    final existing = _loading;
    if (existing != null) return existing;
    final future = _load();
    _loading = future;
    return future;
  }

  Future<void> _load() async {
    final out = <NearbyStay>[];
    final seen = <String>{};

    try {
      final snap =
          await fetchPublicFirestoreCollection('accommodation_establishments');
      for (final doc in snap.docs) {
        final data = doc.data();
        final status = '${data['status'] ?? ''}'.trim().toLowerCase();
        if (status.isNotEmpty &&
            status != 'active' &&
            status != 'approved' &&
            status != 'approve') {
          continue;
        }
        final name = '${data['businessName'] ?? data['name'] ?? ''}'.trim();
        if (name.isEmpty) continue;
        final category = '${data['category'] ?? data['type'] ?? ''}'.trim();
        // Collection is for tourism establishments; keep lodging, drop clear non-stays.
        if (category.isNotEmpty && !stayTypeMatches(category)) continue;
        final stay = _fromEstablishment(doc.id, name, category, data);
        if (seen.add(stay.name.toLowerCase())) out.add(stay);
      }
    } catch (_) {
      // Catalog + OSM fallbacks still apply.
    }

    for (final spot in allSpots) {
      // Only real lodging catalog entries — never Nature "Beach Resort" day spots.
      if (!catalogSpotIsLodging(spot)) continue;
      if (!seen.add(spot.name.toLowerCase())) continue;
      out.add(
        NearbyStay(
          id: 'spot:${spot.firestoreDocId ?? spot.name}',
          name: spot.displayName,
          typeLabel: _catalogTypeLabel(spot),
          location: spot.location,
          imageUrl: spot.imagePath.trim().isEmpty ? null : spot.imagePath,
          contact: null,
          rating: spot.rating > 0 ? spot.rating : null,
          pricePerNightPhp: null,
          latitude: spot.latitude,
          longitude: spot.longitude,
          source: 'catalog',
        ),
      );
    }
    _establishments = out;
  }

  String _catalogTypeLabel(TouristSpot spot) {
    final blob = '${spot.category} ${spot.type} ${spot.name}'.toLowerCase();
    if (blob.contains('resort')) return 'Resort';
    if (blob.contains('hotel')) return 'Hotel';
    if (blob.contains('inn')) return 'Inn';
    if (blob.contains('pension')) return 'Pension house';
    if (blob.contains('homestay')) return 'Homestay';
    if (blob.contains('guest')) return 'Guesthouse';
    if (spot.type == 'hotel') return 'Hotel';
    return 'Accommodation';
  }

  NearbyStay _fromEstablishment(
    String id,
    String name,
    String category,
    Map<String, dynamic> data,
  ) {
    final barangay = '${data['barangay'] ?? ''}'.trim();
    final municipality = '${data['municipality'] ?? ''}'.trim();
    final location = '${data['location'] ?? ''}'.trim();
    final address = location.isNotEmpty
        ? location
        : [barangay, municipality].where((s) => s.isNotEmpty).join(', ');
    final images = <String>[];
    final cover = '${data['coverImageUrl'] ?? ''}'.trim();
    if (cover.startsWith('http')) images.add(cover);
    final gallery = data['galleryUrls'];
    if (gallery is List) {
      for (final item in gallery) {
        final url = '$item'.trim();
        if (url.startsWith('http')) images.add(url);
      }
    }
    final contact = '${data['contactNumber'] ?? data['phone'] ?? ''}'.trim();
    final ratingRaw = data['rating'];
    final rating = ratingRaw is num ? ratingRaw.toDouble() : null;
    final coords = _coords(data);
    return NearbyStay(
      id: id,
      name: name,
      typeLabel: category.isEmpty ? 'Accommodation' : category,
      location: address.isEmpty ? municipality : address,
      imageUrl: images.isEmpty ? null : images.first,
      contact: contact.isEmpty ? null : contact,
      rating: rating != null && rating > 0 ? rating : null,
      pricePerNightPhp: _minRoomPrice(data),
      latitude: coords?.$1,
      longitude: coords?.$2,
      source: 'registered',
    );
  }

  (double, double)? _coords(Map<String, dynamic> data) {
    double? lat;
    double? lng;
    final latRaw = data['latitude'] ?? data['lat'];
    final lngRaw = data['longitude'] ?? data['lng'] ?? data['lon'];
    if (latRaw is num) lat = latRaw.toDouble();
    if (lngRaw is num) lng = lngRaw.toDouble();
    if (latRaw is String) lat = double.tryParse(latRaw);
    if (lngRaw is String) lng = double.tryParse(lngRaw);
    final geo = data['coordinates'] ?? data['geo'] ?? data['locationGeo'];
    if (geo is Map) {
      final gLat = geo['latitude'] ?? geo['lat'];
      final gLng = geo['longitude'] ?? geo['lng'];
      if (gLat is num) lat = gLat.toDouble();
      if (gLng is num) lng = gLng.toDouble();
    }
    if (lat == null || lng == null) return null;
    if (lat.abs() < 0.01 && lng.abs() < 0.01) return null;
    return (lat, lng);
  }

  int? _minRoomPrice(Map<String, dynamic> data) {
    final direct = data['pricePerNight'];
    if (direct is num && direct > 0) return direct.round();
    final inventory = data['roomInventory'];
    if (inventory is! Map) return null;
    int? best;
    for (final value in inventory.values) {
      if (value is! Map) continue;
      final price = value['pricePerNight'];
      if (price is num && price > 0) {
        final n = price.round();
        if (best == null || n < best) best = n;
      }
    }
    return best;
  }

  NearbyStay? _withDistance(TouristSpot anchor, NearbyStay stay) {
    var lat = stay.latitude;
    var lng = stay.longitude;
    var townEstimate = false;
    if (lat == null || lng == null) {
      final town = _townFor(stay.location);
      if (town == null) {
        // Same LGU as the last spot — keep with unavailable pin distance.
        if (_sameTown(anchor.location, stay.location)) {
          return NearbyStay(
            id: stay.id,
            name: stay.name,
            typeLabel: stay.typeLabel,
            location: stay.location,
            imageUrl: stay.imageUrl,
            contact: stay.contact,
            rating: stay.rating,
            pricePerNightPhp: stay.pricePerNightPhp,
            latitude: stay.latitude,
            longitude: stay.longitude,
            roadKm: 0,
            distanceFromTownCenter: true,
            source: stay.source,
          );
        }
        return null;
      }
      final point = getMunicipalityCoordinates(town);
      if (point == null) return null;
      lat = point.latitude;
      lng = point.longitude;
      townEstimate = true;
    }
    final proxy = TouristSpot(
      name: stay.name,
      priceRange: '',
      imagePath: stay.imageUrl ?? '',
      location: stay.location.isEmpty ? (anchor.location) : stay.location,
      rating: stay.rating ?? 0,
      description: '',
      type: 'hotel',
      latitude: lat,
      longitude: lng,
    );
    var km = spotDistanceKm(anchor, proxy);
    if (km == null) {
      if (_sameTown(anchor.location, stay.location)) {
        km = 0;
        townEstimate = true;
      } else {
        return null;
      }
    }
    // Same coordinates used to drop stays with km <= 0.
    if (km < 0) return null;
    return NearbyStay(
      id: stay.id,
      name: stay.name,
      typeLabel: stay.typeLabel,
      location: stay.location,
      imageUrl: stay.imageUrl,
      contact: stay.contact,
      rating: stay.rating,
      pricePerNightPhp: stay.pricePerNightPhp,
      latitude: stay.latitude,
      longitude: stay.longitude,
      mapLatitude: lat,
      mapLongitude: lng,
      roadKm: km,
      distanceFromTownCenter: townEstimate,
      source: stay.source,
    );
  }

  bool _sameTown(String a, String b) {
    final ka = normalizeMunicipalityKey(a);
    final kb = normalizeMunicipalityKey(b);
    if (ka.isEmpty || kb.isEmpty) return false;
    if (ka == kb) return true;
    if (ka.contains(kb) || kb.contains(ka)) return true;
    final townA = _townFor(a);
    final townB = _townFor(b);
    return townA != null &&
        townB != null &&
        (identical(townA, townB) || townA.name == townB.name);
  }

  Municipality? _townFor(String location) {
    final raw = location.trim();
    if (raw.isEmpty) return null;
    for (final town in municipalities) {
      if (localityHintBelongsToMunicipality(raw, town)) return town;
      if (normalizeMunicipalityKey(raw)
          .contains(normalizeMunicipalityKey(town.shortName))) {
        if (normalizeMunicipalityKey(town.shortName).length >= 4) return town;
      }
    }
    return null;
  }

  /// Real lodging nodes from OpenStreetMap when ATMOS has none nearby.
  Future<List<NearbyStay>> _osmNear(TouristSpot anchor, {int limit = 6}) async {
    final lat = anchor.latitude;
    final lng = anchor.longitude;
    if (lat == null || lng == null) {
      final town = _townFor(anchor.location);
      final center = town == null ? null : getMunicipalityCoordinates(town);
      if (center == null) return const [];
      return _osmAround(center.latitude, center.longitude, anchor, limit: limit);
    }
    return _osmAround(lat, lng, anchor, limit: limit);
  }

  Future<List<NearbyStay>> _osmAround(
    double lat,
    double lng,
    TouristSpot anchor, {
    int limit = 6,
  }) async {
    final radii = [12000, 25000, 45000];
    for (final radius in radii) {
      try {
        final stays = await _queryOverpass(lat, lng, radius, anchor);
        if (stays.isNotEmpty) {
          return rankNearbyStays(stays, limit: limit);
        }
      } catch (_) {
        // Try wider radius / fall through to empty.
      }
    }
    return const [];
  }

  Future<List<NearbyStay>> _queryOverpass(
    double lat,
    double lng,
    int radiusMeters,
    TouristSpot anchor,
  ) async {
    final query = '''
[out:json][timeout:25];
(
  node["tourism"~"hotel|guest_house|hostel|motel|chalet|apartment|alpine_hut"](around:$radiusMeters,$lat,$lng);
  way["tourism"~"hotel|guest_house|hostel|motel|chalet|apartment|alpine_hut"](around:$radiusMeters,$lat,$lng);
  node["amenity"="love_hotel"](around:$radiusMeters,$lat,$lng);
);
out center tags 30;
''';
    final uri = Uri.parse('https://overpass-api.de/api/interpreter');
    final response = await http
        .post(
          uri,
          headers: const {
            'Content-Type': 'application/x-www-form-urlencoded',
            'User-Agent': 'AtmosTRS-TripPlanner/1.0',
          },
          body: {'data': query},
        )
        .timeout(const Duration(seconds: 28));
    if (response.statusCode != 200) return const [];
    final decoded = jsonDecode(response.body);
    if (decoded is! Map) return const [];
    final elements = decoded['elements'];
    if (elements is! List) return const [];

    final out = <NearbyStay>[];
    final seen = <String>{};
    for (final raw in elements) {
      if (raw is! Map) continue;
      final tags = raw['tags'];
      if (tags is! Map) continue;
      final name = '${tags['name'] ?? ''}'.trim();
      if (name.isEmpty) continue;
      if (!seen.add(name.toLowerCase())) continue;
      double? elat;
      double? elng;
      if (raw['lat'] is num && raw['lon'] is num) {
        elat = (raw['lat'] as num).toDouble();
        elng = (raw['lon'] as num).toDouble();
      } else if (raw['center'] is Map) {
        final c = raw['center'] as Map;
        if (c['lat'] is num && c['lon'] is num) {
          elat = (c['lat'] as num).toDouble();
          elng = (c['lon'] as num).toDouble();
        }
      }
      if (elat == null || elng == null) continue;
      final tourism = '${tags['tourism'] ?? tags['amenity'] ?? 'hotel'}';
      final addr = [
        if ('${tags['addr:street'] ?? ''}'.trim().isNotEmpty)
          '${tags['addr:street']}'.trim(),
        if ('${tags['addr:city'] ?? tags['addr:municipality'] ?? ''}'
            .trim()
            .isNotEmpty)
          '${tags['addr:city'] ?? tags['addr:municipality']}'.trim(),
      ].join(', ');
      final phone = '${tags['phone'] ?? tags['contact:phone'] ?? ''}'.trim();
      final proxy = TouristSpot(
        name: name,
        priceRange: '',
        imagePath: '',
        location: addr.isEmpty ? anchor.location : addr,
        rating: 0,
        description: '',
        type: 'hotel',
        latitude: elat,
        longitude: elng,
      );
      final km = spotDistanceKm(anchor, proxy) ??
          haversineDistanceKm(
                anchor.latitude ?? lat,
                anchor.longitude ?? lng,
                elat,
                elng,
              ) *
              1.25;
      out.add(
        NearbyStay(
          id: 'osm:${raw['type']}:${raw['id']}',
          name: name,
          typeLabel: _osmTypeLabel(tourism),
          location: addr.isEmpty ? 'Near ${anchor.location}' : addr,
          contact: phone.isEmpty ? null : phone,
          latitude: elat,
          longitude: elng,
          mapLatitude: elat,
          mapLongitude: elng,
          roadKm: km,
          source: 'openstreetmap',
        ),
      );
    }
    return out;
  }

  String _osmTypeLabel(String tourism) {
    switch (tourism.toLowerCase()) {
      case 'guest_house':
        return 'Guesthouse';
      case 'hostel':
        return 'Hostel';
      case 'motel':
        return 'Motel';
      case 'chalet':
        return 'Chalet';
      case 'apartment':
        return 'Apartment';
      default:
        return 'Hotel';
    }
  }
}
