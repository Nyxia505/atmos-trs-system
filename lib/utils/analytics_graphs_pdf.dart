import 'dart:math' as math;
import 'dart:typed_data';

import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';

/// One series on a printed chart. Values line up with [AnalyticsGraphChart.labels].
class AnalyticsGraphSeries {
  const AnalyticsGraphSeries(this.label, this.values);

  final String label;
  final List<double> values;
}

/// One chart already shown on a dashboard.
class AnalyticsGraphChart {
  const AnalyticsGraphChart({
    required this.title,
    this.subtitle = '',
    required this.labels,
    required this.series,
    this.suffix = '',
  });

  final String title;
  final String subtitle;
  final List<String> labels;
  final List<AnalyticsGraphSeries> series;
  final String suffix;
}

class AnalyticsGraphNote {
  const AnalyticsGraphNote(this.title, this.detail);

  final String title;
  final String detail;
}

/// Print payload for the charts on one screen.
class AnalyticsGraphsPrint {
  const AnalyticsGraphsPrint({
    required this.scope,
    required this.period,
    required this.charts,
    this.recommendations = const [],
    required this.fileName,
  });

  final String scope;
  final String period;
  final List<AnalyticsGraphChart> charts;
  final List<AnalyticsGraphNote> recommendations;
  final String fileName;
}

const _seriesColors = <PdfColor>[
  PdfColors.orange,
  PdfColor.fromInt(0xFF2563EB),
  PdfColor.fromInt(0xFF16A34A),
  PdfColor.fromInt(0xFF7C3AED),
  PdfColor.fromInt(0xFFDB2777),
];

/// Builds the graph PDF. Does not open a dialog.
Future<Uint8List> buildAnalyticsGraphsPdf(AnalyticsGraphsPrint data) async {
  final doc = pw.Document();
  doc.addPage(
    pw.MultiPage(
      pageFormat: PdfPageFormat.a4,
      margin: const pw.EdgeInsets.fromLTRB(36, 32, 36, 40),
      footer: (context) => pw.Align(
        alignment: pw.Alignment.centerRight,
        child: pw.Text(
          'Page ${context.pageNumber} of ${context.pagesCount}',
          style: const pw.TextStyle(fontSize: 9, color: PdfColors.grey600),
        ),
      ),
      build: (context) => [
        pw.Text(
          'ATMOS TRS',
          style: pw.TextStyle(fontSize: 11, fontWeight: pw.FontWeight.bold, color: PdfColors.orange800),
        ),
        pw.SizedBox(height: 4),
        pw.Text(
          data.scope,
          style: pw.TextStyle(fontSize: 16, fontWeight: pw.FontWeight.bold),
        ),
        pw.SizedBox(height: 2),
        pw.Text(data.period, style: const pw.TextStyle(fontSize: 11, color: PdfColors.grey700)),
        for (final chart in data.charts) ...[
          pw.SizedBox(height: 14),
          _chartBlock(chart),
        ],
        if (data.recommendations.isNotEmpty) ...[
          pw.SizedBox(height: 16),
          pw.Text(
            'Recommendations',
            style: pw.TextStyle(fontSize: 13, fontWeight: pw.FontWeight.bold),
          ),
          pw.SizedBox(height: 6),
          for (final note in data.recommendations)
            pw.Padding(
              padding: const pw.EdgeInsets.only(bottom: 6),
              child: pw.Column(
                crossAxisAlignment: pw.CrossAxisAlignment.start,
                children: [
                  pw.Text(note.title, style: pw.TextStyle(fontSize: 10, fontWeight: pw.FontWeight.bold)),
                  pw.Text(note.detail, style: const pw.TextStyle(fontSize: 9, color: PdfColors.grey800)),
                ],
              ),
            ),
        ],
      ],
    ),
  );
  return doc.save();
}

/// Opens the same print dialog used for spot QR posters.
Future<void> printAnalyticsGraphs(AnalyticsGraphsPrint data) async {
  final bytes = await buildAnalyticsGraphsPdf(data);
  await Printing.layoutPdf(
    onLayout: (PdfPageFormat format) async => bytes,
    name: data.fileName,
  );
}

String analyticsGraphFileName(String scope) {
  final safe = scope.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), '_').replaceAll(RegExp(r'^_|_$'), '');
  final slug = safe.isEmpty ? 'graphs' : safe;
  return 'ATMOS-graphs-$slug.pdf';
}

pw.Widget _chartBlock(AnalyticsGraphChart chart) {
  final labels = chart.labels;
  final series = [
    for (final item in chart.series)
      AnalyticsGraphSeries(
        item.label,
        [
          for (var i = 0; i < labels.length; i++) i < item.values.length ? item.values[i] : 0,
        ],
      ),
  ];
  final total = series.fold<double>(0, (sum, item) => sum + item.values.fold<double>(0, (s, v) => s + v));
  return pw.Container(
    padding: const pw.EdgeInsets.all(8),
    decoration: pw.BoxDecoration(
      border: pw.Border.all(color: PdfColors.grey300),
      borderRadius: pw.BorderRadius.circular(4),
    ),
    child: pw.Column(
      crossAxisAlignment: pw.CrossAxisAlignment.start,
      children: [
        pw.Text(chart.title, style: pw.TextStyle(fontSize: 11, fontWeight: pw.FontWeight.bold)),
        if (chart.subtitle.isNotEmpty)
          pw.Text(chart.subtitle, style: const pw.TextStyle(fontSize: 8, color: PdfColors.grey700)),
        pw.SizedBox(height: 6),
        if (labels.isEmpty || series.isEmpty || total == 0)
          pw.Text('No data recorded for this chart.', style: const pw.TextStyle(fontSize: 9, color: PdfColors.grey600))
        else if (labels.length > 8 && series.length == 1)
          _columns(labels, series.first.values, chart.suffix)
        else
          _rows(labels, series, chart.suffix),
      ],
    ),
  );
}

pw.Widget _columns(List<String> labels, List<double> values, String suffix) {
  final maxV = values.fold<double>(0, math.max);
  final step = labels.length <= 16 ? 1 : (labels.length / 8).ceil();
  return pw.Column(
    crossAxisAlignment: pw.CrossAxisAlignment.start,
    children: [
      pw.SizedBox(
        height: 90,
        child: pw.Row(
          crossAxisAlignment: pw.CrossAxisAlignment.end,
          children: [
            for (final value in values)
              pw.Expanded(
                child: pw.Container(
                  margin: const pw.EdgeInsets.symmetric(horizontal: 1),
                  height: maxV <= 0 ? 0 : 86 * (value / maxV),
                  color: PdfColors.orange,
                ),
              ),
          ],
        ),
      ),
      pw.SizedBox(height: 3),
      pw.Row(
        children: [
          for (var i = 0; i < labels.length; i++)
            pw.Expanded(
              child: pw.Text(
                i % step == 0 ? labels[i] : '',
                textAlign: pw.TextAlign.center,
                style: const pw.TextStyle(fontSize: 6, color: PdfColors.grey700),
              ),
            ),
        ],
      ),
      pw.SizedBox(height: 2),
      pw.Text(
        'Peak ${_format(values.reduce(math.max), suffix)}',
        style: const pw.TextStyle(fontSize: 8, color: PdfColors.grey700),
      ),
    ],
  );
}

pw.Widget _rows(List<String> labels, List<AnalyticsGraphSeries> series, String suffix) {
  var maxV = 0.0;
  for (final item in series) {
    for (final value in item.values) {
      if (value > maxV) maxV = value;
    }
  }
  return pw.Column(
    crossAxisAlignment: pw.CrossAxisAlignment.start,
    children: [
      if (series.length > 1)
        pw.Wrap(
          spacing: 8,
          children: [
            for (var s = 0; s < series.length; s++)
              pw.Row(
                mainAxisSize: pw.MainAxisSize.min,
                children: [
                  pw.Container(width: 8, height: 8, color: _seriesColors[s % _seriesColors.length]),
                  pw.SizedBox(width: 3),
                  pw.Text(series[s].label, style: const pw.TextStyle(fontSize: 8)),
                ],
              ),
          ],
        ),
      pw.SizedBox(height: 4),
      for (var i = 0; i < labels.length; i++)
        pw.Padding(
          padding: const pw.EdgeInsets.only(bottom: 3),
          child: pw.Column(
            crossAxisAlignment: pw.CrossAxisAlignment.start,
            children: [
              pw.Row(
                children: [
                  pw.Expanded(
                    flex: 3,
                    child: pw.Text(labels[i], style: const pw.TextStyle(fontSize: 8)),
                  ),
                  pw.Text(
                    series.length == 1 ? _format(series.first.values[i], suffix) : '',
                    style: const pw.TextStyle(fontSize: 8),
                  ),
                ],
              ),
              for (var s = 0; s < series.length; s++)
                pw.Padding(
                  padding: const pw.EdgeInsets.only(top: 1),
                  child: pw.Row(
                    children: [
                      pw.Container(
                        width: 220 * (maxV <= 0 ? 0.0 : (series[s].values[i] / maxV)).clamp(0.0, 1.0),
                        height: 7,
                        color: _seriesColors[s % _seriesColors.length],
                      ),
                      if (series.length > 1) ...[
                        pw.SizedBox(width: 4),
                        pw.Text(
                          _format(series[s].values[i], suffix),
                          style: const pw.TextStyle(fontSize: 7),
                        ),
                      ],
                    ],
                  ),
                ),
            ],
          ),
        ),
    ],
  );
}

String _format(double value, String suffix) {
  final shown = value == value.roundToDouble() ? value.toStringAsFixed(0) : value.toStringAsFixed(1);
  if (suffix.isEmpty) return shown;
  return suffix == '₱' ? '₱$shown' : '$shown$suffix';
}
