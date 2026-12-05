import 'dart:math' as math;

import 'package:atmos_trs_system/utils/analytics_graphs_pdf.dart';
import 'package:atmos_trs_system/utils/checkin_time.dart';
import 'package:atmos_trs_system/utils/visit_analytics.dart';
import 'package:atmos_trs_system/widgets/atmos_square_logo.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';

const _orange = Color(0xFFF97316);
const _orangeDeep = Color(0xFFEA580C);
const _ink = Color(0xFF1F2937);
const _muted = Color(0xFF6B7280);
const _cardBorder = Color(0xFFFFEDD5);

/// On-screen report and the PDF exported from it. Same snapshot as the dashboard charts.
class TourismAnalyticsReportData {
  const TourismAnalyticsReportData({
    required this.scope,
    required this.period,
    required this.snapshot,
    required this.rankingTitle,
    required this.ranking,
    this.extraRanking = const [],
    this.extraRankingTitle = 'Most visited spots',
    this.includeExtraRanking = false,
    this.recommendations = const [],
    required this.fileName,
  });

  final String scope;
  final String period;
  final VisitAnalyticsSnapshot snapshot;
  final String rankingTitle;
  final List<({String name, int count})> ranking;
  final List<({String name, int count})> extraRanking;
  final String extraRankingTitle;
  final bool includeExtraRanking;
  final List<AnalyticsGraphNote> recommendations;
  final String fileName;
}

/// Opens the system print dialog for the report. Does not leave the dashboard.
Future<void> showTourismAnalyticsReport(
  BuildContext context,
  TourismAnalyticsReportData data,
) async {
  try {
    final bytes = await buildTourismAnalyticsReportPdf(data);
    await Printing.layoutPdf(
      onLayout: (_) async => bytes,
      name: data.fileName,
    );
  } catch (_) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Could not open the print dialog.')),
      );
    }
  }
}

const _pdfOrange = PdfColor.fromInt(0xFFF97316);
const _pdfOrangeDeep = PdfColor.fromInt(0xFFEA580C);
const _pdfInk = PdfColor.fromInt(0xFF1F2937);
const _pdfMuted = PdfColor.fromInt(0xFF6B7280);
const _pdfCardBorder = PdfColor.fromInt(0xFFFFEDD5);
const _pdfMale = PdfColor.fromInt(0xFFF97316);
const _pdfFemale = PdfColor.fromInt(0xFF3B82F6);
const _pdfOthers = PdfColor.fromInt(0xFF22C55E);
const _pdfLocal = PdfColor.fromInt(0xFFC2410C);
const _pdfForeign = PdfColor.fromInt(0xFFF97316);

/// Filled A4 report (same charts / tips as the dashboard). Works on web + desktop.
Future<Uint8List> buildTourismAnalyticsReportPdf(TourismAnalyticsReportData data) async {
  final snap = data.snapshot;
  final spots = data.includeExtraRanking && data.extraRanking.isNotEmpty
      ? data.extraRanking
      : snap.spots;
  final peak = snap.arrivals.isEmpty ? 0 : snap.arrivals.reduce(math.max).round();
  final genderTotal = snap.male + snap.female + snap.otherGender;

  pw.MemoryImage? logo;
  try {
    final raw = await rootBundle.load(AtmosSquareLogo.asset);
    logo = pw.MemoryImage(raw.buffer.asUint8List());
  } catch (_) {}

  pw.Font? regular;
  pw.Font? bold;
  try {
    regular = await PdfGoogleFonts.poppinsRegular();
    bold = await PdfGoogleFonts.poppinsBold();
  } catch (_) {}

  pw.TextStyle t(double size, {bool heavy = false, PdfColor? color}) => pw.TextStyle(
        font: heavy ? (bold ?? regular) : regular,
        fontSize: size,
        fontWeight: heavy ? pw.FontWeight.bold : pw.FontWeight.normal,
        color: color ?? _pdfInk,
      );

  final doc = pw.Document();

  doc.addPage(
    pw.Page(
      pageFormat: PdfPageFormat.a4,
      margin: const pw.EdgeInsets.all(28),
      build: (context) => pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.stretch,
        children: [
          _pdfHeader(scope: data.scope, period: data.period, logo: logo, t: t),
          pw.SizedBox(height: 12),
          _pdfCard(
            title: 'Tourist Arrivals',
            trailing: 'Peak $peak',
            t: t,
            child: _pdfArrivalBars(snap.arrivals, snap.arrivalLabels, t),
          ),
          pw.SizedBox(height: 10),
          pw.Row(
            crossAxisAlignment: pw.CrossAxisAlignment.start,
            children: [
              pw.Expanded(
                child: _pdfCard(
                  title: 'Top Categories',
                  t: t,
                  child: _pdfHBars(
                    [
                      for (final row in snap.categories) (label: row.name, value: row.count),
                    ],
                    empty: 'No category visits in this period.',
                    color: _pdfOrange,
                    t: t,
                  ),
                ),
              ),
              pw.SizedBox(width: 10),
              pw.Expanded(
                child: _pdfCard(
                  title: 'Gender',
                  t: t,
                  child: _pdfGenderBars(
                    male: snap.male,
                    female: snap.female,
                    others: snap.otherGender,
                    total: genderTotal,
                    t: t,
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    ),
  );

  doc.addPage(
    pw.Page(
      pageFormat: PdfPageFormat.a4,
      margin: const pw.EdgeInsets.all(28),
      build: (context) => pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.stretch,
        children: [
          _pdfCard(
            title: 'Age Range by Gender',
            trailing: 'Male  ·  Female  ·  Others',
            t: t,
            child: _pdfAgeByGender(snap.ageSeries, t),
          ),
          pw.SizedBox(height: 10),
          pw.Row(
            crossAxisAlignment: pw.CrossAxisAlignment.start,
            children: [
              pw.Expanded(
                flex: 2,
                child: _pdfCard(
                  title: 'Local vs Foreign',
                  t: t,
                  child: _pdfHBars(
                    [
                      (label: 'Local', value: snap.local),
                      (label: 'Foreign', value: snap.foreign),
                    ],
                    empty: 'No residence counts in this period.',
                    color: _pdfLocal,
                    altColor: _pdfForeign,
                    t: t,
                  ),
                ),
              ),
              pw.SizedBox(width: 10),
              pw.Expanded(
                flex: 3,
                child: _pdfCard(
                  title: 'Top Spots',
                  t: t,
                  child: _pdfHBars(
                    [
                      for (final row in spots) (label: _cleanName(row.name), value: row.count),
                    ],
                    empty: 'No spot visits in this period.',
                    color: _pdfOrange,
                    t: t,
                    wrapLabels: true,
                  ),
                ),
              ),
            ],
          ),
          pw.SizedBox(height: 10),
          _pdfCard(
            title: 'Recommendations',
            t: t,
            child: data.recommendations.isEmpty
                ? pw.Text('No recommendations for this period.', style: t(10, color: _pdfMuted))
                : pw.Column(
                    children: [
                      for (var i = 0; i < data.recommendations.length; i++) ...[
                        if (i > 0) pw.SizedBox(height: 6),
                        _pdfRecommendation(data.recommendations[i], t),
                      ],
                    ],
                  ),
          ),
          pw.Spacer(),
          pw.Container(
            height: 22,
            decoration: const pw.BoxDecoration(
              color: PdfColor.fromInt(0xFFFFF7ED),
              borderRadius: pw.BorderRadius.only(
                bottomLeft: pw.Radius.circular(8),
                bottomRight: pw.Radius.circular(8),
              ),
            ),
          ),
        ],
      ),
    ),
  );

  return doc.save();
}

pw.Widget _pdfHeader({
  required String scope,
  required String period,
  required pw.MemoryImage? logo,
  required pw.TextStyle Function(double size, {bool heavy, PdfColor? color}) t,
}) {
  return pw.Container(
    padding: const pw.EdgeInsets.fromLTRB(12, 10, 12, 12),
    decoration: pw.BoxDecoration(
      color: const PdfColor.fromInt(0xFFFFF7ED),
      borderRadius: pw.BorderRadius.circular(12),
      border: pw.Border.all(color: _pdfCardBorder),
    ),
    child: pw.Column(
      crossAxisAlignment: pw.CrossAxisAlignment.start,
      children: [
        pw.Row(
          children: [
            if (logo != null)
              pw.Container(
                width: 36,
                height: 36,
                margin: const pw.EdgeInsets.only(right: 8),
                child: pw.Image(logo, fit: pw.BoxFit.contain),
              ),
            pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: [
                pw.Text('ATMOS TRS', style: t(13, heavy: true, color: _pdfOrangeDeep)),
                pw.Text('Tourism Registration System', style: t(9, color: _pdfMuted)),
              ],
            ),
          ],
        ),
        pw.SizedBox(height: 10),
        pw.Row(
          children: [
            pw.Expanded(child: pw.Text(scope, style: t(18, heavy: true))),
            pw.Container(
              padding: const pw.EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              decoration: pw.BoxDecoration(
                color: PdfColors.white,
                borderRadius: pw.BorderRadius.circular(20),
                border: pw.Border.all(color: const PdfColor.fromInt(0xFFFED7AA)),
              ),
              child: pw.Text(period, style: t(9, heavy: true)),
            ),
          ],
        ),
      ],
    ),
  );
}

pw.Widget _pdfCard({
  required String title,
  required pw.Widget child,
  required pw.TextStyle Function(double size, {bool heavy, PdfColor? color}) t,
  String? trailing,
}) {
  return pw.Container(
    padding: const pw.EdgeInsets.fromLTRB(12, 10, 12, 12),
    decoration: pw.BoxDecoration(
      color: PdfColors.white,
      borderRadius: pw.BorderRadius.circular(12),
      border: pw.Border.all(color: const PdfColor.fromInt(0xFFF3E8DC)),
    ),
    child: pw.Column(
      crossAxisAlignment: pw.CrossAxisAlignment.stretch,
      children: [
        pw.Row(
          children: [
            pw.Expanded(child: pw.Text(title, style: t(12, heavy: true))),
            if (trailing != null) pw.Text(trailing, style: t(8, heavy: true, color: _pdfOrangeDeep)),
          ],
        ),
        pw.SizedBox(height: 8),
        child,
      ],
    ),
  );
}

pw.Widget _pdfArrivalBars(
  List<double> values,
  List<String> labels,
  pw.TextStyle Function(double size, {bool heavy, PdfColor? color}) t,
) {
  if (values.isEmpty || values.every((v) => v <= 0)) {
    return pw.Text('No arrivals in this period.', style: t(10, color: _pdfMuted));
  }
  final maxV = values.reduce(math.max);
  final step = values.length <= 16 ? 1 : (values.length / 8).ceil();
  return pw.SizedBox(
    height: 150,
    child: pw.Row(
      crossAxisAlignment: pw.CrossAxisAlignment.end,
      children: [
        for (var i = 0; i < values.length; i++) ...[
          if (i > 0) pw.SizedBox(width: 2),
          pw.Expanded(
            child: pw.Column(
              mainAxisAlignment: pw.MainAxisAlignment.end,
              children: [
                pw.Container(
                  height: maxV <= 0 || values[i] <= 0 ? 0 : (120 * (values[i] / maxV)).clamp(0, 120),
                  decoration: pw.BoxDecoration(
                    color: _pdfOrange,
                    borderRadius: const pw.BorderRadius.vertical(top: pw.Radius.circular(3)),
                  ),
                ),
                pw.SizedBox(height: 4),
                pw.Text(
                  i % step == 0 && i < labels.length ? labels[i] : '',
                  style: t(6, color: _pdfMuted),
                  maxLines: 1,
                ),
              ],
            ),
          ),
        ],
      ],
    ),
  );
}

pw.Widget _pdfHBars(
  List<({String label, int value})> rows, {
  required String empty,
  required PdfColor color,
  PdfColor? altColor,
  required pw.TextStyle Function(double size, {bool heavy, PdfColor? color}) t,
  bool wrapLabels = false,
}) {
  if (rows.isEmpty || rows.every((r) => r.value <= 0)) {
    return pw.Text(empty, style: t(10, color: _pdfMuted));
  }
  final maxV = rows.map((r) => r.value).reduce(math.max);
  return pw.Column(
    children: [
      for (var i = 0; i < rows.length; i++) ...[
        if (i > 0) pw.SizedBox(height: 6),
        pw.Row(
          crossAxisAlignment: pw.CrossAxisAlignment.center,
          children: [
            pw.SizedBox(
              width: wrapLabels ? 88 : 72,
              child: pw.Text(
                rows[i].label,
                style: t(9, heavy: true),
                maxLines: wrapLabels ? 2 : 1,
              ),
            ),
            pw.SizedBox(width: 6),
            pw.Expanded(
              child: pw.Container(
                height: 10,
                alignment: pw.Alignment.centerLeft,
                decoration: pw.BoxDecoration(
                  color: const PdfColor.fromInt(0xFFF3F4F6),
                  borderRadius: pw.BorderRadius.circular(8),
                ),
                child: rows[i].value > 0 && maxV > 0
                    ? pw.Container(
                        width: 180 * (rows[i].value / maxV).clamp(0.0, 1.0),
                        height: 10,
                        decoration: pw.BoxDecoration(
                          color: i == 1 && altColor != null ? altColor : color,
                          borderRadius: pw.BorderRadius.circular(8),
                        ),
                      )
                    : null,
              ),
            ),
            pw.SizedBox(width: 6),
            pw.SizedBox(
              width: 28,
              child: pw.Text('${rows[i].value}', style: t(9, heavy: true), textAlign: pw.TextAlign.right),
            ),
          ],
        ),
      ],
    ],
  );
}

pw.Widget _pdfGenderBars({
  required int male,
  required int female,
  required int others,
  required int total,
  required pw.TextStyle Function(double size, {bool heavy, PdfColor? color}) t,
}) {
  if (total <= 0) {
    return pw.Text('No gender counts in this period.', style: t(10, color: _pdfMuted));
  }
  final maxV = [male, female, others].reduce(math.max);
  pw.Widget row(String label, int value, PdfColor color) => pw.Padding(
        padding: const pw.EdgeInsets.only(bottom: 6),
        child: pw.Row(
          children: [
            pw.SizedBox(width: 52, child: pw.Text(label, style: t(9, heavy: true))),
            pw.Expanded(
              child: pw.Container(
                height: 10,
                alignment: pw.Alignment.centerLeft,
                color: const PdfColor.fromInt(0xFFF3F4F6),
                child: value > 0 && maxV > 0
                    ? pw.Container(
                        width: 160 * (value / maxV).clamp(0.0, 1.0),
                        height: 10,
                        decoration: pw.BoxDecoration(
                          color: color,
                          borderRadius: pw.BorderRadius.circular(8),
                        ),
                      )
                    : null,
              ),
            ),
            pw.SizedBox(width: 6),
            pw.Text('$value', style: t(9, heavy: true)),
          ],
        ),
      );
  return pw.Column(
    crossAxisAlignment: pw.CrossAxisAlignment.stretch,
    children: [
      row('Male', male, _pdfMale),
      row('Female', female, _pdfFemale),
      row('Others', others, _pdfOthers),
      pw.SizedBox(height: 4),
      pw.Text('Total $total', style: t(9, color: _pdfMuted)),
    ],
  );
}

pw.Widget _pdfAgeByGender(
  List<({String label, int male, int female, int others})> series,
  pw.TextStyle Function(double size, {bool heavy, PdfColor? color}) t,
) {
  final rows = series.isEmpty
      ? const <({String label, int male, int female, int others})>[
          (label: '0-17', male: 0, female: 0, others: 0),
          (label: '18-24', male: 0, female: 0, others: 0),
          (label: '25-34', male: 0, female: 0, others: 0),
          (label: '35-44', male: 0, female: 0, others: 0),
          (label: '45-54', male: 0, female: 0, others: 0),
          (label: '55+', male: 0, female: 0, others: 0),
        ]
      : series;
  var maxV = 0;
  for (final row in rows) {
    for (final v in [row.male, row.female, row.others]) {
      if (v > maxV) maxV = v;
    }
  }
  if (maxV == 0) {
    return pw.Text(
      'No age-range data for this period. Age is counted only when a birth date is on the check-in or the tourist profile.',
      style: t(9, color: _pdfMuted),
    );
  }
  pw.Widget bar(int value, PdfColor color) {
    final factor = value <= 0 ? 0.0 : (value / maxV).clamp(0.0, 1.0);
    return pw.Padding(
      padding: const pw.EdgeInsets.only(bottom: 2),
      child: pw.Row(
        children: [
          pw.Expanded(
            child: pw.Container(
              height: 8,
              alignment: pw.Alignment.centerLeft,
              color: const PdfColor.fromInt(0xFFF3F4F6),
              child: factor > 0
                  ? pw.Container(
                      width: 200 * factor,
                      height: 8,
                      decoration: pw.BoxDecoration(
                        color: color,
                        borderRadius: pw.BorderRadius.circular(6),
                      ),
                    )
                  : null,
            ),
          ),
          pw.SizedBox(width: 4),
          pw.SizedBox(width: 22, child: pw.Text('$value', style: t(7, heavy: true))),
        ],
      ),
    );
  }

  return pw.Column(
    children: [
      for (final row in rows)
        pw.Padding(
          padding: const pw.EdgeInsets.only(bottom: 6),
          child: pw.Row(
            crossAxisAlignment: pw.CrossAxisAlignment.start,
            children: [
              pw.SizedBox(width: 40, child: pw.Text(row.label, style: t(9, heavy: true))),
              pw.Expanded(
                child: pw.Column(
                  children: [
                    bar(row.male, _pdfMale),
                    bar(row.female, _pdfFemale),
                    bar(row.others, _pdfOthers),
                  ],
                ),
              ),
            ],
          ),
        ),
    ],
  );
}

pw.Widget _pdfRecommendation(
  AnalyticsGraphNote note,
  pw.TextStyle Function(double size, {bool heavy, PdfColor? color}) t,
) {
  return pw.Container(
    padding: const pw.EdgeInsets.all(8),
    decoration: pw.BoxDecoration(
      color: const PdfColor.fromInt(0xFFFFF7ED),
      borderRadius: pw.BorderRadius.circular(8),
      border: pw.Border.all(color: _pdfCardBorder),
    ),
    child: pw.Row(
      crossAxisAlignment: pw.CrossAxisAlignment.start,
      children: [
        pw.Container(
          width: 14,
          height: 14,
          margin: const pw.EdgeInsets.only(right: 8, top: 1),
          decoration: const pw.BoxDecoration(color: _pdfOrange, shape: pw.BoxShape.circle),
          alignment: pw.Alignment.center,
          child: pw.Text('✓', style: t(8, heavy: true, color: PdfColors.white)),
        ),
        pw.Expanded(
          child: pw.Column(
            crossAxisAlignment: pw.CrossAxisAlignment.start,
            children: [
              pw.Text(note.title, style: t(10, heavy: true)),
              pw.SizedBox(height: 2),
              pw.Text(note.detail, style: t(9, color: _pdfMuted)),
            ],
          ),
        ),
      ],
    ),
  );
}

class TourismAnalyticsReportView extends StatelessWidget {
  const TourismAnalyticsReportView({
    super.key,
    required this.data,
    this.firstPageKey,
    this.continuationKey,
  });

  final TourismAnalyticsReportData data;
  final Key? firstPageKey;
  final Key? continuationKey;

  @override
  Widget build(BuildContext context) {
    final snap = data.snapshot;
    final arrivals = snap.arrivals;
    final peak = arrivals.isEmpty ? 0 : arrivals.reduce(math.max).round();
    final genderTotal = snap.male + snap.female + snap.otherGender;
    final spots = data.includeExtraRanking && data.extraRanking.isNotEmpty
        ? data.extraRanking
        : snap.spots;

    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 920),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: _cardBorder),
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              RepaintBoundary(
                key: firstPageKey,
                child: ColoredBox(
                  color: Colors.white,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _ReportHeader(scope: data.scope, period: data.period),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                        child: Column(
                          children: [
                            _ReportCard(
                              title: 'Tourist Arrivals',
                              icon: Icons.groups_rounded,
                              trailing: _PeakBadge(peak: peak),
                              child: _ArrivalBars(values: arrivals, labels: snap.arrivalLabels),
                            ),
                            const SizedBox(height: 12),
                            LayoutBuilder(
                              builder: (context, constraints) {
                                final sideBySide = constraints.maxWidth >= 680;
                                final categories = _ReportCard(
                                  title: 'Top Categories',
                                  icon: Icons.sell_outlined,
                                  child: _HorizontalBars(
                                    rows: [
                                      for (final row in snap.categories) (label: row.name, value: row.count),
                                    ],
                                    empty: 'No category visits in this period.',
                                  ),
                                );
                                final gender = _ReportCard(
                                  title: 'Gender',
                                  icon: Icons.people_alt_rounded,
                                  child: _GenderBars(
                                    male: snap.male,
                                    female: snap.female,
                                    others: snap.otherGender,
                                    total: genderTotal,
                                  ),
                                );
                                if (!sideBySide) {
                                  return Column(children: [categories, const SizedBox(height: 12), gender]);
                                }
                                return Row(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Expanded(child: categories),
                                    const SizedBox(width: 12),
                                    Expanded(child: gender),
                                  ],
                                );
                              },
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              RepaintBoundary(
                key: continuationKey,
                child: ColoredBox(
                  color: Colors.white,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                        child: Column(
                          children: [
                            _ReportCard(
                              title: 'Age Range by Gender',
                              icon: Icons.groups_rounded,
                              trailing: const _AgeLegend(),
                              child: _AgeByGenderBars(series: snap.ageSeries),
                            ),
                            const SizedBox(height: 12),
                            LayoutBuilder(
                              builder: (context, constraints) {
                                final sideBySide = constraints.maxWidth >= 680;
                                final residence = _ReportCard(
                                  title: 'Local vs Foreign',
                                  icon: Icons.location_on_rounded,
                                  child: _ResidenceBars(local: snap.local, foreign: snap.foreign),
                                );
                                final topSpots = _ReportCard(
                                  title: 'Top Spots',
                                  icon: Icons.photo_camera_outlined,
                                  child: _SpotBars(spots: spots),
                                );
                                if (!sideBySide) {
                                  return Column(children: [residence, const SizedBox(height: 12), topSpots]);
                                }
                                return Row(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Expanded(flex: 2, child: residence),
                                    const SizedBox(width: 12),
                                    Expanded(flex: 3, child: topSpots),
                                  ],
                                );
                              },
                            ),
                            const SizedBox(height: 12),
                            _ReportCard(
                              title: 'Recommendations',
                              icon: Icons.description_outlined,
                              child: data.recommendations.isEmpty
                                  ? const Text(
                                      'No recommendations for this period.',
                                      style: TextStyle(color: _muted, fontSize: 12.5),
                                    )
                                  : Column(
                                      children: [
                                        for (var i = 0; i < data.recommendations.length; i++) ...[
                                          if (i > 0) const SizedBox(height: 8),
                                          _RecommendationTile(note: data.recommendations[i]),
                                        ],
                                      ],
                                    ),
                            ),
                          ],
                        ),
                      ),
                      const _ReportFooter(),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ReportHeader extends StatelessWidget {
  const _ReportHeader({required this.scope, required this.period});

  final String scope;
  final String period;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 148,
      child: Stack(
        children: [
          const Positioned.fill(child: CustomPaint(painter: _HeaderWavePainter())),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const AtmosSquareLogo(width: 42, height: 42, padding: EdgeInsets.zero, elevation: 0, borderRadius: 10),
                    const SizedBox(width: 10),
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('ATMOS TRS', style: GoogleFonts.poppins(fontSize: 16, fontWeight: FontWeight.w800, color: _orangeDeep, letterSpacing: 0.2)),
                        const Text('Tourism Registration System', style: TextStyle(fontSize: 11, color: _muted, fontWeight: FontWeight.w600)),
                      ],
                    ),
                  ],
                ),
                const Spacer(),
                Row(
                  children: [
                    const Icon(Icons.location_on_rounded, color: _orange, size: 22),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        scope,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: GoogleFonts.poppins(fontSize: 22, fontWeight: FontWeight.w800, color: _ink),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Flexible(
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                        decoration: BoxDecoration(
                          color: Colors.white,
                          borderRadius: BorderRadius.circular(999),
                          border: Border.all(color: const Color(0xFFFED7AA)),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(Icons.calendar_today_rounded, size: 14, color: _orangeDeep),
                            const SizedBox(width: 6),
                            Flexible(
                              child: Text(
                                period,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: _ink),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _ReportFooter extends StatelessWidget {
  const _ReportFooter();

  @override
  Widget build(BuildContext context) {
    return const SizedBox(
      height: 36,
      width: double.infinity,
      child: CustomPaint(painter: _FooterWavePainter()),
    );
  }
}

class _ReportCard extends StatelessWidget {
  const _ReportCard({required this.title, required this.icon, required this.child, this.trailing});

  final String title;
  final IconData icon;
  final Widget child;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0xFFF3E8DC)),
        boxShadow: const [BoxShadow(color: Color(0x0FF97316), blurRadius: 12, offset: Offset(0, 4))],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(icon, size: 18, color: _orange),
              const SizedBox(width: 8),
              Expanded(child: Text(title, style: GoogleFonts.poppins(fontSize: 15, fontWeight: FontWeight.w700, color: _ink))),
              if (trailing != null) Flexible(child: trailing!),
            ],
          ),
          const SizedBox(height: 12),
          child,
        ],
      ),
    );
  }
}

class _PeakBadge extends StatelessWidget {
  const _PeakBadge({required this.peak});

  final int peak;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(color: const Color(0xFFFFF7ED), borderRadius: BorderRadius.circular(999)),
      child: Text('Peak $peak', style: const TextStyle(color: _orangeDeep, fontSize: 11, fontWeight: FontWeight.w800)),
    );
  }
}

class _ArrivalBars extends StatelessWidget {
  const _ArrivalBars({required this.values, required this.labels});

  final List<double> values;
  final List<String> labels;

  @override
  Widget build(BuildContext context) {
    if (values.isEmpty || values.every((value) => value <= 0)) {
      return const Text('No arrivals in this period.', style: TextStyle(color: _muted, fontSize: 12.5));
    }
    final maxV = values.reduce(math.max);
    final step = values.length <= 16 ? 1 : (values.length / 8).ceil();
    final ticks = [maxV, maxV / 2, 0.0];
    return SizedBox(
      height: 180,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Column(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              for (final tick in ticks)
                Text(tick.round().toString(), style: const TextStyle(fontSize: 10, color: _muted)),
            ],
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Column(
              children: [
                Expanded(
                  child: Stack(
                    children: [
                      Column(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          for (var i = 0; i < 3; i++) const Divider(height: 1, color: Color(0xFFF1F5F9)),
                        ],
                      ),
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          for (final value in values)
                            Expanded(
                              child: Padding(
                                padding: const EdgeInsets.symmetric(horizontal: 1.5),
                                child: FractionallySizedBox(
                                  heightFactor: maxV <= 0 ? 0 : (value / maxV).clamp(0.0, 1.0),
                                  alignment: Alignment.bottomCenter,
                                  child: const DecoratedBox(
                                    decoration: BoxDecoration(
                                      borderRadius: BorderRadius.vertical(top: Radius.circular(5)),
                                      gradient: LinearGradient(
                                        begin: Alignment.bottomCenter,
                                        end: Alignment.topCenter,
                                        colors: [Color(0xFFFDBA74), Color(0xFFF97316)],
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 4),
                Row(
                  children: [
                    for (var i = 0; i < labels.length && i < values.length; i++)
                      Expanded(
                        child: Text(
                          i % step == 0 ? labels[i] : '',
                          textAlign: TextAlign.center,
                          maxLines: 1,
                          overflow: TextOverflow.clip,
                          style: const TextStyle(fontSize: 9, color: _muted),
                        ),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _HorizontalBars extends StatelessWidget {
  const _HorizontalBars({required this.rows, required this.empty});

  final List<({String label, int value})> rows;
  final String empty;

  @override
  Widget build(BuildContext context) {
    final visible = rows.where((row) => row.label.trim().isNotEmpty).toList();
    if (visible.isEmpty || visible.every((row) => row.value <= 0)) {
      return Text(empty, style: const TextStyle(color: _muted, fontSize: 12.5));
    }
    final maxV = visible.map((row) => row.value).reduce(math.max);
    return Column(
      children: [
        for (final row in visible)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Row(
              children: [
                SizedBox(
                  width: 92,
                  child: Text(row.label, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: _ink)),
                ),
                Expanded(
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(999),
                    child: SizedBox(
                      height: 10,
                      child: Stack(
                        children: [
                          const ColoredBox(color: Color(0xFFF3F4F6)),
                          FractionallySizedBox(
                            widthFactor: maxV <= 0 ? 0 : (row.value / maxV).clamp(0.0, 1.0),
                            child: const DecoratedBox(
                              decoration: BoxDecoration(
                                gradient: LinearGradient(colors: [Color(0xFFFDBA74), Color(0xFFF97316)]),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                SizedBox(
                  width: 36,
                  child: Text('${row.value}', textAlign: TextAlign.right, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w800, color: _ink)),
                ),
              ],
            ),
          ),
      ],
    );
  }
}

class _GenderBars extends StatelessWidget {
  const _GenderBars({required this.male, required this.female, required this.others, required this.total});

  final int male;
  final int female;
  final int others;
  final int total;

  @override
  Widget build(BuildContext context) {
    if (total <= 0) {
      return const Text('No gender counts in this period.', style: TextStyle(color: _muted, fontSize: 12.5));
    }
    final rows = [
      (icon: Icons.male_rounded, label: 'Male', value: male),
      (icon: Icons.female_rounded, label: 'Female', value: female),
      (icon: Icons.more_horiz_rounded, label: 'Others', value: others),
    ];
    final maxV = rows.map((row) => row.value).reduce(math.max);
    return Column(
      children: [
        for (final row in rows)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Row(
              children: [
                Icon(row.icon, size: 18, color: _orange),
                const SizedBox(width: 6),
                SizedBox(width: 58, child: Text(row.label, style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600))),
                Expanded(
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(999),
                    child: SizedBox(
                      height: 10,
                      child: Stack(
                        children: [
                          const ColoredBox(color: Color(0xFFF3F4F6)),
                          FractionallySizedBox(
                            widthFactor: maxV <= 0 ? 0 : (row.value / maxV).clamp(0.0, 1.0),
                            child: const DecoratedBox(
                              decoration: BoxDecoration(
                                gradient: LinearGradient(colors: [Color(0xFFFDBA74), Color(0xFFF97316)]),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  '${row.value}  ${total == 0 ? 0 : (row.value / total * 100).round()}%',
                  style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w800, color: _ink),
                ),
              ],
            ),
          ),
      ],
    );
  }
}

class _AgeLegend extends StatelessWidget {
  const _AgeLegend();

  @override
  Widget build(BuildContext context) {
    const items = [
      (Color(0xFFF97316), 'Male'),
      (Color(0xFF3B82F6), 'Female'),
      (Color(0xFF22C55E), 'Others'),
    ];
    return Wrap(
      spacing: 8,
      runSpacing: 4,
      alignment: WrapAlignment.end,
      children: [
        for (final item in items)
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(width: 10, height: 10, decoration: BoxDecoration(color: item.$1, borderRadius: BorderRadius.circular(2))),
              const SizedBox(width: 4),
              Text(item.$2, style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: _muted)),
            ],
          ),
      ],
    );
  }
}

class _AgeByGenderBars extends StatelessWidget {
  const _AgeByGenderBars({required this.series});

  final List<({String label, int male, int female, int others})> series;

  @override
  Widget build(BuildContext context) {
    final rows = series.isEmpty
        ? const <({String label, int male, int female, int others})>[
            (label: '0-17', male: 0, female: 0, others: 0),
            (label: '18-24', male: 0, female: 0, others: 0),
            (label: '25-34', male: 0, female: 0, others: 0),
            (label: '35-44', male: 0, female: 0, others: 0),
            (label: '45-54', male: 0, female: 0, others: 0),
            (label: '55+', male: 0, female: 0, others: 0),
          ]
        : series;
    var maxV = 0;
    for (final row in rows) {
      for (final value in [row.male, row.female, row.others]) {
        if (value > maxV) maxV = value;
      }
    }
    if (maxV == 0) {
      return const Text(
        'No age-range data for this period. Age is counted only when a birth date is on the check-in or the tourist profile.',
        style: TextStyle(color: _muted, fontSize: 12.5, height: 1.35),
      );
    }
    return Column(
      children: [
        for (final row in rows)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                SizedBox(
                  width: 52,
                  child: Text(row.label, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: _ink)),
                ),
                Expanded(
                  child: Column(
                    children: [
                      _GenderBar(value: row.male, maxValue: maxV, colors: const [Color(0xFFFDBA74), Color(0xFFF97316)]),
                      const SizedBox(height: 3),
                      _GenderBar(value: row.female, maxValue: maxV, colors: const [Color(0xFF93C5FD), Color(0xFF3B82F6)]),
                      const SizedBox(height: 3),
                      _GenderBar(value: row.others, maxValue: maxV, colors: const [Color(0xFF86EFAC), Color(0xFF22C55E)]),
                    ],
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }
}

class _GenderBar extends StatelessWidget {
  const _GenderBar({required this.value, required this.maxValue, required this.colors});

  final int value;
  final int maxValue;
  final List<Color> colors;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final track = constraints.maxWidth;
        final span = maxValue <= 0 ? 0.0 : track * (value / maxValue);
        final barWidth = value <= 0 ? 0.0 : span.clamp(0.0, track);
        return SizedBox(
          height: 16,
          child: Stack(
            children: [
              CustomPaint(size: Size(track, 16), painter: const _GridPainter()),
              if (barWidth > 0)
                Align(
                  alignment: Alignment.centerLeft,
                  child: Container(
                    width: barWidth,
                    height: 10,
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(999),
                      gradient: LinearGradient(colors: colors),
                    ),
                  ),
                ),
              Positioned(
                left: value <= 0 ? 0 : (barWidth + 4).clamp(0, math.max(0, track - 28)),
                top: 0,
                child: Text(
                  '$value',
                  style: const TextStyle(fontSize: 10, fontWeight: FontWeight.w700, color: _ink, height: 1.5),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _GridPainter extends CustomPainter {
  const _GridPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = const Color(0xFFE5E7EB)
      ..strokeWidth = 1;
    for (var i = 0; i <= 4; i++) {
      final x = size.width * i / 4;
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), paint);
    }
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

class _ResidenceBars extends StatelessWidget {
  const _ResidenceBars({required this.local, required this.foreign});

  final int local;
  final int foreign;

  @override
  Widget build(BuildContext context) {
    if (local <= 0 && foreign <= 0) {
      return const Text('No residence counts in this period.', style: TextStyle(color: _muted, fontSize: 12.5));
    }
    final maxV = math.max(local, foreign);
    return Column(
      children: [
        _NamedBar(
          label: 'Local',
          value: local,
          maxValue: maxV,
          colors: const [Color(0xFFEA580C), Color(0xFFC2410C)],
        ),
        const SizedBox(height: 12),
        _NamedBar(
          label: 'Foreign',
          value: foreign,
          maxValue: maxV,
          colors: const [Color(0xFFFDBA74), Color(0xFFF97316)],
        ),
      ],
    );
  }
}

class _NamedBar extends StatelessWidget {
  const _NamedBar({required this.label, required this.value, required this.maxValue, required this.colors});

  final String label;
  final int value;
  final int maxValue;
  final List<Color> colors;

  @override
  Widget build(BuildContext context) {
    final factor = maxValue <= 0 || value <= 0 ? 0.0 : (value / maxValue).clamp(0.0, 1.0);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: _ink)),
        const SizedBox(height: 4),
        Row(
          children: [
            Expanded(
              child: ClipRRect(
                borderRadius: BorderRadius.circular(999),
                child: SizedBox(
                  height: 12,
                  child: Stack(
                    children: [
                      const ColoredBox(color: Color(0xFFF3F4F6)),
                      if (factor > 0)
                        FractionallySizedBox(
                          widthFactor: factor,
                          child: DecoratedBox(
                            decoration: BoxDecoration(gradient: LinearGradient(colors: colors)),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
            const SizedBox(width: 8),
            Text('$value', style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w800, color: _ink)),
          ],
        ),
      ],
    );
  }
}

class _SpotBars extends StatelessWidget {
  const _SpotBars({required this.spots});

  final List<({String name, int count})> spots;

  @override
  Widget build(BuildContext context) {
    final rows = [
      for (final spot in spots)
        if (_cleanName(spot.name).isNotEmpty) (name: _cleanName(spot.name), count: spot.count),
    ]..sort((a, b) => b.count.compareTo(a.count));
    if (rows.isEmpty || rows.every((row) => row.count <= 0)) {
      return const Text('No spot check-ins in this period.', style: TextStyle(color: _muted, fontSize: 12.5));
    }
    final maxV = rows.map((row) => row.count).reduce(math.max);
    return Column(
      children: [
        for (final row in rows.take(8))
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                SizedBox(
                  width: 120,
                  child: Text(
                    row.name,
                    softWrap: true,
                    style: GoogleFonts.poppins(fontSize: 11.5, fontWeight: FontWeight.w600, color: _ink, height: 1.25),
                  ),
                ),
                Expanded(
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(999),
                    child: SizedBox(
                      height: 10,
                      child: Stack(
                        children: [
                          const ColoredBox(color: Color(0xFFF3F4F6)),
                          if (row.count > 0 && maxV > 0)
                            FractionallySizedBox(
                              widthFactor: (row.count / maxV).clamp(0.0, 1.0),
                              child: const DecoratedBox(
                                decoration: BoxDecoration(
                                  gradient: LinearGradient(colors: [Color(0xFFFDBA74), Color(0xFFF97316)]),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                SizedBox(
                  width: 32,
                  child: Text(
                    '${row.count}',
                    textAlign: TextAlign.right,
                    style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w800, color: _ink),
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }
}

class _RecommendationTile extends StatelessWidget {
  const _RecommendationTile({required this.note});

  final AnalyticsGraphNote note;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(10, 10, 12, 10),
      decoration: BoxDecoration(
        color: const Color(0xFFFFF7ED),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFFFED7AA)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 22,
            height: 22,
            decoration: const BoxDecoration(color: _orange, shape: BoxShape.circle),
            child: const Icon(Icons.check_rounded, size: 14, color: Colors.white),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(note.title, style: GoogleFonts.poppins(fontSize: 13, fontWeight: FontWeight.w700, color: _ink, height: 1.3)),
                const SizedBox(height: 2),
                Text(note.detail, style: GoogleFonts.poppins(fontSize: 12, height: 1.35, color: _muted)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _HeaderWavePainter extends CustomPainter {
  const _HeaderWavePainter();

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..color = const Color(0xFFFFF7ED);
    final path = Path()
      ..moveTo(0, 0)
      ..lineTo(0, size.height * 0.45)
      ..quadraticBezierTo(size.width * 0.35, size.height * 0.95, size.width * 0.7, size.height * 0.4)
      ..quadraticBezierTo(size.width * 0.85, size.height * 0.15, size.width, size.height * 0.35)
      ..lineTo(size.width, 0)
      ..close();
    canvas.drawPath(path, paint);
    final accent = Paint()..color = const Color(0x33F97316);
    final wave = Path()
      ..moveTo(0, size.height * 0.2)
      ..quadraticBezierTo(size.width * 0.4, size.height * 0.7, size.width, size.height * 0.15)
      ..lineTo(size.width, 0)
      ..lineTo(0, 0)
      ..close();
    canvas.drawPath(wave, accent);
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

class _FooterWavePainter extends CustomPainter {
  const _FooterWavePainter();

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..color = const Color(0xFFFFF7ED);
    final path = Path()
      ..moveTo(0, size.height)
      ..lineTo(0, size.height * 0.45)
      ..quadraticBezierTo(size.width * 0.3, 0, size.width * 0.62, size.height * 0.4)
      ..quadraticBezierTo(size.width * 0.82, size.height * 0.7, size.width, size.height * 0.2)
      ..lineTo(size.width, size.height)
      ..close();
    canvas.drawPath(path, paint);
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

String _cleanName(String raw) {
  return raw
      .replaceAll('\uFFFD', '')
      .replaceAll(RegExp(r'[\u0000-\u001F]'), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
}

/// Period line for the report header. Uses the filter already chosen on the chart.
String tourismReportPeriodLabel(String range, [DateTime? now]) {
  final window = manilaRangeForFilter(range, now ?? DateTime.now());
  final start = window.startDate;
  final end = window.endDateInclusive;
  String day(DateTime date) => '${date.day} ${_months[date.month - 1]} ${date.year}';
  if (start.year == end.year && start.month == end.month && start.day == end.day) {
    return '$range · ${day(start)}';
  }
  return '$range · ${day(start)} – ${day(end)}';
}

const _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
