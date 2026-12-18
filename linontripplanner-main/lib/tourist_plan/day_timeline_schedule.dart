import 'package:google_maps_flutter/google_maps_flutter.dart';

import '../data.dart';
import '../municipality_bus_terminals.dart' show haversineDistanceKm;
import '../services/road_travel_service.dart';
import 'meal_break_finder.dart';
import 'tourist_travel_estimates.dart';

enum DayTimelineKind { travel, visit, mealBreak, buffer }

/// One block on a day's timeline (travel, visit, or break).
class DayTimelineBlock {
  final DayTimelineKind kind;
  final int startMinutes;
  final int endMinutes;
  final TouristSpot? spot;
  final TouristLegEstimate? leg;
  final String label;

  const DayTimelineBlock({
    required this.kind,
    required this.startMinutes,
    required this.endMinutes,
    this.spot,
    this.leg,
    required this.label,
  });

  int get durationMinutes =>
      (endMinutes - startMinutes).clamp(0, 24 * 60);
}

/// Raise base stay times toward [maxVisitMinutes] using leftover schedule
/// minutes (not an equal split — weighted by each spot's base stay).
Map<String, int> allocateVisitMinutesToFillDay({
  required List<TouristSpot> spots,
  required int nonVisitMinutes,
  required int budgetMinutes,
  int maxVisitMinutes = kMaxVisitMinutesPerSpot,
}) {
  if (spots.isEmpty) return const {};
  final cap = maxVisitMinutes.clamp(1, kMaxVisitMinutesPerSpot);
  final base = <String, int>{
    for (final s in spots) s.name: estimatedStayMinutes(s).clamp(1, cap),
  };
  var used = nonVisitMinutes;
  for (final m in base.values) {
    used += m;
  }
  var leftover = budgetMinutes - used;
  if (leftover <= 0) return base;

  final room = <String, int>{
    for (final e in base.entries)
      e.key: (cap - e.value).clamp(0, cap),
  };
  final totalRoom = room.values.fold<int>(0, (a, b) => a + b);
  if (totalRoom <= 0) return base;

  final out = Map<String, int>.from(base);
  // Heavier base stays get a larger share of leftover minutes.
  final weightSum = base.values.fold<int>(0, (a, b) => a + b);
  var granted = 0;
  for (final s in spots) {
    final w = weightSum <= 0 ? 1 : base[s.name]!;
    final share = ((leftover * w) / weightSum).floor().clamp(0, room[s.name]!);
    out[s.name] = base[s.name]! + share;
    granted += share;
  }
  // Distribute any rounding remainder 1 minute at a time.
  var rem = (leftover - granted).clamp(0, leftover);
  for (final s in spots) {
    if (rem <= 0) break;
    final can = cap - out[s.name]!;
    if (can <= 0) continue;
    out[s.name] = out[s.name]! + 1;
    rem--;
  }
  return out;
}

/// Soft opening window (minutes from midnight) when hours are known or inferred.
({int open, int close})? estimatedOpeningWindow(TouristSpot spot) {
  final parsed = verifiedOpeningWindow(spot);
  if (parsed != null) return parsed;

  switch (spot.type) {
    case 'Nature':
    case 'Adventure':
      return (open: 7 * 60, close: 17 * 60);
    case 'Culture':
      return (open: 9 * 60, close: 17 * 60);
    case 'Food':
      return (open: 10 * 60, close: 21 * 60);
    case 'Relaxation':
    case 'hotel':
      return (open: 8 * 60, close: 22 * 60);
    default:
      return (open: 8 * 60, close: 17 * 60);
  }
}

/// Opening hours only when explicitly stated on the spot (description /
/// category / name). Returns null when hours cannot be verified — callers
/// must not assume the destination is open.
({int open, int close})? verifiedOpeningWindow(TouristSpot spot) {
  return _parseHoursFromText(
    '${spot.description} ${spot.category} ${spot.name}',
  );
}

/// Soft evening packing horizon (9:00 PM). Used when extending past the
/// 5:00 PM day-end *target* with verified evening destinations.
const int kEveningHorizonMinutes = 21 * 60;

/// Minimum time a tourist should still have on-site before closing.
const int kMinEveningEnjoyMinutes = 20;

/// True when [arriveMinutes] falls inside [hours] with enough time to enjoy
/// the visit before close (stay is shortened to remaining open time when needed).
bool spotOpenForVisitAt({
  required ({int open, int close}) hours,
  required int arriveMinutes,
  required int stayMinutes,
  int minEnjoyMinutes = kMinEveningEnjoyMinutes,
}) {
  if (arriveMinutes < hours.open) return false;
  if (arriveMinutes >= hours.close) return false;
  final remaining = hours.close - arriveMinutes;
  if (remaining < minEnjoyMinutes) return false;
  final stay = stayMinutes.clamp(minEnjoyMinutes, remaining);
  return arriveMinutes + stay <= hours.close;
}

/// Max idle wait before a visit for "opens at …". Longer waits are ignored so
/// an 8:00 AM day start is not pushed to late afternoon by bad/soft hours.
const int kMaxOpeningWaitMinutes = 45;

({int open, int close})? _parseHoursFromText(String text) {
  final lower = text.toLowerCase();
  // Explicit am/pm only — avoids "20-50 pesos", "4.5-5.0", name dashes, etc.
  // e.g. "8:00 AM - 5:00 PM", "open 8am-5pm", "from 9 am to 6 pm"
  final ampm = RegExp(
    r'(\d{1,2})(?::(\d{2}))?\s*(am|pm)\s*(?:[-–]|to)\s*(\d{1,2})(?::(\d{2}))?\s*(am|pm)',
    caseSensitive: false,
  ).firstMatch(lower);
  if (ampm != null) {
    final open = _clockToMinutes(
      int.parse(ampm.group(1)!),
      int.tryParse(ampm.group(2) ?? '0') ?? 0,
      ampm.group(3)!,
    );
    final close = _clockToMinutes(
      int.parse(ampm.group(4)!),
      int.tryParse(ampm.group(5) ?? '0') ?? 0,
      ampm.group(6)!,
    );
    if (close > open) return (open: open, close: close);
  }
  // Military times only with HH:MM (or HH.MM) and an hours/open keyword.
  final military = RegExp(
    r'(?:open(?:ing)?(?:\s*hours?)?|hours?)\s*[:=]?\s*'
    r'([01]?\d|2[0-3])[:.]([0-5]\d)\s*[-–]\s*([01]?\d|2[0-3])[:.]([0-5]\d)',
    caseSensitive: false,
  ).firstMatch(lower);
  if (military != null) {
    final open = int.parse(military.group(1)!) * 60 +
        int.parse(military.group(2)!);
    final close = int.parse(military.group(3)!) * 60 +
        int.parse(military.group(4)!);
    if (close > open) return (open: open, close: close);
  }
  return null;
}

int _clockToMinutes(int hour, int minute, String ampm) {
  var h = hour % 12;
  if (ampm.toLowerCase() == 'pm') h += 12;
  return h * 60 + minute.clamp(0, 59);
}

/// Target arrival at the day's ending point (default 5:00 PM).
/// From an 8:00 AM start this is a 9-hour touring window.
const int kDefaultDayEndMinutes = 17 * 60;

/// Lunch break length when the day crosses midday.
const int kLunchBreakMinutes = 45;

/// Short rest buffer between travel arrival and a visit.
const int kArrivalBufferMinutes = 10;

/// Build a realistic day timeline: travel legs, visits (arrival→departure),
/// meal breaks, and soft opening-hour waits.
///
/// When [dayOrigin] is set, the first block is road travel from that point to
/// the first destination (start municipality or previous day's last stop).
List<DayTimelineBlock> buildDayTimeline({
  required List<TouristSpot> spots,
  required String transportMode,
  required int dayStartMinutes,
  required List<int?> startOverrides,
  int dayEndMinutes = kDefaultDayEndMinutes,
  int travelers = 1,
  LatLng? dayOrigin,
  String? dayOriginLabel,
  String? dayOriginPlace,
  LatLng? dayDestination,
  String? dayDestinationLabel,
  String? dayDestinationPlace,
  Map<String, int>? stayMinutesBySpot,
  MealBreakSuggestion? lunchSuggestion,
  bool allowMealBreak = true,
}) {
  if (spots.isEmpty && dayDestination == null) return const [];

  final blocks = <DayTimelineBlock>[];
  var cursor = dayStartMinutes;
  var lunchInserted = false;

  // No attractions: still schedule the direct origin → end road leg so the
  // selected ending point is always reached on the timeline.
  if (spots.isEmpty && dayDestination != null && dayOrigin != null) {
    final travel = _travelMinutesBetweenPoints(
      fromLat: dayOrigin.latitude,
      fromLng: dayOrigin.longitude,
      fromPlace: dayOriginPlace,
      to: dayDestination,
      toPlace: dayDestinationPlace,
      mode: transportMode,
    );
    final endSpot = TouristSpot(
      name: dayDestinationLabel ?? 'End point',
      priceRange: '',
      imagePath: '',
      location: dayDestinationPlace ?? dayDestinationLabel ?? '',
      rating: 0,
      description: '',
      type: 'spot',
      latitude: dayDestination.latitude,
      longitude: dayDestination.longitude,
    );
    final leg = _legFromOrigin(
      origin: dayOrigin,
      originLabel: dayOriginLabel ?? 'Start',
      originPlace: dayOriginPlace ?? '',
      to: endSpot,
      mode: transportMode,
      travelers: travelers,
      travelMinutes: travel,
    );
    final travelEnd = cursor + travel;
    final distBit = leg == null
        ? ''
        : (leg.pending
            ? ' · routing…'
            : (leg.unreachable
                ? ' · no road route'
                : ' · ${leg.distanceLabel}'));
    blocks.add(
      DayTimelineBlock(
        kind: DayTimelineKind.travel,
        startMinutes: cursor,
        endMinutes: travelEnd,
        leg: leg,
        label:
            'To ${dayDestinationLabel ?? 'end'} · ${formatHoursMinutes(travel)}$distBit',
      ),
    );
    return blocks;
  }

  for (var i = 0; i < spots.length; i++) {
    final spot = spots[i];

    // Travel: origin → first spot, or previous spot → next.
    if (i == 0 && dayOrigin != null) {
      final travel = _travelMinutesFromOrigin(
        origin: dayOrigin,
        originPlace: dayOriginPlace,
        to: spot,
        mode: transportMode,
      );
      final leg = _legFromOrigin(
        origin: dayOrigin,
        originLabel: dayOriginLabel ?? 'Start',
        originPlace: dayOriginPlace ?? '',
        to: spot,
        mode: transportMode,
        travelers: travelers,
        travelMinutes: travel,
      );
      final travelStart = cursor;
      final travelEnd = travelStart + travel + kArrivalBufferMinutes;
      final distBit = leg == null
          ? ''
          : (leg.pending
              ? ' · routing…'
              : (leg.unreachable
                  ? ' · no road route'
                  : ' · ${leg.distanceLabel}'));
      blocks.add(
        DayTimelineBlock(
          kind: DayTimelineKind.travel,
          startMinutes: travelStart,
          endMinutes: travelEnd,
          leg: leg,
          label: 'Travel · ${formatHoursMinutes(travel)}$distBit',
        ),
      );
      cursor = travelEnd;
    } else if (i > 0) {
      final prev = spots[i - 1];
      final estimate = buildRouteEstimate(
        orderedStops: [prev, spot],
        mode: transportMode,
        tourists: travelers,
      );
      final leg = estimate.legs.isEmpty ? null : estimate.legs.first;
      final travel = _travelMinutesForPair(
        from: prev,
        to: spot,
        mode: transportMode,
        leg: leg,
      );
      final travelStart = cursor;
      final travelEnd = travelStart + travel + kArrivalBufferMinutes;
      final distBit = leg == null
          ? ''
          : (leg.pending
              ? ' · routing…'
              : (leg.unreachable
                  ? ' · no road route'
                  : ' · ${leg.distanceLabel}'));
      blocks.add(
        DayTimelineBlock(
          kind: DayTimelineKind.travel,
          startMinutes: travelStart,
          endMinutes: travelEnd,
          leg: leg,
          label: 'Travel · ${formatHoursMinutes(travel)}$distBit',
        ),
      );
      cursor = travelEnd;
    }

    // Lunch before this visit when the day naturally crosses midday and the
    // remaining window still fits a meal + later stops + end leg.
    if (allowMealBreak &&
        !lunchInserted &&
        spots.length >= 2 &&
        cursor >= 11 * 60 + 30 &&
        cursor <= 14 * 60) {
      final mealMins =
          lunchSuggestion?.mealDurationMinutes ?? kLunchBreakMinutes;
      final remainingToEnd = dayEndMinutes - cursor;
      // Skip lunch if it would leave almost no time for visits + end travel.
      if (remainingToEnd >= mealMins + 60) {
        final lunchEnd = cursor + mealMins;
        final place = lunchSuggestion?.establishment;
        final mealLeg = lunchSuggestion == null || place == null
            ? null
            : TouristLegEstimate(
                from: TouristSpot(
                  name: 'Current stop',
                  priceRange: '',
                  imagePath: '',
                  location: _nearPlaceForLunch(spots, i),
                  rating: 0,
                  description: '',
                  type: 'spot',
                ),
                to: place,
                distanceKm: lunchSuggestion.distanceKm,
                travelMinutes: lunchSuggestion.travelMinutes,
                transportFeePhp: 0,
                mode: transportMode,
              );
        final nameBit = place == null
            ? 'Meal break'
            : 'Lunch · ${place.displayName}';
        final locBit = place == null ? '' : ' (${place.location})';
        final travelBit = lunchSuggestion == null
            ? ''
            : ' · ${lunchSuggestion.distanceKm.toStringAsFixed(1)} km · '
                '${formatHoursMinutes(lunchSuggestion.travelMinutes)}';
        blocks.add(
          DayTimelineBlock(
            kind: DayTimelineKind.mealBreak,
            startMinutes: cursor,
            endMinutes: lunchEnd,
            spot: place,
            leg: mealLeg,
            label:
                '$nameBit$locBit · ${formatHoursMinutes(mealMins)}$travelBit',
          ),
        );
        cursor = lunchEnd;
        lunchInserted = true;
      }
    }

    final override =
        i < startOverrides.length ? startOverrides[i] : null;
    var arrive = override ?? cursor;

    // Opening hours: short waits only. Never idle for hours (e.g. bogus
    // "opens 5 PM" must not push an 8:00 AM start to late afternoon).
    final hours = estimatedOpeningWindow(spot);
    if (hours != null && arrive < hours.open && override == null) {
      final wait = hours.open - arrive;
      if (wait <= kMaxOpeningWaitMinutes) {
        blocks.add(
          DayTimelineBlock(
            kind: DayTimelineKind.buffer,
            startMinutes: arrive,
            endMinutes: hours.open,
            spot: spot,
            label: 'Wait until opens',
          ),
        );
        arrive = hours.open;
      }
    }

    var stay = stayMinutesBySpot?[spot.name] ?? estimatedStayMinutes(spot);
    stay = stay.clamp(5, kMaxVisitMinutesPerSpot);
    // Only trim for closing when we are already inside the open window.
    if (hours != null &&
        arrive >= hours.open &&
        arrive < hours.close &&
        arrive + stay > hours.close) {
      final remaining = hours.close - arrive;
      if (remaining >= 5) {
        stay = remaining.clamp(5, kMaxVisitMinutesPerSpot);
      }
    }

    final depart = arrive + stay;
    blocks.add(
      DayTimelineBlock(
        kind: DayTimelineKind.visit,
        startMinutes: arrive,
        endMinutes: depart,
        spot: spot,
        label: spot.displayName,
      ),
    );
    cursor = depart;
  }

  // Final road leg to the selected ending point (target arrival ≤ 5:00 PM).
  if (dayDestination != null && spots.isNotEmpty) {
    final last = spots.last;
    final travel = _travelMinutesBetweenPoints(
      fromLat: last.latitude,
      fromLng: last.longitude,
      fromPlace: last.location,
      to: dayDestination,
      toPlace: dayDestinationPlace,
      mode: transportMode,
    );
    final endSpot = TouristSpot(
      name: dayDestinationLabel ?? 'End point',
      priceRange: '',
      imagePath: '',
      location: dayDestinationPlace ?? dayDestinationLabel ?? '',
      rating: 0,
      description: '',
      type: 'spot',
      latitude: dayDestination.latitude,
      longitude: dayDestination.longitude,
    );
    final leg = _legFromOrigin(
      origin: LatLng(last.latitude ?? dayDestination.latitude,
          last.longitude ?? dayDestination.longitude),
      originLabel: last.displayName,
      originPlace: last.location,
      to: endSpot,
      mode: transportMode,
      travelers: travelers,
      travelMinutes: travel,
    );
    final travelStart = cursor;
    final travelEnd = travelStart + travel;
    final distBit = leg == null
        ? ''
        : (leg.pending
            ? ' · routing…'
            : (leg.unreachable
                ? ' · no road route'
                : ' · ${leg.distanceLabel}'));
    blocks.add(
      DayTimelineBlock(
        kind: DayTimelineKind.travel,
        startMinutes: travelStart,
        endMinutes: travelEnd,
        leg: leg,
        label:
            'To ${dayDestinationLabel ?? 'end'} · ${formatHoursMinutes(travel)}$distBit',
      ),
    );
    cursor = travelEnd;
  }

  return blocks;
}

String _nearPlaceForLunch(List<TouristSpot> spots, int nextIndex) {
  if (nextIndex > 0) return spots[nextIndex - 1].location;
  if (spots.isNotEmpty) return spots.first.location;
  return '';
}

/// Visit start minutes derived from [buildDayTimeline] (for list UIs).
List<int> visitStartMinutesFromTimeline(List<DayTimelineBlock> blocks) {
  return [
    for (final b in blocks)
      if (b.kind == DayTimelineKind.visit) b.startMinutes,
  ];
}

/// Estimated total active minutes for packing a day
/// (travel + visit + arrival buffers + rest + final leg to end).
///
/// Total ≈ Σ travel + Σ visit (≤30 each) + rest/breaks + travel to endpoint.
/// [dayEndMinutes] is the target *arrival* at [dayDestination].
int estimatePackedDayMinutes({
  required List<TouristSpot> spots,
  required String transportMode,
  int travelers = 1,
  LatLng? dayOrigin,
  String? dayOriginPlace,
  LatLng? dayDestination,
  String? dayDestinationPlace,
  /// When set, every attraction uses this stay length (e.g. 30) so packing
  /// targets a full day through the visit cap instead of short base stays.
  int? forceVisitMinutes,
}) {
  if (spots.isEmpty) {
    if (dayDestination == null || dayOrigin == null) return 0;
    return _travelMinutesBetweenPoints(
      fromLat: dayOrigin.latitude,
      fromLng: dayOrigin.longitude,
      fromPlace: dayOriginPlace,
      to: dayDestination,
      toPlace: dayDestinationPlace,
      mode: transportMode,
    );
  }
  var total = 0;
  for (var i = 0; i < spots.length; i++) {
    total += forceVisitMinutes ?? estimatedStayMinutes(spots[i]);
    if (i == 0 && dayOrigin != null) {
      total += _travelMinutesFromOrigin(
            origin: dayOrigin,
            originPlace: dayOriginPlace,
            to: spots[i],
            mode: transportMode,
          ) +
          kArrivalBufferMinutes;
    } else if (i > 0) {
      final estimate = buildRouteEstimate(
        orderedStops: [spots[i - 1], spots[i]],
        mode: transportMode,
        tourists: travelers,
      );
      final leg = estimate.legs.isEmpty ? null : estimate.legs.first;
      total += _travelMinutesForPair(
            from: spots[i - 1],
            to: spots[i],
            mode: transportMode,
            leg: leg,
          ) +
          kArrivalBufferMinutes;
    }
  }
  // Final journey to the selected ending point (must arrive by day end).
  if (dayDestination != null) {
    final last = spots.last;
    total += _travelMinutesBetweenPoints(
      fromLat: last.latitude,
      fromLng: last.longitude,
      fromPlace: last.location,
      to: dayDestination,
      toPlace: dayDestinationPlace,
      mode: transportMode,
    );
  }
  // Mirror [buildDayTimeline] lunch insertion for packing fit checks so a day
  // that looks full on the timeline is not under-counted during Suggest.
  if (spots.length >= 2) {
    total += kLunchBreakMinutes;
  }
  return total;
}

int _softTravelMinutesFallback({
  required double? fromLat,
  required double? fromLng,
  required double? toLat,
  required double? toLng,
  required String mode,
}) {
  if (fromLat == null ||
      fromLng == null ||
      toLat == null ||
      toLng == null) {
    final key = mode.trim().toLowerCase();
    if (key.contains('public')) return 25;
    if (key.contains('motor')) return 12;
    return 15;
  }
  final km = haversineDistanceKm(fromLat, fromLng, toLat, toLng) * 1.25;
  return travelMinutesForKm(km, mode);
}

int _travelMinutesBetweenPoints({
  required double? fromLat,
  required double? fromLng,
  String? fromPlace,
  required LatLng to,
  String? toPlace,
  required String mode,
}) {
  if (fromLat == null || fromLng == null) {
    return _softTravelMinutesFallback(
      fromLat: null,
      fromLng: null,
      toLat: to.latitude,
      toLng: to.longitude,
      mode: mode,
    );
  }
  final cached = RoadTravelService.instance.cachedBetweenPoints(
    LatLng(fromLat, fromLng),
    to,
    mode: mode,
  );
  if (cached != null && cached.isResolved && cached.durationMinutes > 0) {
    return cached.durationMinutes;
  }
  return _softTravelMinutesFallback(
    fromLat: fromLat,
    fromLng: fromLng,
    toLat: to.latitude,
    toLng: to.longitude,
    mode: mode,
  );
}

int _travelMinutesForPair({
  required TouristSpot from,
  required TouristSpot to,
  required String mode,
  required TouristLegEstimate? leg,
}) {
  if (leg != null && leg.fromRouting && !leg.unreachable && leg.travelMinutes > 0) {
    return leg.travelMinutes;
  }
  final cached = RoadTravelService.instance.cachedBetweenSpots(
    fromLat: from.latitude,
    fromLng: from.longitude,
    toLat: to.latitude,
    toLng: to.longitude,
    mode: mode,
  );
  if (cached != null && cached.isResolved && cached.durationMinutes > 0) {
    return cached.durationMinutes;
  }
  // Pending / unreachable: mode-aware soft estimate from coordinates.
  return _softTravelMinutesFallback(
    fromLat: from.latitude,
    fromLng: from.longitude,
    toLat: to.latitude,
    toLng: to.longitude,
    mode: mode,
  );
}

int _travelMinutesFromOrigin({
  required LatLng origin,
  String? originPlace,
  required TouristSpot to,
  required String mode,
}) {
  final lat = to.latitude;
  final lng = to.longitude;
  if (lat == null || lng == null) {
    return _softTravelMinutesFallback(
      fromLat: origin.latitude,
      fromLng: origin.longitude,
      toLat: null,
      toLng: null,
      mode: mode,
    );
  }
  final cached = RoadTravelService.instance.cachedBetweenPoints(
    origin,
    LatLng(lat, lng),
    mode: mode,
  );
  if (cached != null && cached.isResolved && cached.durationMinutes > 0) {
    return cached.durationMinutes;
  }
  return _softTravelMinutesFallback(
    fromLat: origin.latitude,
    fromLng: origin.longitude,
    toLat: lat,
    toLng: lng,
    mode: mode,
  );
}

TouristLegEstimate? _legFromOrigin({
  required LatLng origin,
  required String originLabel,
  required String originPlace,
  required TouristSpot to,
  required String mode,
  required int travelers,
  required int travelMinutes,
}) {
  final lat = to.latitude;
  final lng = to.longitude;
  if (lat == null || lng == null) return null;
  final cached = RoadTravelService.instance.cachedBetweenPoints(
    origin,
    LatLng(lat, lng),
    mode: mode,
  );
  final from = TouristSpot(
    name: originLabel,
    priceRange: '',
    imagePath: '',
    location: originPlace.isEmpty ? originLabel : originPlace,
    rating: 0,
    description: '',
    type: 'spot',
    latitude: origin.latitude,
    longitude: origin.longitude,
  );
  if (cached == null) {
    return TouristLegEstimate(
      from: from,
      to: to,
      distanceKm: 0,
      travelMinutes: travelMinutes,
      transportFeePhp: 0,
      mode: mode,
      pending: true,
      routeHint: 'Calculating road distance…',
    );
  }
  if (cached.unreachable || !cached.fromRouting) {
    return TouristLegEstimate(
      from: from,
      to: to,
      distanceKm: 0,
      travelMinutes: travelMinutes,
      transportFeePhp: 0,
      mode: mode,
      unreachable: true,
      routeHint: cached.error ?? 'No accessible road route.',
    );
  }
  return TouristLegEstimate(
    from: from,
    to: to,
    distanceKm: cached.distanceKm,
    travelMinutes: cached.durationMinutes,
    transportFeePhp: privateTransportCostPhp(
      cached.distanceKm,
      mode,
      tourists: travelers,
    ),
    mode: mode,
    fromRouting: true,
    polyline: cached.polyline,
    routeHint: 'Road distance from routing (not live traffic).',
  );
}
