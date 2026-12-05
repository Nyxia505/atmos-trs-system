import 'package:flutter_test/flutter_test.dart';
import 'package:trip_plan/algorithms/most_visited_day_plan.dart';

MostVisitedStop<String> _stop(String name, int town, int visits) {
  return MostVisitedStop(spot: name, visitors: visits, routeIndex: town);
}

void main() {
  test('most visited plan includes later towns, not only the start', () {
    final days = planMostVisitedDays<String>(
      stops: [
        _stop('Oroquieta Plaza', 0, 400),
        _stop('Oroquieta Boulevard', 0, 350),
        _stop('Oroquieta Cathedral', 0, 300),
        _stop('Oroquieta Falls', 0, 280),
        _stop('Ozamiz Fort', 1, 40),
        _stop('Tangub Beach', 2, 12),
      ],
      tripDays: 1,
      dayStartMinutes: 8 * 60,
      dayEndMinutes: 18 * 60,
      maxSpotsPerDay: 4,
      travelMinutes: (_, __) => 20,
      stayMinutes: (_) => 60,
    );

    final day = days.single;
    expect(day, contains('Ozamiz Fort'));
    expect(day, contains('Tangub Beach'));
    expect(day, isNot(contains('Oroquieta Falls')));
    expect(day.first, 'Oroquieta Plaza');
  });

  test('a day stops when the next stop would pass 6:00 PM', () {
    final days = planMostVisitedDays<String>(
      stops: [
        _stop('First', 0, 10),
        _stop('Second', 1, 9),
        _stop('Third', 2, 8),
      ],
      tripDays: 2,
      dayStartMinutes: 8 * 60,
      dayEndMinutes: 10 * 60,
      maxSpotsPerDay: 4,
      travelMinutes: (_, __) => 0,
      stayMinutes: (_) => 90,
      bufferMinutes: 15,
    );

    expect(days[0], ['First']);
    expect(days[1], ['Second']);
  });

  test('budget fit drops the low-value stop and keeps start and end', () {
    final fitted = fitDaysToBudget<String>(
      days: [
        ['Start', 'Detour'],
        ['End'],
      ],
      budget: 300,
      totalCost: (days) {
        const cost = {'Start': 100, 'Detour': 400, 'End': 100};
        var sum = 0;
        for (final day in days) {
          for (final spot in day) {
            sum += cost[spot] ?? 0;
          }
        }
        return sum;
      },
      value: (spot) => spot == 'Detour' ? 1 : 20,
      protect: (spot) => spot == 'Start' || spot == 'End',
    );

    expect(fitted[0], ['Start']);
    expect(fitted[1], ['End']);
  });
}
