import 'package:atmos_trs_system/features/governor/theme/governor_dashboard_tokens.dart';
import 'package:atmos_trs_system/features/governor/widgets/charts/governor_age_bar_chart.dart';
import 'package:atmos_trs_system/features/governor/widgets/charts/governor_arrivals_area_chart.dart';
import 'package:atmos_trs_system/features/governor/widgets/charts/governor_donut_chart.dart';
import 'package:atmos_trs_system/features/governor/widgets/governor_chart_card.dart';
import 'package:atmos_trs_system/features/governor/widgets/governor_city_ranking_list.dart';
import 'package:atmos_trs_system/utils/analytics_graphs_pdf.dart';
import 'package:atmos_trs_system/utils/checkin_visitor_count.dart';
import 'package:atmos_trs_system/utils/format_count.dart';
import 'package:atmos_trs_system/utils/visit_analytics.dart';
import 'package:atmos_trs_system/widgets/tourism_analytics_report.dart';
import 'package:atmos_trs_system/widgets/tourism_dss_panel.dart';
import 'package:flutter/material.dart';

/// Arrivals, categories, gender, age, residency, and rankings from check-ins.
class VisitAnalyticsBoard extends StatefulWidget {
  const VisitAnalyticsBoard({
    super.key,
    required this.checkIns,
    this.tourists = const [],
    this.parseTime,
    this.rankSpots = false,
    this.rankingTitle,
    this.categoryBySpotId = const {},
    this.categoryBySpotName = const {},
    this.categoryNamesByKey = const {},
    this.municipalityId,
    this.municipalityScoped = false,
    this.printScopeLabel = '',
    this.includeExtraPrintRanking = false,
    this.extraPrintRanking = const [],
    this.extraPrintRankingTitle = 'Most visited spots',
  });

  final List<Map<String, dynamic>> checkIns;
  final List<Map<String, dynamic>> tourists;
  final DateTime? Function(Map<String, dynamic> checkIn)? parseTime;

  /// Rank tourist spots. Otherwise rank municipalities by visitors.
  final bool rankSpots;
  final String? rankingTitle;

  /// Spot document id (and QR value) → category name from tourist spots.
  final Map<String, String> categoryBySpotId;

  /// Lowercase spot name → category name.
  final Map<String, String> categoryBySpotName;

  /// Category id or slug → display name (built-in and LGU-created).
  final Map<String, String> categoryNamesByKey;

  /// LGU hotel-register notes. Empty on the provincial and Governor boards.
  final String? municipalityId;

  /// True for an LGU so hotel notes wait for [municipalityId].
  final bool municipalityScoped;

  /// Office name printed above the charts. Empty uses a generic title.
  final String printScopeLabel;

  /// When true, the printout also includes [extraPrintRanking].
  final bool includeExtraPrintRanking;

  /// Extra ranking already shown outside this board (Governor spot chart).
  final List<({String name, int count})> extraPrintRanking;
  final String extraPrintRankingTitle;

  @override
  State<VisitAnalyticsBoard> createState() => _VisitAnalyticsBoardState();
}

class _VisitAnalyticsBoardState extends State<VisitAnalyticsBoard> {
  String _range = 'This Month';
  List<AnalyticsGraphNote> _printNotes = const [];
  bool _printing = false;

  Future<void> _printGraphs(TourismAnalyticsReportData data) async {
    if (_printing) return;
    setState(() => _printing = true);
    try {
      await showTourismAnalyticsReport(context, data);
    } finally {
      if (mounted) setState(() => _printing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final snapshot = VisitAnalyticsSnapshot.build(
      checkIns: widget.checkIns,
      tourists: widget.tourists,
      range: _range,
      parseTime: widget.parseTime,
      categoryBySpotId: widget.categoryBySpotId,
      categoryBySpotName: widget.categoryBySpotName,
      categoryNamesByKey: widget.categoryNamesByKey,
    );
    final rankingTitle = widget.rankingTitle ??
        (widget.rankSpots ? 'Top spots' : 'City ranking');
    final ranking =
        widget.rankSpots ? snapshot.spots : snapshot.municipalities;

    return LayoutBuilder(
      builder: (context, constraints) {
        final wide = constraints.maxWidth >= 980;
        final arrivals = _arrivalsCard(snapshot);
        final categories = _categoriesCard(snapshot);
        final gender = _genderCard(snapshot);
        final age = _ageCard(snapshot);
        final residency = _residencyCard(snapshot);
        final ranks = _rankingCard(rankingTitle, ranking);
        final recommendations = TourismDssPanel(
          checkIns: widget.checkIns,
          tourists: widget.tourists,
          parseTime: widget.parseTime,
          range: _range,
          rankSpots: widget.rankSpots,
          municipalityId: widget.municipalityId,
          municipalityScoped: widget.municipalityScoped,
          onHints: (hints) {
            final notes = [
              for (final hint in hints) AnalyticsGraphNote(hint.title, hint.detail),
            ];
            if (_sameNotes(notes, _printNotes)) return;
            setState(() => _printNotes = notes);
          },
        );
        final printButton = Align(
          alignment: Alignment.centerRight,
          child: OutlinedButton.icon(
            onPressed: _printing
                ? null
                : () => _printGraphs(_reportData(snapshot, rankingTitle, ranking)),
            icon: _printing
                ? const SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.print_outlined, size: 16),
            label: const Text('Print graphs'),
            style: OutlinedButton.styleFrom(
              visualDensity: VisualDensity.compact,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              textStyle: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
            ),
          ),
        );

        if (!wide) {
          return Column(
            children: [
              printButton,
              const SizedBox(height: 8),
              SizedBox(height: 280, child: arrivals),
              const SizedBox(height: 12),
              SizedBox(height: 280, child: categories),
              const SizedBox(height: 12),
              SizedBox(height: 280, child: gender),
              const SizedBox(height: 12),
              SizedBox(height: 280, child: age),
              const SizedBox(height: 12),
              SizedBox(height: 280, child: residency),
              const SizedBox(height: 12),
              SizedBox(height: 300, child: ranks),
              const SizedBox(height: 12),
              recommendations,
            ],
          );
        }

        return Column(
          children: [
            printButton,
            const SizedBox(height: 8),
            SizedBox(
              height: 300,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(flex: 3, child: arrivals),
                  const SizedBox(width: 12),
                  Expanded(flex: 2, child: categories),
                ],
              ),
            ),
            const SizedBox(height: 12),
            SizedBox(
              height: 280,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(child: gender),
                  const SizedBox(width: 12),
                  Expanded(child: age),
                  const SizedBox(width: 12),
                  Expanded(child: residency),
                  const SizedBox(width: 12),
                  Expanded(child: ranks),
                ],
              ),
            ),
            const SizedBox(height: 12),
            recommendations,
          ],
        );
      },
    );
  }

  bool _sameNotes(List<AnalyticsGraphNote> a, List<AnalyticsGraphNote> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i].title != b[i].title || a[i].detail != b[i].detail) return false;
    }
    return true;
  }

  TourismAnalyticsReportData _reportData(
    VisitAnalyticsSnapshot snapshot,
    String rankingTitle,
    List<({String name, int count})> ranking,
  ) {
    final scope = widget.printScopeLabel.trim().isEmpty ? 'ATMOS TRS' : widget.printScopeLabel.trim();
    return TourismAnalyticsReportData(
      scope: scope,
      period: tourismReportPeriodLabel(_range),
      snapshot: snapshot,
      rankingTitle: rankingTitle,
      ranking: ranking,
      includeExtraRanking: widget.includeExtraPrintRanking,
      extraRankingTitle: widget.extraPrintRankingTitle,
      extraRanking: widget.extraPrintRanking,
      recommendations: _printNotes,
      fileName: analyticsGraphFileName(scope),
    );
  }

  int get _allTimeVisitors {
    var total = 0;
    for (final row in widget.checkIns) {
      total += checkInVisitorCount(row);
    }
    return total;
  }

  String _periodEmptyMessage(VisitAnalyticsSnapshot snapshot, String metric) {
    final period = snapshot.arrivalPeriodLabel;
    final periodBit = period.isEmpty ? 'this period' : period;
    if (widget.checkIns.isEmpty) {
      return 'No check-ins loaded yet';
    }
    if (snapshot.unparsedCheckIns == widget.checkIns.length) {
      return 'Could not read visit dates from check-in records';
    }
    final allTime = _allTimeVisitors;
    if (allTime > 0 && snapshot.periodVisitorCount == 0) {
      return 'No $metric for $periodBit · $allTime visitors outside this period';
    }
    return 'No $metric recorded for $periodBit';
  }

  Widget _arrivalsCard(VisitAnalyticsSnapshot snapshot) {
    return GovernorChartCard(
      title: 'Tourist arrivals',
      icon: Icons.show_chart_rounded,
      trailing: PopupMenuButton<String>(
        initialValue: _range,
        onSelected: (value) => setState(() => _range = value),
        itemBuilder: (context) => [
          for (final filter in ['This Week', 'This Month', 'This Year'])
            PopupMenuItem(value: filter, child: Text(filter)),
        ],
        child: Text(
          _range,
          style: const TextStyle(
            color: GovernorDashboardTokens.primary,
            fontWeight: FontWeight.w700,
            fontSize: 12,
          ),
        ),
      ),
      child: GovernorArrivalsAreaChart(
        values: snapshot.arrivals,
        labels: snapshot.arrivalLabels,
        tooltipLabels: snapshot.arrivalTooltips,
        valueNoun: 'visitors',
        emptyMessage: _periodEmptyMessage(snapshot, 'arrivals'),
        showAllBottomLabels: _range == 'This Month',
      ),
    );
  }

  Widget _categoriesCard(VisitAnalyticsSnapshot snapshot) {
    final rows = snapshot.categories;
    final total = rows.fold<int>(0, (sum, row) => sum + row.count);
    var colorIndex = 0;
    return GovernorChartCard(
      title: 'Top categories',
      icon: Icons.donut_large_rounded,
      child: GovernorDonutChart(
        centerLabel: total > 0 ? '${formatCount(total)}\nvisits' : null,
        emptyMessage: _periodEmptyMessage(snapshot, 'category visits'),
        showCounts: true,
        segments: [
          for (final row in rows)
            GovernorDonutSegment(
              label: row.name,
              value: row.count.toDouble(),
              color: _categoryColor(row.name, colorIndex++),
            ),
        ],
      ),
    );
  }

  static const _categoryColors = <Color>[
    Color(0xFFF97316),
    Color(0xFF2563EB),
    Color(0xFF16A34A),
    Color(0xFF7C3AED),
    Color(0xFFDB2777),
    Color(0xFF0891B2),
    Color(0xFFCA8A04),
    Color(0xFFEA580C),
    Color(0xFF4F46E5),
    Color(0xFF0F766E),
  ];

  Color _categoryColor(String name, int index) {
    if (name.toLowerCase() == 'other') return const Color(0xFF94A3B8);
    return _categoryColors[index % _categoryColors.length];
  }

  Widget _genderCard(VisitAnalyticsSnapshot snapshot) {
    final total = snapshot.male + snapshot.female;
    return GovernorChartCard(
      title: 'Gender',
      icon: Icons.people_alt_rounded,
      child: GovernorDonutChart(
        centerLabel: total > 0 ? formatCount(total) : null,
        emptyMessage: _periodEmptyMessage(snapshot, 'gender counts'),
        segments: [
          GovernorDonutSegment(
            label: 'Male',
            value: snapshot.male.toDouble(),
            color: GovernorDashboardTokens.genderMale,
          ),
          GovernorDonutSegment(
            label: 'Female',
            value: snapshot.female.toDouble(),
            color: GovernorDashboardTokens.genderFemale,
          ),
        ],
      ),
    );
  }

  Widget _ageCard(VisitAnalyticsSnapshot snapshot) {
    return GovernorChartCard(
      title: 'Age range',
      icon: Icons.calendar_view_month_rounded,
      child: GovernorAgeBarChart(
        series: snapshot.ageSeries,
        emptyMessage: _periodEmptyMessage(snapshot, 'age data'),
      ),
    );
  }

  Widget _residencyCard(VisitAnalyticsSnapshot snapshot) {
    final total = snapshot.local + snapshot.foreign;
    return GovernorChartCard(
      title: 'Local vs foreign',
      icon: Icons.public_rounded,
      child: GovernorDonutChart(
        centerLabel: total > 0 ? formatCount(total) : null,
        emptyMessage: _periodEmptyMessage(snapshot, 'residence counts'),
        segments: [
          GovernorDonutSegment(
            label: 'Local',
            value: snapshot.local.toDouble(),
            color: GovernorDashboardTokens.localVisitor,
          ),
          GovernorDonutSegment(
            label: 'Foreign',
            value: snapshot.foreign.toDouble(),
            color: GovernorDashboardTokens.foreignVisitor,
          ),
        ],
      ),
    );
  }

  Widget _rankingCard(
    String title,
    List<({String name, int count})> rows,
  ) {
    return GovernorChartCard(
      title: title,
      icon: Icons.emoji_events_rounded,
      child: GovernorCityRankingList(cities: rows),
    );
  }
}
