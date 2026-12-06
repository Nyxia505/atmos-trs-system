import 'package:atmos_trs_system/services/spot_category_service.dart';
import 'package:atmos_trs_system/utils/checkin_time.dart';
import 'package:atmos_trs_system/utils/checkin_visitor_count.dart';
import 'package:atmos_trs_system/utils/checkin_visitor_expansion.dart';

/// Visitor analytics from QR check-ins, including origin male/female counts.
class VisitAnalyticsSnapshot {
  const VisitAnalyticsSnapshot({
    required this.dailyAverage,
    required this.peakHour,
    required this.topOrigin,
    required this.male,
    required this.female,
    required this.otherGender,
    required this.local,
    required this.foreign,
    required this.ageSeries,
    required this.categories,
    required this.municipalities,
    required this.spots,
    required this.arrivals,
    this.arrivalLabels = const [],
    this.arrivalTooltips = const [],
    this.unparsedCheckIns = 0,
    this.arrivalPeriodLabel = '',
  });

  /// Party-headcount visitors in [arrivals] (same metric as Governor arrivals).
  int get periodVisitorCount =>
      arrivals.fold<int>(0, (sum, value) => sum + value.round());

  final int dailyAverage;
  final String peakHour;
  final String topOrigin;
  final int male;
  final int female;
  final int otherGender;
  final int local;
  final int foreign;
  final List<({String label, int male, int female, int others})> ageSeries;
  final List<({String name, int count})> categories;
  final List<({String name, int count})> municipalities;
  final List<({String name, int count})> spots;
  final List<double> arrivals;
  final List<String> arrivalLabels;
  final List<String> arrivalTooltips;
  final int unparsedCheckIns;
  final String arrivalPeriodLabel;

  static const ageLabels = [
    '0-17',
    '18-24',
    '25-34',
    '35-44',
    '45-54',
    '55+',
  ];

  /// Shown only when someone has a sex but no birth date, so this chart
  /// still adds up to the Gender total.
  static const noAgeLabel = 'No age';

  factory VisitAnalyticsSnapshot.build({
    required List<Map<String, dynamic>> checkIns,
    List<Map<String, dynamic>> tourists = const [],
    String range = 'This Month',
    DateTime? now,
    DateTime? Function(Map<String, dynamic> checkIn)? parseTime,
    Map<String, String> categoryBySpotId = const {},
    Map<String, String> categoryBySpotName = const {},
    Map<String, String> categoryNamesByKey = const {},
    Map<String, String> spotNameById = const {},
  }) {
    final clock = now ?? DateTime.now();
    final readTime = parseTime ?? parseCheckInTimestamp;
    final profiles = _profilesByUid(tourists);
    // Seed rows from a prior UTC/Manila month still count in This Month charts.
    final scopedCheckIns =
        remapSeedCheckInsForCurrentManilaMonth(checkIns, clock);

    var male = 0;
    var female = 0;
    var otherGender = 0;
    var local = 0;
    var foreign = 0;
    final ages = <String, ({int male, int female, int others})>{
      for (final label in ageLabels) label: (male: 0, female: 0, others: 0),
    };
    var noAge = (male: 0, female: 0, others: 0);
    final origins = <String, int>{};
    final categories = <String, int>{};
    final municipalities = <String, int>{};
    final spots = <String, int>{};
    final hours = <int, int>{};
    final days = <DateTime>{};
    var visitors = 0;

    for (final raw in scopedCheckIns) {
      final checkIn = _withProfile(raw, profiles);
      final units = expandCheckInVisitors(checkIn);
      final weight = units.isEmpty ? checkInVisitorCount(checkIn) : units.length;
      final when = readTime(checkIn);
      if (!_inSelectedRange(when, range, clock)) continue;

      visitors += weight;
      if (when != null) {
        final wall = manilaWallClock(when);
        days.add(DateTime(wall.year, wall.month, wall.day));
        hours[wall.hour] = (hours[wall.hour] ?? 0) + weight;
      }

      final category = _categoryOf(
        checkIn,
        categoryBySpotId: categoryBySpotId,
        categoryBySpotName: categoryBySpotName,
        categoryNamesByKey: categoryNamesByKey,
        knownNames: categories.keys,
      );
      final visits = checkInVisitorCount(checkIn);
      if (category != null && visits > 0) {
        categories[category] = (categories[category] ?? 0) + visits;
      }
      final municipality = _municipalityOf(checkIn);
      if (municipality.isNotEmpty) {
        municipalities[municipality] =
            (municipalities[municipality] ?? 0) + weight;
      }
      final spot = _spotOf(checkIn, spotNameById: spotNameById);
      if (spot.isNotEmpty) {
        spots[spot] = (spots[spot] ?? 0) + weight;
      }

      for (final unit in units) {
        final sex = _sexLabel(unit.sex);
        if (sex == 'Male') {
          male++;
        } else if (sex == 'Female') {
          female++;
        } else if (sex == 'Others') {
          otherGender++;
        }

        if (visitorHasResidencyInfo(unit.profile)) {
          if (isDomesticVisitorProfile(unit.profile)) {
            local++;
          } else {
            foreign++;
          }
        }

        final origin = _originLabel(unit);
        if (origin != null) {
          origins[origin] = (origins[origin] ?? 0) + 1;
        }

        final ageAsOf = when != null ? manilaWallClock(when) : manilaNow(clock);
        final age = _ageYears(_profileForAge(unit, profiles), ageAsOf);
        final bucket = _ageBucket(age);
        // A known age still counts when sex was not recorded. Dropping it left
        // the age chart empty while arrivals and gender (from other people) showed.
        // A known sex with no birth date stays on its own row so Male + Female
        // here equal the Gender card.
        if (bucket == null) {
          if (sex == 'Male') {
            noAge = (male: noAge.male + 1, female: noAge.female, others: 0);
          } else if (sex == 'Female') {
            noAge = (male: noAge.male, female: noAge.female + 1, others: 0);
          }
          continue;
        }
        final current = ages[bucket]!;
        if (sex == 'Male') {
          ages[bucket] = (
            male: current.male + 1,
            female: current.female,
            others: current.others,
          );
        } else if (sex == 'Female') {
          ages[bucket] = (
            male: current.male,
            female: current.female + 1,
            others: current.others,
          );
        } else {
          ages[bucket] = (
            male: current.male,
            female: current.female,
            others: current.others + 1,
          );
        }
      }
    }

    final span = _daySpan(days);
    final trend = buildArrivalTrend(scopedCheckIns, readTime, range, clock);
    return VisitAnalyticsSnapshot(
      dailyAverage: span == 0 ? 0 : (visitors / span).round(),
      peakHour: _peakHour(hours),
      topOrigin: _topKey(origins),
      male: male,
      female: female,
      otherGender: otherGender,
      local: local,
      foreign: foreign,
      ageSeries: [
        for (final label in ageLabels)
          (
            label: label,
            male: ages[label]!.male,
            female: ages[label]!.female,
            others: ages[label]!.others,
          ),
        if (noAge.male + noAge.female > 0)
          (
            label: noAgeLabel,
            male: noAge.male,
            female: noAge.female,
            others: 0,
          ),
      ],
      categories: _ranked(categories),
      municipalities: _ranked(municipalities, 8),
      spots: _ranked(spots, 8),
      arrivals: trend.values,
      arrivalLabels: trend.labels,
      arrivalTooltips: trend.tooltips,
      unparsedCheckIns: trend.unparsed,
      arrivalPeriodLabel: trend.periodLabel,
    );
  }
}

Map<String, Map<String, dynamic>> _profilesByUid(
  List<Map<String, dynamic>> tourists,
) {
  final out = <String, Map<String, dynamic>>{};
    for (final tourist in tourists) {
      for (final key in ['id', 'uid', 'userId', 'user_id', 'firebaseUid']) {
        final id = tourist[key]?.toString().trim() ?? '';
        if (id.isNotEmpty) out[id] = tourist;
      }
    }
  return out;
}

Map<String, dynamic> _withProfile(
  Map<String, dynamic> checkIn,
  Map<String, Map<String, dynamic>> profiles,
) {
  if (checkIn['touristProfile'] is Map) return checkIn;
  final uid = checkInScannerUid(checkIn);
  final profile = uid == null ? null : profiles[uid];
  if (profile == null) return checkIn;
  return {...checkIn, 'touristProfile': profile};
}

Map<String, dynamic>? _profileForAge(
  CheckInVisitorUnit unit,
  Map<String, Map<String, dynamic>> profiles,
) {
  Map<String, dynamic>? usable(Map<String, dynamic>? profile) {
    if (profile == null || _ageYears(profile, DateTime.now()) == null) return null;
    return profile;
  }

  final uid = unit.uid;
  if (uid != null) {
    final fromDirectory = usable(profiles[uid]);
    if (fromDirectory != null) return fromDirectory;
  }
  // Directory row can exist without a readable birth date. The check-in
  // snapshot (`touristDateOfBirth`) is the same person.
  if (!unit.isProxy) return usable(unit.profile);
  return null;
}

String? _sexLabel(String raw) {
  final sex = raw.trim().toLowerCase();
  if (sex.isEmpty) return null;
  if (sex.startsWith('f')) return 'Female';
  if (sex == 'm' || sex.startsWith('male')) return 'Male';
  return 'Others';
}

String? _ageBucket(int? age) {
  if (age == null || age < 0 || age > 120) return null;
  if (age < 18) return '0-17';
  if (age <= 24) return '18-24';
  if (age <= 34) return '25-34';
  if (age <= 44) return '35-44';
  if (age <= 54) return '45-54';
  return '55+';
}

int? _ageYears(Map<String, dynamic>? profile, DateTime now) {
  if (profile == null) return null;
  final stored = profile['age'];
  if (stored is int && stored >= 0 && stored <= 120) return stored;
  if (stored is num) {
    final age = stored.round();
    if (age >= 0 && age <= 120) return age;
  }
  final birth = _parseBirthDate(
    profile['dateOfBirth'] ?? profile['birthDate'] ?? profile['dob'] ?? profile['birthday'],
  );
  if (birth == null) return null;
  var age = now.year - birth.year;
  if (now.month < birth.month ||
      (now.month == birth.month && now.day < birth.day)) {
    age--;
  }
  if (age < 0 || age > 120) return null;
  return age;
}

/// Firestore may store a birth date as text, a [DateTime], or a Timestamp.
DateTime? _parseBirthDate(Object? raw) {
  if (raw == null) return null;
  if (raw is DateTime) return raw;
  try {
    final dynamic value = raw;
    final dated = value.toDate();
    if (dated is DateTime) return dated;
  } catch (_) {}
  final text = raw.toString().trim();
  if (text.isEmpty) return null;
  final parsed = DateTime.tryParse(text);
  if (parsed != null) return parsed;
  final parts = RegExp(r'^(\d{1,2})[/-](\d{1,2})[/-](\d{4})$').firstMatch(text);
  if (parts == null) return null;
  final a = int.parse(parts.group(1)!);
  final b = int.parse(parts.group(2)!);
  final year = int.parse(parts.group(3)!);
  if (a > 12) return DateTime(year, b, a);
  if (b > 12) return DateTime(year, a, b);
  return DateTime(year, a, b);
}

String? _originLabel(CheckInVisitorUnit unit) {
  if (unit.residenceUnknown) return null;
  final city = unit.profile['city']?.toString().trim() ?? '';
  if (city.isNotEmpty) return city;
  if (!isDomesticVisitorProfile(unit.profile)) {
    final country = unit.profile['country']?.toString().trim() ?? '';
    if (country.isNotEmpty && !country.toLowerCase().contains('unspecified')) {
      return country;
    }
  }
  final province = unit.profile['province']?.toString().trim() ?? '';
  if (province.isNotEmpty) return province;
  return null;
}

const _unclassifiedCategory = {
  'other',
  'spot',
  'uncategorized',
  'unclassified',
  'n/a',
  'na',
  'none',
  'null',
  'all',
};

bool _inSelectedRange(DateTime? when, String range, DateTime now) {
  if (when == null) return false;
  return manilaRangeForFilter(range, now).containsInstant(when);
}

String? _usableCategory(String? raw, Map<String, String> categoryNamesByKey) {
  final value = raw?.trim() ?? '';
  if (value.isEmpty) return null;
  final mapped = categoryNamesByKey[value] ??
      categoryNamesByKey[value.toLowerCase()] ??
      categoryNamesByKey[SpotCategoryNames.keyOf(value)];
  final label = (mapped ?? value).trim().replaceAll(RegExp(r'\s+'), ' ');
  if (label.isEmpty || _unclassifiedCategory.contains(label.toLowerCase())) {
    return null;
  }
  return label;
}

/// Spot category for a check-in, or null when the spot has none.
/// Unclassified visits are left off the chart instead of a fake "Other" slice.
String? _categoryOf(
  Map<String, dynamic> checkIn, {
  Map<String, String> categoryBySpotId = const {},
  Map<String, String> categoryBySpotName = const {},
  Map<String, String> categoryNamesByKey = const {},
  Iterable<String> knownNames = const [],
}) {
  String? pick(String? raw) {
    final usable = _usableCategory(raw, categoryNamesByKey);
    if (usable == null) return null;
    return SpotCategoryNames.canonicalMatch(usable, [
          ...SpotCategoryService.builtIn,
          ...knownNames,
        ]) ??
        usable;
  }

  for (final key in [
    'spotCategory',
    'category',
    'categoryName',
    'category_name',
    'spot_category',
  ]) {
    final named = pick(checkIn[key]?.toString());
    if (named != null) return named;
  }

  final categoryId = checkIn['categoryId']?.toString().trim() ??
      checkIn['category_id']?.toString().trim() ??
      '';
  final fromCategoryId = pick(categoryId);
  if (fromCategoryId != null) return fromCategoryId;

  for (final key in ['spotId', 'spot_id', 'touristSpotId', 'location_id']) {
    final id = checkIn[key]?.toString().trim() ?? '';
    if (id.isEmpty) continue;
    final fromSpot = pick(categoryBySpotId[id]);
    if (fromSpot != null) return fromSpot;
  }

  for (final key in ['spot_name', 'spotName', 'location', 'name']) {
    final name = checkIn[key]?.toString().trim().toLowerCase() ?? '';
    if (name.isEmpty) continue;
    final fromName = pick(categoryBySpotName[name]);
    if (fromName != null) return fromName;
  }

  return null;
}

String _municipalityOf(Map<String, dynamic> checkIn) {
  final name = checkIn['municipality']?.toString().trim() ?? '';
  if (name.isNotEmpty) return name;
  return checkIn['municipalityId']?.toString().trim() ?? '';
}

String _spotOf(
  Map<String, dynamic> checkIn, {
  Map<String, String> spotNameById = const {},
}) {
  for (final key in [
    'spot_name',
    'spotName',
    'location',
    'name',
    'touristSpotName',
  ]) {
    final value = checkIn[key]?.toString().trim() ?? '';
    if (value.isNotEmpty) return value;
  }
  for (final key in ['spotId', 'spot_id', 'touristSpotId', 'location_id']) {
    final id = checkIn[key]?.toString().trim() ?? '';
    if (id.isEmpty) continue;
    final named = spotNameById[id]?.trim() ?? '';
    if (named.isNotEmpty) return named;
    return id;
  }
  return '';
}

int _daySpan(Set<DateTime> days) {
  if (days.isEmpty) return 0;
  final sorted = days.toList()..sort();
  return sorted.last.difference(sorted.first).inDays + 1;
}

String _peakHour(Map<int, int> hours) {
  if (hours.isEmpty) return '—';
  final top = hours.entries.reduce((a, b) => a.value >= b.value ? a : b);
  final start = top.key;
  final end = (start + 1) % 24;
  String clock(int hour) {
    if (hour == 0) return '12';
    if (hour > 12) return '${hour - 12}';
    return '$hour';
  }

  final suffix = end < 12 || end == 0 ? 'AM' : 'PM';
  return '${clock(start)}-${clock(end)} $suffix';
}

String _topKey(Map<String, int> counts) {
  if (counts.isEmpty) return '—';
  return counts.entries.reduce((a, b) => a.value >= b.value ? a : b).key;
}

List<({String name, int count})> _ranked(Map<String, int> counts, [int? limit]) {
  final rows = counts.entries.where((e) => e.value > 0).toList()
    ..sort((a, b) => b.value.compareTo(a.value));
  final taken = limit == null ? rows : rows.take(limit);
  return [
    for (final row in taken) (name: row.key, count: row.value),
  ];
}

class ArrivalTrend {
  const ArrivalTrend({
    required this.values,
    required this.labels,
    required this.tooltips,
    this.unparsed = 0,
    this.periodLabel = '',
  });

  final List<double> values;
  final List<String> labels;
  final List<String> tooltips;
  final int unparsed;
  final String periodLabel;
}

const _monthShort = [
  'Jan',
  'Feb',
  'Mar',
  'Apr',
  'May',
  'Jun',
  'Jul',
  'Aug',
  'Sep',
  'Oct',
  'Nov',
  'Dec',
];

ArrivalTrend buildArrivalTrend(
  List<Map<String, dynamic>> checkIns,
  DateTime? Function(Map<String, dynamic>) readTime,
  String range,
  DateTime now,
) {
  var unparsed = 0;
  final period = manilaRangeForFilter(range, now);

  if (range == 'This Year') {
    final counts = List<double>.filled(12, 0);
    final labels = List<String>.filled(12, '');
    final tooltips = List<String>.filled(12, '');
    for (var i = 0; i < 12; i++) {
      final month =
          DateTime(period.startDate.year, period.startDate.month + i, 1);
      labels[i] = _monthShort[month.month - 1];
      tooltips[i] = '${_monthShort[month.month - 1]} ${month.year}';
    }
    for (final checkIn in checkIns) {
      final when = readTime(checkIn);
      if (when == null) {
        unparsed++;
        continue;
      }
      if (!period.containsInstant(when)) continue;
      final visit = manilaCalendarDate(when);
      final diff = (period.endDateInclusive.year - visit.year) * 12 +
          (period.endDateInclusive.month - visit.month);
      if (diff >= 0 && diff < 12) {
        counts[11 - diff] += checkInVisitorCount(checkIn);
      }
    }
    return ArrivalTrend(
      values: counts,
      labels: labels,
      tooltips: tooltips,
      unparsed: unparsed,
      periodLabel: period.label,
    );
  }

  if (range == 'This Month') {
    final daysInMonth = period.endDateInclusive.day;
    final counts = List<double>.filled(daysInMonth, 0);
    final labels = <String>[
      for (var d = 1; d <= daysInMonth; d++) '$d',
    ];
    final tooltips = <String>[
      for (var d = 1; d <= daysInMonth; d++)
        '$d ${_monthShort[period.startDate.month - 1]} ${period.startDate.year}',
    ];
    for (final checkIn in checkIns) {
      final when = readTime(checkIn);
      if (when == null) {
        unparsed++;
        continue;
      }
      if (!period.containsInstant(when)) continue;
      final visit = manilaCalendarDate(when);
      final index = visit.day - 1;
      if (index >= 0 && index < counts.length) {
        counts[index] += checkInVisitorCount(checkIn);
      }
    }
    return ArrivalTrend(
      values: counts,
      labels: labels,
      tooltips: tooltips,
      unparsed: unparsed,
      periodLabel: period.label,
    );
  }

  final dayCount =
      period.endDateInclusive.difference(period.startDate).inDays + 1;
  final counts = List<double>.filled(dayCount, 0);
  final labels = List<String>.filled(dayCount, '');
  final tooltips = List<String>.filled(dayCount, '');
  for (var i = 0; i < dayCount; i++) {
    final day = period.startDate.add(Duration(days: i));
    labels[i] = '${day.day} ${_monthShort[day.month - 1]}';
    tooltips[i] = manilaDayLabel(day);
  }
  for (final checkIn in checkIns) {
    final when = readTime(checkIn);
    if (when == null) {
      unparsed++;
      continue;
    }
    if (!period.containsInstant(when)) continue;
    final visit = manilaCalendarDate(when);
    final index = visit.difference(period.startDate).inDays;
    if (index >= 0 && index < counts.length) {
      counts[index] += checkInVisitorCount(checkIn);
    }
  }
  return ArrivalTrend(
    values: counts,
    labels: labels,
    tooltips: tooltips,
    unparsed: unparsed,
    periodLabel: period.label,
  );
}
