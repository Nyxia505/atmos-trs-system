import 'package:flutter/material.dart';

import 'package:atmos_trs_system/config/ae_register_schema.dart';
import 'package:atmos_trs_system/features/governor/theme/governor_dashboard_tokens.dart';
import 'package:atmos_trs_system/models/ae_register.dart';
import 'package:atmos_trs_system/services/ae_register_service.dart';
import 'package:atmos_trs_system/services/establishment_approval_service.dart';
import 'package:atmos_trs_system/utils/municipality_helper.dart';
import 'package:atmos_trs_system/utils/tourism_dss.dart';

const _monthNames = [
  'January',
  'February',
  'March',
  'April',
  'May',
  'June',
  'July',
  'August',
  'September',
  'October',
  'November',
  'December',
];

/// Recommendations under LGU, OPTACA, and Governor analytics.
///
/// QR visit tips use [checkIns] and [range]. Hotel notes use the closed
/// month's DAE register and are labeled as the hotel register.
class TourismDssPanel extends StatefulWidget {
  const TourismDssPanel({
    super.key,
    required this.checkIns,
    this.tourists = const [],
    this.parseTime,
    this.range = 'This Month',
    this.rankSpots = false,
    this.municipalityId,
    this.municipalityScoped = false,
    this.onHints,
  });

  final List<Map<String, dynamic>> checkIns;
  final List<Map<String, dynamic>> tourists;
  final DateTime? Function(Map<String, dynamic> checkIn)? parseTime;
  final String range;

  /// Rank spots (LGU). Province views rank municipalities.
  final bool rankSpots;

  /// Set for an LGU. Empty with [municipalityScoped] waits for the office id.
  final String? municipalityId;

  /// True on the LGU dashboard so a missing id does not load every hotel.
  final bool municipalityScoped;

  /// Latest recommendation lines, for printing the text already on screen.
  final void Function(List<TourismDssHint> hints)? onHints;

  @override
  State<TourismDssPanel> createState() => _TourismDssPanelState();
}

class _TourismDssPanelState extends State<TourismDssPanel> {
  late DateTime _closed;
  String _hintKey = '';
  Stream<List<EstablishmentRegistryEntry>>? _registry;
  Stream<List<AeMonthlyReport>>? _reports;
  String _streamKey = '';

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    _closed = DateTime(now.year, now.month - 1);
    _bindStreams();
  }

  @override
  void didUpdateWidget(covariant TourismDssPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.municipalityId != widget.municipalityId ||
        oldWidget.municipalityScoped != widget.municipalityScoped) {
      _bindStreams();
    }
  }

  String get _lodgingLabel =>
      '${_monthNames[_closed.month - 1]} ${_closed.year}';

  String? get _scopedId {
    final id = normalizeMunicipalityId(widget.municipalityId ?? '');
    if (id.isEmpty) return null;
    return id;
  }

  bool get _loadLodging => !widget.municipalityScoped || _scopedId != null;

  void _bindStreams() {
    if (!_loadLodging) {
      _registry = null;
      _reports = null;
      _streamKey = '';
      return;
    }
    final mid = _scopedId ?? '';
    final period = AeMonthlyReport.periodKeyFor(_closed.year, _closed.month);
    final key = '$period|$mid';
    if (key == _streamKey && _registry != null && _reports != null) return;
    _streamKey = key;
    _registry = mid.isEmpty
        ? EstablishmentApprovalService.watchAll()
        : EstablishmentApprovalService.watchForMunicipality(mid);
    _reports = AeRegisterService.watchForPeriod(
      periodKey: period,
      municipalityId: mid.isEmpty ? null : mid,
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!_loadLodging || _registry == null || _reports == null) {
      return _card(const [], lodgingReady: false);
    }
    return StreamBuilder<List<EstablishmentRegistryEntry>>(
      stream: _registry,
      builder: (context, registrySnap) {
        return StreamBuilder<List<AeMonthlyReport>>(
          stream: _reports,
          builder: (context, reportSnap) {
            final ready = registrySnap.hasData && reportSnap.hasData;
            final failed = registrySnap.hasError || reportSnap.hasError;
            final hotels = ready
                ? _hotels(registrySnap.data!, reportSnap.data!)
                : const <TourismDssHotel>[];
            return _card(
              hotels,
              lodgingReady: ready && !failed,
              loading: !ready && !failed,
            );
          },
        );
      },
    );
  }

  Widget _card(
    List<TourismDssHotel> hotels, {
    required bool lodgingReady,
    bool loading = false,
  }) {
    final assessment = TourismDssBuilder.build(
      checkIns: widget.checkIns,
      tourists: widget.tourists,
      range: widget.range,
      parseTime: widget.parseTime,
      rankSpots: widget.rankSpots,
      hotels: hotels,
      lodgingReady: lodgingReady,
      lodgingPeriodLabel: lodgingReady ? _lodgingLabel : '',
    );
    final locked = assessment.level == TourismDssLevel.locked;
    _publishHints(assessment.hints);
    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        color: const Color(0xFFFFF7ED),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0xFFFED7AA)),
      ),
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(
                locked ? Icons.lock_outline_rounded : Icons.auto_awesome_rounded,
                size: 18,
                color: GovernorDashboardTokens.primaryDark,
              ),
              const SizedBox(width: 8),
              const Expanded(
                child: Text(
                  'Recommendations',
                  style: TextStyle(
                    color: GovernorDashboardTokens.text,
                    fontSize: 14,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              _levelPill(assessment.level),
            ],
          ),
          if (loading) ...[
            const SizedBox(height: 8),
            const LinearProgressIndicator(
              minHeight: 2,
              color: GovernorDashboardTokens.primary,
              backgroundColor: Color(0xFFFED7AA),
            ),
          ],
          const SizedBox(height: 6),
          Text(
            _subtitle(assessment),
            style: const TextStyle(
              color: GovernorDashboardTokens.subtitle,
              fontSize: 12,
              height: 1.35,
            ),
          ),
          const SizedBox(height: 10),
          if (assessment.hints.isEmpty)
            Text(
              locked
                  ? 'Keep recording QR check-ins. Hotel notes appear when the register list loads.'
                  : 'Nothing stands out in this period — visits look steady.',
              style: const TextStyle(
                color: GovernorDashboardTokens.text,
                fontSize: 12.5,
                height: 1.35,
              ),
            )
          else
            for (final hint in assessment.hints) _hintRow(hint),
        ],
      ),
    );
  }

  void _publishHints(List<TourismDssHint> hints) {
    final cb = widget.onHints;
    if (cb == null) return;
    final key = hints.map((hint) => '${hint.title}\n${hint.detail}').join('\n');
    if (key == _hintKey) return;
    _hintKey = key;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      cb(hints);
    });
  }

  String _subtitle(TourismDssAssessment assessment) {
    final visit = switch (assessment.level) {
      TourismDssLevel.locked =>
        'Visit tips unlock after ${TourismDssBuilder.softVisitors} visitors in this period '
            '(now ${assessment.visitors}). A small sample is too noisy to trust.',
      TourismDssLevel.soft =>
        'Early visit tips from a small sample — refine as more check-ins come in.',
      TourismDssLevel.full =>
        'Based on this period\'s QR check-ins. Decision support, not fact.',
    };
    final lodging = assessment.lodgingPeriodLabel;
    if (lodging.isEmpty) return visit;
    return '$visit Hotel notes use the $lodging register (DAE).';
  }

  Widget _levelPill(TourismDssLevel level) {
    final (label, color) = switch (level) {
      TourismDssLevel.locked => ('Visit tips locked', GovernorDashboardTokens.subtitle),
      TourismDssLevel.soft => ('Soft recommendations', const Color(0xFFD97706)),
      TourismDssLevel.full => ('Full recommendations', const Color(0xFF059669)),
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        label,
        style: TextStyle(
          color: color,
          fontSize: 11,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }

  Widget _hintRow(TourismDssHint hint) {
    final (color, icon) = switch (hint.tone) {
      TourismDssTone.positive => (const Color(0xFF059669), Icons.trending_up_rounded),
      TourismDssTone.info => (GovernorDashboardTokens.primaryDark, Icons.lightbulb_outline_rounded),
      TourismDssTone.warning => (const Color(0xFFD97706), Icons.warning_amber_rounded),
      TourismDssTone.action => (GovernorDashboardTokens.primary, Icons.edit_note_rounded),
    };
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 30,
            height: 30,
            decoration: BoxDecoration(
              color: color.withValues(alpha: 0.14),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Icon(icon, size: 16, color: color),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  hint.title,
                  style: const TextStyle(
                    color: GovernorDashboardTokens.text,
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    height: 1.3,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  hint.detail,
                  style: const TextStyle(
                    color: GovernorDashboardTokens.subtitle,
                    fontSize: 12.5,
                    height: 1.35,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

List<TourismDssHotel> _hotels(
  List<EstablishmentRegistryEntry> registry,
  List<AeMonthlyReport> reports,
) {
  final byAe = {for (final report in reports) report.aeId: report};
  final seen = <String>{};
  final out = <TourismDssHotel>[];

  TourismDssHotel hotelOf({
    required String name,
    required String municipality,
    required AeMonthlyReport? report,
    required int rooms,
  }) {
    return TourismDssHotel(
      name: name,
      municipality: municipality,
      status: _statusOf(report),
      occupancyRate: report?.totals.occupancyRate,
      rooms: report != null && report.totalRooms > 0 ? report.totalRooms : rooms,
    );
  }

  for (final entry in registry) {
    if (!entry.isActive) continue;
    if (!AeRegisterSchema.forCategory(entry.category).tracksRooms) continue;
    seen.add(entry.id);
    out.add(hotelOf(
      name: entry.businessName,
      municipality: entry.municipality,
      report: byAe[entry.id],
      rooms: entry.roomCount ?? 0,
    ));
  }
  for (final report in reports) {
    if (seen.contains(report.aeId)) continue;
    final lodging = AeRegisterSchema.forCategory(report.category).tracksRooms;
    if (!lodging && report.totalRooms <= 0) continue;
    out.add(hotelOf(
      name: report.aeName.isEmpty ? report.aeId : report.aeName,
      municipality: report.municipality,
      report: report,
      rooms: report.totalRooms,
    ));
  }
  return out;
}

TourismDssHotelStatus _statusOf(AeMonthlyReport? report) {
  if (report == null || (report.totals.rowCount == 0 && report.zeroDays.isEmpty)) {
    return TourismDssHotelStatus.missing;
  }
  return report.isSubmitted
      ? TourismDssHotelStatus.submitted
      : TourismDssHotelStatus.draft;
}
