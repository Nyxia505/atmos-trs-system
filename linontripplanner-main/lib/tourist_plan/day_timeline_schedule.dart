import '../data.dart';
import '../services/road_travel_service.dart';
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

/// Soft opening window (minutes from midnight) when hours are known or inferred.
({int open, int close})? estimatedOpeningWindow(TouristSpot spot) {
  final parsed = _parseHoursFromText(
    '${spot.description} ${spot.category} ${spot.name}',
  );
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
      return (open: 8 * 60, close: 18 * 60);
  }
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

/// Soft day window end (default 6:00 PM sightseeing).
const int kDefaultDayEndMinutes = 18 * 60;

/// Lunch break length when the day crosses midday.
const int kLunchBreakMinutes = 45;

/// Build a realistic day timeline: travel legs, visits (arrival→departure),
/// meal breaks, and soft opening-hour waits.
List<DayTimelineBlock> buildDayTimeline({
  required List<TouristSpot> spots,
  required String transportMode,
  required int dayStartMinutes,
  required List<int?> startOverrides,
  int dayEndMinutes = kDefaultDayEndMinutes,
  int travelers = 1,
}) {
  if (spots.isEmpty) return const [];

  final blocks = <DayTimelineBlock>[];
  var cursor = dayStartMinutes;
  var lunchInserted = false;

  for (var i = 0; i < spots.length; i++) {
    final spot = spots[i];

    // Travel from previous stop — road-routing minutes when cached.
    if (i > 0) {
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
      final buffer = 10;
      final travelStart = cursor;
      final travelEnd = travelStart + travel + buffer;
      final distBit = leg == null
          ? ''
          : (leg.pending
              ? ' · routing…'
              : (leg.unreachable ? ' · no road route' : ' · ${leg.distanceLabel}'));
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

    // Lunch before this visit if we crossed noon and have not broken yet.
    if (!lunchInserted && cursor >= 11 * 60 + 30 && cursor <= 14 * 60) {
      final lunchEnd = cursor + kLunchBreakMinutes;
      blocks.add(
        DayTimelineBlock(
          kind: DayTimelineKind.mealBreak,
          startMinutes: cursor,
          endMinutes: lunchEnd,
          label: 'Meal break · ${formatHoursMinutes(kLunchBreakMinutes)}',
        ),
      );
      cursor = lunchEnd;
      lunchInserted = true;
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

    var stay = estimatedStayMinutes(spot);
    // Only trim for closing when we are already inside the open window.
    if (hours != null &&
        arrive >= hours.open &&
        arrive < hours.close &&
        arrive + stay > hours.close) {
      stay = (hours.close - arrive).clamp(30, stay);
    }

    // Keep the day realistic — trim stay if past soft day end.
    if (arrive + stay > dayEndMinutes && override == null) {
      stay = (dayEndMinutes - arrive).clamp(30, stay);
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

  // Late lunch if never inserted and day ran past noon.
  if (!lunchInserted &&
      blocks.isNotEmpty &&
      blocks.last.endMinutes >= 12 * 60 + 30) {
    // Inserted after the fact only as a note block at end — skip to avoid
    // shifting override-based schedules. Mid-day insertion covers most cases.
  }

  return blocks;
}

/// Visit start minutes derived from [buildDayTimeline] (for list UIs).
List<int> visitStartMinutesFromTimeline(List<DayTimelineBlock> blocks) {
  return [
    for (final b in blocks)
      if (b.kind == DayTimelineKind.visit) b.startMinutes,
  ];
}

/// Estimated total active minutes for packing a day (stay + travel + buffers).
int estimatePackedDayMinutes({
  required List<TouristSpot> spots,
  required String transportMode,
  int travelers = 1,
}) {
  if (spots.isEmpty) return 0;
  var total = 0;
  for (var i = 0; i < spots.length; i++) {
    total += estimatedStayMinutes(spots[i]);
    if (i > 0) {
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
          10;
    }
  }
  // One meal break allowance when 2+ spots.
  if (spots.length >= 2) total += kLunchBreakMinutes;
  return total;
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
  // Pending / unreachable: soft buffer so packing does not invent road times.
  return 20;
}
