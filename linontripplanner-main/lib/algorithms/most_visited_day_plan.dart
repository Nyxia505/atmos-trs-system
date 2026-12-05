/// One candidate for the most-visited day planner.
class MostVisitedStop<T> {
  final T spot;
  final int visitors;
  final int routeIndex;

  const MostVisitedStop({
    required this.spot,
    required this.visitors,
    required this.routeIndex,
  });
}

/// Picks the spots most people visited, one town at a time along the route,
/// then packs them into days that fit a clock.
///
/// Towns are taken in route order. Each pass gives every town its next most
/// visited spot before any town gets another, so the plan is not only the
/// starting municipality. A day ends at [dayEndMinutes] or [maxSpotsPerDay].
List<List<T>> planMostVisitedDays<T>({
  required List<MostVisitedStop<T>> stops,
  required int tripDays,
  required int dayStartMinutes,
  required int dayEndMinutes,
  required int maxSpotsPerDay,
  required int Function(T? from, T to) travelMinutes,
  required int Function(T spot) stayMinutes,
  int bufferMinutes = 15,
}) {
  final daysN = tripDays < 1 ? 1 : tripDays;
  final days = List.generate(daysN, (_) => <T>[]);
  if (stops.isEmpty) return days;

  final cap = maxSpotsPerDay < 1 ? 1 : maxSpotsPerDay;
  final byTown = <int, List<MostVisitedStop<T>>>{};
  for (final stop in stops) {
    byTown.putIfAbsent(stop.routeIndex, () => []).add(stop);
  }
  for (final list in byTown.values) {
    list.sort((a, b) => b.visitors.compareTo(a.visitors));
  }
  final townOrder = byTown.keys.toList()..sort();

  final picked = <MostVisitedStop<T>>[];
  final wanted = daysN * cap;
  var pass = 0;
  while (picked.length < wanted) {
    var added = false;
    for (final town in townOrder) {
      final list = byTown[town]!;
      if (pass >= list.length) continue;
      picked.add(list[pass]);
      added = true;
      if (picked.length >= wanted) break;
    }
    if (!added) break;
    pass++;
  }
  picked.sort((a, b) {
    final route = a.routeIndex.compareTo(b.routeIndex);
    if (route != 0) return route;
    return b.visitors.compareTo(a.visitors);
  });

  var day = 0;
  T? prev;
  var cursor = dayStartMinutes;
  for (final stop in picked) {
    if (day >= daysN) break;
    final stay = stayMinutes(stop.spot);
    if (days[day].isNotEmpty) {
      final travel = travelMinutes(prev, stop.spot);
      final leave = cursor + travel + stay;
      final overTime = leave > dayEndMinutes;
      final overCount = days[day].length >= cap;
      if (overTime || overCount) {
        day++;
        if (day >= daysN) break;
        cursor = dayStartMinutes;
      }
    }
    final travel = days[day].isEmpty ? 0 : travelMinutes(prev, stop.spot);
    days[day].add(stop.spot);
    prev = stop.spot;
    cursor = cursor + travel + stay + bufferMinutes;
  }
  return days;
}

/// Drops the lowest-value stops until [totalCost] fits [budget].
///
/// Stops for which [protect] is true stay (the start-side and end-side
/// anchors) unless they are the only thing left that still overflows.
List<List<T>> fitDaysToBudget<T>({
  required List<List<T>> days,
  required int budget,
  required int Function(List<List<T>> days) totalCost,
  required int Function(T spot) value,
  required bool Function(T spot) protect,
}) {
  final copy = <List<T>>[
    for (final day in days) List<T>.from(day),
  ];
  bool removeLowest(bool Function(T spot) canRemove) {
    var worstValue = 1 << 30;
    int? dayIndex;
    int? spotIndex;
    for (var d = 0; d < copy.length; d++) {
      for (var i = 0; i < copy[d].length; i++) {
        final spot = copy[d][i];
        if (!canRemove(spot)) continue;
        final v = value(spot);
        if (dayIndex == null || v < worstValue) {
          worstValue = v;
          dayIndex = d;
          spotIndex = i;
        }
      }
    }
    if (dayIndex == null || spotIndex == null) return false;
    copy[dayIndex].removeAt(spotIndex);
    return true;
  }

  while (totalCost(copy) > budget) {
    final removed = removeLowest((spot) => !protect(spot));
    if (removed) continue;
    final spotsLeft = copy.fold<int>(0, (sum, day) => sum + day.length);
    if (spotsLeft <= 1) break;
    if (!removeLowest((_) => true)) break;
  }
  return copy;
}
