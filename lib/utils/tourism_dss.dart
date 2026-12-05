import 'package:atmos_trs_system/utils/checkin_time.dart';
import 'package:atmos_trs_system/utils/checkin_visitor_count.dart';
import 'package:atmos_trs_system/utils/checkin_visitor_expansion.dart';
import 'package:atmos_trs_system/utils/visit_analytics.dart';

/// How much of the current-period QR sample to trust.
enum TourismDssLevel { locked, soft, full }

enum TourismDssTone { positive, info, warning, action }

/// One recommendation. Hotel-register notes say so in the text.
class TourismDssHint {
  const TourismDssHint(
    this.title,
    this.detail, {
    this.tone = TourismDssTone.info,
  });

  final String title;
  final String detail;
  final TourismDssTone tone;
}

enum TourismDssHotelStatus { submitted, draft, missing }

/// One lodging establishment for the closed month, already classified.
class TourismDssHotel {
  const TourismDssHotel({
    required this.name,
    required this.municipality,
    required this.status,
    this.occupancyRate,
    this.rooms = 0,
  });

  final String name;
  final String municipality;
  final TourismDssHotelStatus status;

  /// 0..1 from the DAE header. Null when rooms are unknown.
  final double? occupancyRate;
  final int rooms;
}

class TourismDssAssessment {
  const TourismDssAssessment({
    required this.level,
    required this.visitors,
    required this.periodLabel,
    required this.lodgingPeriodLabel,
    required this.hints,
  });

  final TourismDssLevel level;
  final int visitors;
  final String periodLabel;
  final String lodgingPeriodLabel;
  final List<TourismDssHint> hints;
}

/// Rule-based recommendations for LGU, OPTACA, and the Governor.
///
/// Attraction visits come from QR check-ins (same window as
/// [VisitAnalyticsSnapshot]). Hotel notes use the closed month's DAE
/// register and are worded as hotel-register facts.
abstract final class TourismDssBuilder {
  static const softVisitors = 15;
  static const fullVisitors = 60;

  static TourismDssAssessment build({
    required List<Map<String, dynamic>> checkIns,
    List<Map<String, dynamic>> tourists = const [],
    String range = 'This Month',
    DateTime? now,
    DateTime? Function(Map<String, dynamic> checkIn)? parseTime,
    bool rankSpots = false,
    List<TourismDssHotel> hotels = const [],
    bool lodgingReady = false,
    String lodgingPeriodLabel = '',
  }) {
    final clock = now ?? DateTime.now();
    final readTime = parseTime ?? parseCheckInTimestamp;
    final snapshot = VisitAnalyticsSnapshot.build(
      checkIns: checkIns,
      tourists: tourists,
      range: range,
      now: clock,
      parseTime: readTime,
    );
    final visitors = snapshot.periodVisitorCount;
    final level = visitors >= fullVisitors
        ? TourismDssLevel.full
        : visitors >= softVisitors
            ? TourismDssLevel.soft
            : TourismDssLevel.locked;

    final scoped = remapSeedCheckInsForCurrentManilaMonth(checkIns, clock);
    final current = manilaRangeForFilter(range, clock);
    final previous = manilaPreviousRangeForFilter(range, clock);
    final profiles = _profilesByUid(tourists);

    final hints = <TourismDssHint>[];
    if (visitors == 0 && snapshot.unparsedCheckIns > 0 && checkIns.isNotEmpty) {
      hints.add(const TourismDssHint(
        'Check-in dates could not be read',
        'Recommendations stay limited until visit timestamps can be read.',
        tone: TourismDssTone.action,
      ));
    }

    if (lodgingReady && hotels.isNotEmpty) {
      hints.addAll(_lodgingHints(
        hotels,
        lodgingPeriodLabel.isEmpty ? 'the closed month' : lodgingPeriodLabel,
        nameMunicipality: !rankSpots,
      ));
    }

    final trusted = level != TourismDssLevel.locked;
    if (trusted) {
      hints.addAll(_patternHints(
        scoped: scoped,
        readTime: readTime,
        profiles: profiles,
        range: current,
        snapshot: snapshot,
        visitors: visitors,
      ));
    }

    if (trusted) {
      final prevVisitors = _visitorsIn(checkIns, previous, readTime);
      if (prevVisitors >= softVisitors) {
        final currentPlaces = rankSpots
            ? _places(scoped, current, readTime, _spotName)
            : _places(scoped, current, readTime, _municipalityName);
        final previousPlaces = rankSpots
            ? _places(checkIns, previous, readTime, _spotName)
            : _places(checkIns, previous, readTime, _municipalityName);
        hints.addAll(_movementHints(
          currentPlaces,
          previousPlaces,
          previousLabel: previous.label,
          placeNoun: rankSpots ? 'visits' : 'arrivals',
          allowRise: level == TourismDssLevel.full,
        ));
      }
      hints.addAll(_dominantHint(
        _places(scoped, current, readTime, _spotName),
        visitors,
        noun: 'visits',
        thinDetail: rankSpots
            ? 'The rest of the municipality is thin. Promote the next spots alongside it, and confirm their QR codes are posted.'
            : 'Most provincial visits sit on one attraction. Promote the next spots alongside it.',
      ));
    }

    return TourismDssAssessment(
      level: level,
      visitors: visitors,
      periodLabel: snapshot.arrivalPeriodLabel,
      lodgingPeriodLabel: lodgingPeriodLabel,
      hints: hints.take(6).toList(),
    );
  }

  static List<TourismDssHint> _lodgingHints(
    List<TourismDssHotel> hotels,
    String period, {
    required bool nameMunicipality,
  }) {
    final open = hotels.where((h) => h.status != TourismDssHotelStatus.submitted).toList();
    final out = <TourismDssHint>[];
    if (open.isNotEmpty) {
      final missing = open.where((h) => h.status == TourismDssHotelStatus.missing).length;
      final draft = open.length - missing;
      final names = open
          .take(3)
          .map((h) => _hotelLabel(h, nameMunicipality))
          .join(', ');
      final extra = open.length > 3 ? ' and ${open.length - 3} more' : '';
      final split = missing > 0 && draft > 0
          ? ' ($missing missing, $draft draft)'
          : draft > 0 && missing == 0
              ? ''
              : '';
      final title = draft > 0 && missing == 0
          ? '${open.length} hotel${open.length == 1 ? '' : 's'} still in draft for $period'
          : '${open.length} hotel${open.length == 1 ? '' : 's'} ${open.length == 1 ? 'has' : 'have'} not submitted $period';
      out.add(TourismDssHint(
        title,
        '$names$extra$split. Follow up before the DOT package. This is the hotel register (DAE), not QR visits.',
        tone: TourismDssTone.action,
      ));
    }

    final soft = hotels.where((h) {
      final rate = h.occupancyRate;
      return h.status == TourismDssHotelStatus.submitted &&
          h.rooms >= 5 &&
          rate != null &&
          rate < 0.30;
    }).toList()
      ..sort((a, b) => a.occupancyRate!.compareTo(b.occupancyRate!));
    if (soft.isNotEmpty) {
      final names = soft
          .take(3)
          .map((h) => '${_hotelLabel(h, nameMunicipality)} ${(h.occupancyRate! * 100).toStringAsFixed(0)}%')
          .join(', ');
      out.add(TourismDssHint(
        soft.length == 1
            ? '${_hotelLabel(soft.first, nameMunicipality)} is under 30% occupancy'
            : '${soft.length} hotels are under 30% occupancy',
        '$names in $period (hotel register, DAE). Coordinate a package with upcoming events.',
        tone: TourismDssTone.warning,
      ));
    }
    return out;
  }

  static String _hotelLabel(TourismDssHotel hotel, bool nameMunicipality) {
    final name = hotel.name.trim().isEmpty ? 'Hotel' : hotel.name.trim();
    final mun = hotel.municipality.trim();
    if (!nameMunicipality || mun.isEmpty) return name;
    return '$name ($mun)';
  }

  static List<TourismDssHint> _patternHints({
    required List<Map<String, dynamic>> scoped,
    required DateTime? Function(Map<String, dynamic>) readTime,
    required Map<String, Map<String, dynamic>> profiles,
    required ManilaRange range,
    required VisitAnalyticsSnapshot snapshot,
    required int visitors,
  }) {
    final out = <TourismDssHint>[];
    var weekend = 0;
    var weekday = 0;
    final days = <DateTime>{};
    final origins = <String, int>{};

    for (final raw in scoped) {
      final when = readTime(raw);
      if (when == null || !range.containsInstant(when)) continue;
      final weight = checkInVisitorCount(raw);
      final wall = manilaWallClock(when);
      days.add(DateTime(wall.year, wall.month, wall.day));
      if (wall.weekday == DateTime.saturday || wall.weekday == DateTime.sunday) {
        weekend += weight;
      } else {
        weekday += weight;
      }

      final row = _withProfile(raw, profiles);
      for (final unit in expandCheckInVisitors(row)) {
        final origin = _originLabel(unit);
        if (origin == null) continue;
        origins[origin] = (origins[origin] ?? 0) + 1;
      }
    }

    final timed = weekend + weekday;
    if (days.length >= 4 && timed >= softVisitors && weekend >= timed * 0.55) {
      final share = (weekend / timed * 100).round();
      out.add(TourismDssHint(
        'Weekends carry $share% of visitors',
        'Saturday and Sunday account for $weekend of $timed visitors in this period. '
            'Schedule staff and promotions on those days.',
      ));
    }

    if (origins.isNotEmpty) {
      final ranked = origins.entries.toList()
        ..sort((a, b) => b.value.compareTo(a.value));
      final top = ranked.first;
      final total = origins.values.fold<int>(0, (s, n) => s + n);
      if (top.value >= 8 && total > 0 && top.value >= total * 0.40) {
        final share = (top.value / total * 100).round();
        out.add(TourismDssHint(
          '$share% of known residences are ${top.key}',
          'Aim campaigns and social posts at ${top.key}. '
              'Residence comes from the tourist profile on the QR check-in.',
        ));
      }
    }

    final known = snapshot.local + snapshot.foreign;
    if (known >= 10 && snapshot.foreign >= known * 0.25) {
      final share = (snapshot.foreign / known * 100).round();
      out.add(TourismDssHint(
        'Foreign visitors are $share% of known residences',
        '${snapshot.foreign} foreign and ${snapshot.local} local visitors have a residence on file. '
            'English signage and international listings help keep that market.',
        tone: TourismDssTone.positive,
      ));
    }
    return out;
  }

  static List<TourismDssHint> _movementHints(
    _PlaceTally current,
    _PlaceTally previous, {
    required String previousLabel,
    required String placeNoun,
    required bool allowRise,
  }) {
    final out = <TourismDssHint>[];
    final drops = <_Move>[];
    final rises = <_Move>[];
    final keys = {...current.counts.keys, ...previous.counts.keys};
    for (final key in keys) {
      final nowCount = current.counts[key] ?? 0;
      final thenCount = previous.counts[key] ?? 0;
      if (thenCount < 8) continue;
      final delta = (nowCount - thenCount) / thenCount;
      final name = current.labels[key] ?? previous.labels[key] ?? key;
      final move = _Move(name, nowCount, thenCount, delta);
      if (delta <= -0.30) drops.add(move);
      if (delta >= 0.40) rises.add(move);
    }
    drops.sort((a, b) => a.delta.compareTo(b.delta));
    rises.sort((a, b) => b.delta.compareTo(a.delta));
    for (final move in drops.take(2)) {
      final pct = (move.delta.abs() * 100).round();
      out.add(TourismDssHint(
        '${move.name} is down $pct% vs $previousLabel',
        '${move.nowCount} $placeNoun now, ${move.thenCount} in the prior period. '
            'Confirm the QR is still posted, or check whether the place was closed.',
        tone: TourismDssTone.warning,
      ));
    }
    if (allowRise) {
      for (final move in rises.take(1)) {
        if (drops.any((d) => d.name == move.name)) continue;
        final pct = (move.delta * 100).round();
        out.add(TourismDssHint(
          '${move.name} is up $pct% vs $previousLabel',
          '${move.nowCount} $placeNoun now, ${move.thenCount} in the prior period. '
              'Note what drove it (event, holiday, promotion) so it can be repeated.',
          tone: TourismDssTone.positive,
        ));
      }
    }
    return out;
  }

  static List<TourismDssHint> _dominantHint(
    _PlaceTally places,
    int visitors, {
    required String noun,
    required String thinDetail,
  }) {
    if (visitors < softVisitors || places.counts.length < 2) return const [];
    final ranked = places.counts.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    final top = ranked.first;
    if (top.value < 10 || top.value < visitors * 0.50) return const [];
    final share = (top.value / visitors * 100).round();
    final name = places.labels[top.key] ?? top.key;
    return [
      TourismDssHint(
        '$name is $share% of $noun',
        thinDetail,
        tone: TourismDssTone.info,
      ),
    ];
  }

  static int _visitorsIn(
    List<Map<String, dynamic>> rows,
    ManilaRange range,
    DateTime? Function(Map<String, dynamic>) readTime,
  ) {
    var total = 0;
    for (final row in rows) {
      final when = readTime(row);
      if (when == null || !range.containsInstant(when)) continue;
      total += checkInVisitorCount(row);
    }
    return total;
  }

  static _PlaceTally _places(
    List<Map<String, dynamic>> rows,
    ManilaRange range,
    DateTime? Function(Map<String, dynamic>) readTime,
    String Function(Map<String, dynamic>) labelOf,
  ) {
    final counts = <String, int>{};
    final labels = <String, String>{};
    for (final row in rows) {
      final when = readTime(row);
      if (when == null || !range.containsInstant(when)) continue;
      final label = labelOf(row).trim();
      final key = label.toLowerCase();
      if (key.isEmpty || key == 'unknown' || key == 'unknown location') continue;
      counts[key] = (counts[key] ?? 0) + checkInVisitorCount(row);
      labels.putIfAbsent(key, () => label);
    }
    return _PlaceTally(counts, labels);
  }

  static Map<String, Map<String, dynamic>> _profilesByUid(
    List<Map<String, dynamic>> tourists,
  ) {
    final out = <String, Map<String, dynamic>>{};
    for (final tourist in tourists) {
      for (final key in ['id', 'uid', 'userId', 'user_id']) {
        final id = tourist[key]?.toString().trim() ?? '';
        if (id.isNotEmpty) out[id] = tourist;
      }
    }
    return out;
  }

  static Map<String, dynamic> _withProfile(
    Map<String, dynamic> checkIn,
    Map<String, Map<String, dynamic>> profiles,
  ) {
    if (checkIn['touristProfile'] is Map) return checkIn;
    final uid = checkInScannerUid(checkIn);
    final profile = uid == null ? null : profiles[uid];
    if (profile == null) return checkIn;
    return {...checkIn, 'touristProfile': profile};
  }

  static String? _originLabel(CheckInVisitorUnit unit) {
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

  static String _municipalityName(Map<String, dynamic> checkIn) {
    final name = checkIn['municipality']?.toString().trim() ?? '';
    if (name.isNotEmpty) return name;
    return checkIn['municipalityId']?.toString().trim() ?? '';
  }

  static String _spotName(Map<String, dynamic> checkIn) {
    for (final key in ['spot_name', 'spotName', 'location', 'touristSpotName']) {
      final value = checkIn[key]?.toString().trim() ?? '';
      if (value.isNotEmpty) return value;
    }
    return '';
  }
}

class _PlaceTally {
  const _PlaceTally(this.counts, this.labels);
  final Map<String, int> counts;
  final Map<String, String> labels;
}

class _Move {
  const _Move(this.name, this.nowCount, this.thenCount, this.delta);
  final String name;
  final int nowCount;
  final int thenCount;
  final double delta;
}
