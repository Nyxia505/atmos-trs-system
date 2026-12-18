import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/services.dart' show rootBundle;
import 'package:image/image.dart' as img;
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import 'package:atmos_trs_system/config/supabase_report_templates_config.dart';
import 'package:atmos_trs_system/utils/dot_report_letterhead.dart';
import 'package:atmos_trs_system/utils/dot_report_preview.dart';

const _kFontRegularAsset = 'assets/fonts/noto_sans/NotoSans-Regular.ttf';
const _kFontBoldAsset = 'assets/fonts/noto_sans/NotoSans-Bold.ttf';
const _kLogoAsset = 'assets/images/asenso_misamis_occidental_circular_logo.png';
const _kSealAsset = 'assets/images/misamis_occidental_official_seal.png';
const _kTourismMarkAsset = 'assets/images/tourism logo.png';

final _kAccent = PdfColor.fromHex('#EA580C');
final _kAccentSoft = PdfColor.fromHex('#FFF7ED');
final _kAccentLine = PdfColor.fromHex('#FDBA74');
final _kInk = PdfColor.fromHex('#0F172A');
final _kMuted = PdfColor.fromHex('#64748B');
final _kBorder = PdfColor.fromHex('#E2E8F0');
final _kZebra = PdfColor.fromHex('#F8FAFC');
final _kGapBg = PdfColor.fromHex('#FFFBEB');
final _kGapLine = PdfColor.fromHex('#F59E0B');

/// Bond paper sizes LGU offices print on (PH short = US Letter, long = 8.5 × 13 in).
enum DotPdfPaperSize { a4, short, long }

extension DotPdfPaperSizeX on DotPdfPaperSize {
  String get label => switch (this) {
        DotPdfPaperSize.a4 => 'A4',
        DotPdfPaperSize.short => 'Short',
        DotPdfPaperSize.long => 'Long',
      };

  String get dimensionsLabel => switch (this) {
        DotPdfPaperSize.a4 => '210 × 297 mm',
        DotPdfPaperSize.short => '8.5 × 11 in',
        DotPdfPaperSize.long => '8.5 × 13 in',
      };

  PdfPageFormat get pageFormat => switch (this) {
        DotPdfPaperSize.a4 => PdfPageFormat.a4,
        DotPdfPaperSize.short => PdfPageFormat.letter,
        DotPdfPaperSize.long =>
          const PdfPageFormat(8.5 * PdfPageFormat.inch, 13 * PdfPageFormat.inch),
      };

  static DotPdfPaperSize fromName(String? name) => DotPdfPaperSize.values
      .firstWhere((p) => p.name == name, orElse: () => DotPdfPaperSize.a4);
}

/// Latest establishment sign-off printed under DAE-family PDFs.
class DotPdfSignOff {
  const DotPdfSignOff({
    required this.label,
    required this.name,
    required this.position,
    required this.action,
    this.signedAt,
    this.signaturePng,
  });

  /// Formal title under the signature on establishment DAE reports.
  ///
  /// Audit / Sign-to-Save may store a different job title (e.g. "Head of Hotel");
  /// report generation maps only this printed designation to [designatedManagerTitle].
  static const designatedManagerTitle = 'Manager';

  /// e.g. "Hotel Name · October 2026".
  final String label;
  final String name;
  final String position;
  final String action;
  final DateTime? signedAt;
  final Uint8List? signaturePng;
}

/// Printed signatory line (e.g. CUS "Name of Tourism Officer" / "Mayor").
class DotPdfSignatory {
  const DotPdfSignatory({
    required this.role,
    this.name = '',
    this.caption = '',
    this.signaturePng,
  });

  final String role;

  /// Blank prints an empty line to sign by hand.
  final String name;

  /// e.g. "Prepared by". Empty keeps the older CUS line (name, then role).
  final String caption;

  /// Drawn signature printed above [name].
  final Uint8List? signaturePng;
}

pw.Font? _cachedRegular;
pw.Font? _cachedBold;
pw.MemoryImage? _cachedLogo;
pw.MemoryImage? _cachedSeal;
pw.MemoryImage? _cachedTourismMark;

Future<(pw.Font, pw.Font)?> _loadFonts() async {
  if (_cachedRegular != null && _cachedBold != null) {
    return (_cachedRegular!, _cachedBold!);
  }
  try {
    final regular = await rootBundle.load(_kFontRegularAsset);
    final bold = await rootBundle.load(_kFontBoldAsset);
    _cachedRegular = pw.Font.ttf(regular);
    _cachedBold = pw.Font.ttf(bold);
    return (_cachedRegular!, _cachedBold!);
  } catch (_) {
    return null;
  }
}

Future<pw.MemoryImage?> _loadLogo() async {
  if (_cachedLogo != null) return _cachedLogo;
  return _cachedLogo = await _loadPdfImage(_kLogoAsset);
}

Future<pw.MemoryImage?> _loadSeal() async {
  if (_cachedSeal != null) return _cachedSeal;
  return _cachedSeal = await _loadPdfImage(_kSealAsset);
}

Future<pw.MemoryImage?> _loadTourismMark() async {
  if (_cachedTourismMark != null) return _cachedTourismMark;
  return _cachedTourismMark = await _loadPdfImage(_kTourismMarkAsset);
}

Future<pw.MemoryImage?> _loadPdfImage(String asset) async {
  try {
    final data = await rootBundle.load(asset);
    return pw.MemoryImage(data.buffer.asUint8List());
  } catch (_) {
    return null;
  }
}

/// Built-in Helvetica only covers Latin-1; used when the embedded font is unavailable.
String _asciiSafe(String s) {
  const map = {
    '—': '-',
    '–': '-',
    '‒': '-',
    '−': '-',
    '’': "'",
    '‘': "'",
    '“': '"',
    '”': '"',
    '•': '-',
    '→': '->',
    '…': '...',
    '₱': 'PHP ',
    '\u00A0': ' ',
  };
  final b = StringBuffer();
  for (final rune in s.runes) {
    final ch = String.fromCharCode(rune);
    final mapped = map[ch];
    if (mapped != null) {
      b.write(mapped);
    } else if (rune <= 0xFF) {
      b.write(ch);
    } else {
      b.write('?');
    }
  }
  return b.toString();
}

/// Noto Sans has no arrow / dingbat / emoji glyphs; swap the ones report text uses.
String _notoSafe(String s) {
  const map = {
    '→': '->',
    '←': '<-',
    '⇒': '=>',
    '↑': '^',
    '↓': 'v',
    '✓': 'Yes',
    '✔': 'Yes',
    '✗': 'No',
    '✕': 'x',
    '★': '*',
  };
  final b = StringBuffer();
  for (final rune in s.runes) {
    final ch = String.fromCharCode(rune);
    final mapped = map[ch];
    if (mapped != null) {
      b.write(mapped);
    } else if (rune > 0xFFFF || (rune >= 0x2190 && rune <= 0x27BF)) {
      continue;
    } else {
      b.write(ch);
    }
  }
  return b.toString();
}

const _kMonths = [
  'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
  'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
];

String _fmtDate(DateTime d) => '${_kMonths[d.month - 1]} ${d.day}, ${d.year}';

String _fmtDateTime(DateTime d) {
  final h12 = d.hour % 12 == 0 ? 12 : d.hour % 12;
  final mm = d.minute.toString().padLeft(2, '0');
  return '${_fmtDate(d)}, $h12:$mm ${d.hour < 12 ? 'AM' : 'PM'}';
}

final _numericCell = RegExp(r'^[-+]?[\d,]+(\.\d+)?%?$');

bool _isPlaceholder(String v) {
  final t = v.trim();
  return t.isEmpty || t == '—' || t == '–' || t == '-' || t == 'n/a';
}

double _letterheadFontSize(DotReportLetterhead head, int index) {
  if (!head.governmentSeals) {
    if (index == 0) return 13;
    return 8;
  }
  if (index == 0) return 8;
  if (index == 1) return 8.5;
  if (index == 2) return 11;
  return 8;
}

bool _letterheadBold(DotReportLetterhead head, int index) {
  if (!head.governmentSeals) return index == 0;
  return index == 1 || index == 2;
}

/// Builds a printable PDF from the same preview table used in Analytics.
///
/// [additionalTables] is for multi-section OPTACA summaries (Events,
/// Announcements, Matrix Fares). Official VAR / DAE exports leave it empty
/// so their page layout is unchanged.
Future<Uint8List> buildDotReportPdfBytes({
  required DotFormCatalogEntry form,
  required DotReportPreviewTable preview,
  required String scopeLabel,
  required DateTime startDate,
  required DateTime endDate,
  DotPdfPaperSize paperSize = DotPdfPaperSize.a4,
  List<DotReportPreviewTable> additionalTables = const [],
  List<DotPdfSignOff> signOffs = const [],
  List<String> unsignedLabels = const [],
  List<DotPdfSignatory> signatories = const [],
  DotReportLetterhead? letterhead,
  bool landscape = false,
  bool? paginateTables,
}) async {
  final fonts = await _loadFonts();
  final logo = await _loadLogo();
  final seal = letterhead?.governmentSeals == true ? await _loadSeal() : null;
  final tourismMark =
      letterhead?.governmentSeals == true ? await _loadTourismMark() : null;
  final t = fonts == null ? _asciiSafe : _notoSafe;
  final fromLetterhead = letterhead == null
      ? const <DotPdfSignatory>[]
      : <DotPdfSignatory>[
          for (final s in letterhead.signatories)
            if (s.showOnPdf)
              DotPdfSignatory(
                caption: s.caption,
                role: s.role,
                name: s.name,
                signaturePng: s.signaturePng,
              ),
        ];
  // Letterhead signatories win. An empty letterhead list keeps [signatories]
  // so provincial CUS can still pass Tourism Officer / Mayor.
  final signatoryLines =
      fromLetterhead.isNotEmpty ? fromLetterhead : signatories;

  final doc = pw.Document(
    title: t(form.displayLabel),
    author: 'ATMOS TRS',
    subject: t('$scopeLabel — DOT report'),
    theme: fonts == null
        ? null
        : pw.ThemeData.withFont(base: fonts.$1, bold: fonts.$2),
  );

  final generatedAt = DateTime.now();
  final periodLine = '${_fmtDate(startDate)} – ${_fmtDate(endDate)}';
  final sections = [preview, ...additionalTables];
  final showSectionTitles = additionalTables.isNotEmpty;
  // Portal summaries use softer header wrapping. Official VAR / DAE keep
  // their column widths. Both are one Table so rows continue onto later pages.
  final splitTables = paginateTables ?? showSectionTitles;
  final isVar2 = form.reportType == DotReportType.var2VisitorRecord;

  /// Header wrap for A4 portrait. Never stacks every word on its own line
  /// (that made "PH Region of Residence" read vertically).
  String headerLines(String text, {required int col}) {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return trimmed;
    // First / label column: keep the full phrase on one horizontal line.
    if (col == 0) return trimmed;
    // Compact tokens (months like 2026-11, short codes).
    if (trimmed.length <= 10 || RegExp(r'^\d{4}-\d{2}$').hasMatch(trimmed)) {
      return trimmed;
    }
    final parts = trimmed.split(RegExp(r'\s+'));
    if (parts.length <= 1) return trimmed;
    // Prefer a single line when the phrase is short enough for numeric cols.
    if (trimmed.length <= 16) return trimmed;
    // Two-line wrap at a word boundary only (e.g. "Total Arrivals").
    if (parts.length == 2) return '${parts[0]}\n${parts[1]}';
    if (trimmed.length <= 24) return trimmed;
    final mid = (parts.length / 2).ceil();
    return '${parts.sublist(0, mid).join(' ')}\n${parts.sublist(mid).join(' ')}';
  }

  /// Portal tables wrap headers onto two lines so 7-column event / fare
  /// headers stay readable without stacking every word.
  String headerLinesSoft(String text) {
    final value = text.trim();
    if (value.length <= 16) return value;
    final slash = value.indexOf(' / ');
    if (slash > 0) {
      return '${value.substring(0, slash)}\n${value.substring(slash + 3)}';
    }
    final amp = value.indexOf(' & ');
    if (amp > 0) {
      return '${value.substring(0, amp)}\n${value.substring(amp + 3)}';
    }
    final parts = value.split(RegExp(r'\s+'));
    if (parts.length <= 2) return parts.join('\n');
    if (parts.length == 3) return '${parts[0]} ${parts[1]}\n${parts[2]}';
    final mid = (parts.length / 2).ceil();
    return '${parts.take(mid).join(' ')}\n${parts.skip(mid).join(' ')}';
  }

  int longestWord(String text) {
    var longest = 0;
    for (final word in text.split(RegExp(r'\s+'))) {
      if (word.length > longest) longest = word.length;
    }
    return longest;
  }

  pw.Widget buildTable(DotReportPreviewTable table) {
    final colCount = table.headers.length;
    if (colCount == 0) return pw.SizedBox();
    final allRows = [
      ...table.rows,
      if (table.footer != null) table.footer!,
    ];
    final numericCols = <int>{};
    final emptyCols = <int>{};
    for (var c = 0; c < colCount; c++) {
      var hasValue = false;
      var allNumeric = true;
      for (final r in allRows) {
        final v = c < r.length ? r[c] : '';
        if (_isPlaceholder(v)) continue;
        hasValue = true;
        if (!_numericCell.hasMatch(v.trim())) {
          allNumeric = false;
          break;
        }
      }
      if (!hasValue) {
        emptyCols.add(c);
      } else if (allNumeric && c > 0) {
        numericCols.add(c);
      }
    }

    // Portrait pages are narrower than the old landscape layout, so wide
    // forms use a smaller type size and tighter cell padding.
    final bodySize = colCount > 14
        ? 6.0
        : colCount > 10
            ? 6.5
            : colCount > 7
                ? 7.5
                : 8.5;
    final headSize = bodySize + 0.3;
    final cellPadH = colCount > 10 ? 2.0 : 4.0;

    pw.Widget cell(
      String text, {
      required int col,
      bool header = false,
      bool bold = false,
      PdfColor? color,
    }) {
      final alignCenter =
          header || numericCols.contains(col) || emptyCols.contains(col);
      final shown = header
          ? (splitTables
              ? headerLinesSoft(text)
              : headerLines(text, col: col))
          : text;
      final headerFont = !splitTables && col == 0 && header
          ? math.max(6.5, headSize - 0.4)
          : (header ? headSize : bodySize);
      return pw.Padding(
        padding: pw.EdgeInsets.symmetric(
          horizontal: !splitTables && col == 0
              ? math.max(2.0, cellPadH - 0.5)
              : cellPadH,
          vertical: header ? (splitTables ? 6 : 5) : 3,
        ),
        child: pw.Text(
          t(shown),
          textAlign: alignCenter ? pw.TextAlign.center : pw.TextAlign.left,
          maxLines: !splitTables && header && col == 0 ? 1 : 3,
          style: pw.TextStyle(
            fontSize: headerFont,
            fontWeight:
                header || bold ? pw.FontWeight.bold : pw.FontWeight.normal,
            color: color ?? _kInk,
          ),
        ),
      );
    }

    List<String> padRow(List<String> r) => [
          for (var c = 0; c < colCount; c++) c < r.length ? r[c] : '',
        ];

    double flexFor(int c) {
      final h = table.headers[c].toLowerCase();
      if (h.contains('destination') ||
          h.contains('announcement') ||
          h.contains('details')) {
        return 2.8;
      }
      if (h == 'event' || h.contains('starting')) return 2.2;
      if (h.contains('municipality') || h.contains('venue')) return 2.1;
      if (h.contains('transportation') || h.contains('date')) return 1.6;
      if (h.contains('estimated') || h.contains('travel time')) return 1.5;
      if (c == 0) return 2.6;
      if (numericCols.contains(c) || emptyCols.contains(c)) {
        return longestWord(table.headers[c]) >= 8 ? 1.7 : 1.15;
      }
      return 1.7;
    }

    // Widen the first (label) column so "PH Region of Residence" fits
    // horizontally on VAR / DAE portrait pages.
    final firstHeader = colCount > 0 ? table.headers.first : '';
    final firstFlex = firstHeader.toLowerCase().contains('region')
        ? 3.6
        : (firstHeader.length >= 18 ? 3.2 : 2.6);

    final columnWidths = <int, pw.TableColumnWidth>{
      for (var c = 0; c < colCount; c++)
        c: pw.FlexColumnWidth(
          splitTables
              ? flexFor(c)
              : (c == 0
                  ? firstFlex
                  : numericCols.contains(c) || emptyCols.contains(c)
                      ? (longestWord(table.headers[c]) >= 8 ? 1.55 : 1.1)
                      : 1.6),
        ),
    };

    if (table.rows.isEmpty) {
      return pw.Container(
        width: double.infinity,
        padding: const pw.EdgeInsets.all(12),
        decoration: pw.BoxDecoration(
          color: _kZebra,
          borderRadius: pw.BorderRadius.circular(6),
          border: pw.Border.all(color: _kBorder, width: 0.6),
        ),
        child: pw.Text(
          t('No data rows for this range.'),
          style: pw.TextStyle(fontSize: 9, color: _kMuted),
        ),
      );
    }

    // One Table (not a Column of Tables) so MultiPage can split rows and
    // repeat the orange header. TableHelper uses verticalAlignment.full,
    // which overflows 7-column fare rows off the page.
    if (splitTables) {
      return pw.Table(
        tableWidth: pw.TableWidth.max,
        defaultVerticalAlignment: pw.TableCellVerticalAlignment.middle,
        columnWidths: columnWidths,
        border: pw.TableBorder(
          horizontalInside: pw.BorderSide(color: _kBorder, width: 0.5),
          bottom: pw.BorderSide(color: _kBorder, width: 0.5),
          verticalInside: const pw.BorderSide(color: PdfColors.white, width: 0.9),
        ),
        children: [
          pw.TableRow(
            repeat: true,
            decoration: pw.BoxDecoration(color: _kAccent),
            children: [
              for (var c = 0; c < colCount; c++)
                cell(
                  table.headers[c],
                  col: c,
                  header: true,
                  color: PdfColors.white,
                ),
            ],
          ),
          for (var i = 0; i < table.rows.length; i++)
            pw.TableRow(
              decoration: i.isOdd ? pw.BoxDecoration(color: _kZebra) : null,
              children: [
                for (final (c, v) in padRow(table.rows[i]).indexed)
                  cell(v, col: c),
              ],
            ),
          if (table.footer != null)
            pw.TableRow(
              decoration: pw.BoxDecoration(
                color: _kAccentSoft,
                border: pw.Border(
                  top: pw.BorderSide(color: _kAccentLine, width: 1),
                ),
              ),
              children: [
                for (final (c, v) in padRow(table.footer!).indexed)
                  cell(v, col: c, bold: true),
              ],
            ),
        ],
      );
    }

    // One table, not a column of two tables. A column never reports that it
    // is finished, so a table taller than one page dies at TooManyPagesException.
    return pw.Table(
      tableWidth: pw.TableWidth.max,
      defaultVerticalAlignment: pw.TableCellVerticalAlignment.middle,
      columnWidths: columnWidths,
      border: pw.TableBorder(
        horizontalInside: pw.BorderSide(color: _kBorder, width: 0.5),
        verticalInside: isVar2
            ? pw.BorderSide(color: _kBorder, width: 0.5)
            : const pw.BorderSide(color: PdfColors.white, width: 0.9),
        bottom: pw.BorderSide(color: _kBorder, width: 0.5),
      ),
      children: [
        pw.TableRow(
          repeat: true,
          decoration: pw.BoxDecoration(color: _kAccent),
          children: [
            for (var c = 0; c < colCount; c++)
              cell(
                table.headers[c],
                col: c,
                header: true,
                color: PdfColors.white,
              ),
          ],
        ),
        for (var i = 0; i < table.rows.length; i++)
          pw.TableRow(
            decoration: i.isOdd ? pw.BoxDecoration(color: _kZebra) : null,
            children: [
              for (final (c, v) in padRow(table.rows[i]).indexed)
                cell(v, col: c),
            ],
          ),
        if (table.footer != null)
          pw.TableRow(
            decoration: pw.BoxDecoration(
              color: _kAccentSoft,
              border: pw.Border(
                top: pw.BorderSide(color: _kAccentLine, width: 1),
              ),
            ),
            children: [
              for (final (c, v) in padRow(table.footer!).indexed)
                cell(v, col: c, bold: true),
            ],
          ),
      ],
    );
  }

  pw.Widget sectionHeading(String title) {
    return pw.Padding(
      padding: const pw.EdgeInsets.only(bottom: 8),
      child: pw.Text(
        t(title.toUpperCase()),
        style: pw.TextStyle(
          fontSize: 9,
          color: _kMuted,
          fontWeight: pw.FontWeight.bold,
          letterSpacing: 0.6,
        ),
      ),
    );
  }

  pw.Widget metaItem(String label, String value) {
    return pw.Column(
      crossAxisAlignment: pw.CrossAxisAlignment.start,
      children: [
        pw.Text(
          t(label.toUpperCase()),
          style: pw.TextStyle(
            fontSize: 6.5,
            color: _kMuted,
            fontWeight: pw.FontWeight.bold,
            letterSpacing: 0.6,
          ),
        ),
        pw.SizedBox(height: 2),
        pw.Text(
          t(value),
          style: pw.TextStyle(
            fontSize: 9,
            color: _kInk,
            fontWeight: pw.FontWeight.bold,
          ),
        ),
      ],
    );
  }

  pw.Widget sealSlot(pw.MemoryImage? image) {
    return pw.Container(
      width: 48,
      height: 48,
      alignment: pw.Alignment.center,
      child: image == null
          ? pw.SizedBox(width: 48, height: 48)
          : pw.Image(image, fit: pw.BoxFit.contain),
    );
  }

  pw.Widget letterheadBlock(DotReportLetterhead head) {
    final lines = head.lines;
    final text = pw.Column(
      crossAxisAlignment: pw.CrossAxisAlignment.center,
      children: [
        for (var i = 0; i < lines.length; i++)
          pw.Padding(
            padding: const pw.EdgeInsets.only(bottom: 1),
            child: pw.Text(
              t(lines[i]),
              textAlign: pw.TextAlign.center,
              style: pw.TextStyle(
                fontSize: _letterheadFontSize(head, i),
                color: _kInk,
                fontWeight: _letterheadBold(head, i) ? pw.FontWeight.bold : pw.FontWeight.normal,
                letterSpacing: head.governmentSeals && i < 3 ? 0.4 : 0,
              ),
            ),
          ),
      ],
    );
    return pw.Column(
      crossAxisAlignment: pw.CrossAxisAlignment.stretch,
      children: [
        if (head.governmentSeals)
          pw.Row(
            crossAxisAlignment: pw.CrossAxisAlignment.center,
            children: [
              sealSlot(seal),
              pw.SizedBox(width: 8),
              pw.Expanded(child: text),
              pw.SizedBox(width: 8),
              sealSlot(tourismMark),
            ],
          )
        else
          text,
        pw.SizedBox(height: 6),
        pw.Container(height: 1.1, color: _kInk),
        pw.SizedBox(height: 8),
      ],
    );
  }

  pw.Widget firstPageHeader() {
    final head = letterhead;
    return pw.Column(
      crossAxisAlignment: pw.CrossAxisAlignment.stretch,
      children: [
        if (head != null) letterheadBlock(head),
        pw.Row(
          crossAxisAlignment: pw.CrossAxisAlignment.center,
          children: [
            if (head == null && logo != null) ...[
              pw.Container(
                width: 42,
                height: 42,
                child: pw.Image(logo, fit: pw.BoxFit.contain),
              ),
              pw.SizedBox(width: 10),
            ],
            pw.Expanded(
              child: pw.Column(
                crossAxisAlignment: pw.CrossAxisAlignment.start,
                children: [
                  if (head == null)
                    pw.Text(
                      t('ATMOS TRS  ·  DOT REPORT'),
                      style: pw.TextStyle(
                        fontSize: 7.5,
                        color: _kAccent,
                        fontWeight: pw.FontWeight.bold,
                        letterSpacing: 1.2,
                      ),
                    ),
                  if (head == null) pw.SizedBox(height: 2),
                  pw.Text(
                    t(form.displayLabel),
                    style: pw.TextStyle(
                      fontSize: head == null ? 17 : 14,
                      color: _kInk,
                      fontWeight: pw.FontWeight.bold,
                    ),
                  ),
                  if (form.subtitle.trim().isNotEmpty)
                    pw.Text(
                      t(form.subtitle),
                      style: pw.TextStyle(fontSize: 8.5, color: _kMuted),
                    ),
                ],
              ),
            ),
            pw.Container(
              padding:
                  const pw.EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              decoration: pw.BoxDecoration(
                color: _kAccentSoft,
                borderRadius: pw.BorderRadius.circular(10),
                border: pw.Border.all(color: _kAccentLine, width: 0.6),
              ),
              child: pw.Text(
                t(form.capabilityLabel),
                style: pw.TextStyle(
                  fontSize: 7.5,
                  color: _kAccent,
                  fontWeight: pw.FontWeight.bold,
                ),
              ),
            ),
          ],
        ),
        if (head == null) ...[
          pw.SizedBox(height: 10),
          pw.Container(height: 2, color: _kAccent),
        ],
        pw.SizedBox(height: 10),
        pw.Container(
          padding: const pw.EdgeInsets.symmetric(horizontal: 12, vertical: 9),
          decoration: pw.BoxDecoration(
            color: _kZebra,
            borderRadius: pw.BorderRadius.circular(6),
            border: pw.Border.all(color: _kBorder, width: 0.6),
          ),
          child: pw.Row(
            children: [
              pw.Expanded(flex: 3, child: metaItem('Reporting unit', scopeLabel)),
              pw.Expanded(flex: 3, child: metaItem('Reporting period', periodLine)),
              pw.Expanded(
                flex: 2,
                child: metaItem('Generated', _fmtDateTime(generatedAt)),
              ),
            ],
          ),
        ),
        pw.SizedBox(height: 8),
        pw.Text(
          t(preview.summaryLine),
          style: pw.TextStyle(fontSize: 9, color: _kMuted),
        ),
        pw.SizedBox(height: 10),
      ],
    );
  }

  pw.Widget continuationHeader() {
    final office = letterhead == null
        ? ''
        : (letterhead.governmentSeals && letterhead.lines.length >= 3
            ? letterhead.lines[2]
            : letterhead.lines.first);
    return pw.Container(
      margin: const pw.EdgeInsets.only(bottom: 10),
      padding: const pw.EdgeInsets.only(bottom: 4),
      decoration: pw.BoxDecoration(
        border: pw.Border(bottom: pw.BorderSide(color: _kAccent, width: 1)),
      ),
      child: pw.Row(
        children: [
          pw.Expanded(
            child: pw.Text(
              t(office.isEmpty ? form.displayLabel : '$office  ·  ${form.displayLabel}'),
              style: pw.TextStyle(
                fontSize: 9,
                color: _kInk,
                fontWeight: pw.FontWeight.bold,
              ),
            ),
          ),
          pw.Text(
            t('$scopeLabel  ·  $periodLine'),
            style: pw.TextStyle(fontSize: 8, color: _kMuted),
          ),
        ],
      ),
    );
  }

  pw.Widget signatoryRow() {
    return pw.Padding(
      padding: const pw.EdgeInsets.only(top: 8),
      child: pw.Row(
        mainAxisAlignment: pw.MainAxisAlignment.spaceAround,
        crossAxisAlignment: pw.CrossAxisAlignment.start,
        children: [
          for (final s in signatoryLines)
            pw.SizedBox(
              width: 180,
              child: pw.Column(
                crossAxisAlignment: pw.CrossAxisAlignment.center,
                children: [
                  if (s.caption.trim().isNotEmpty)
                    pw.Text(
                      t(s.caption),
                      textAlign: pw.TextAlign.center,
                      style: pw.TextStyle(fontSize: 8, color: _kMuted),
                    ),
                  if (s.signaturePng != null)
                    pw.Padding(
                      padding: const pw.EdgeInsets.only(top: 2, bottom: 1),
                      child: pw.ConstrainedBox(
                        constraints: const pw.BoxConstraints(
                          maxWidth: 162,
                          maxHeight: 36,
                        ),
                        child: pw.Image(
                          pw.MemoryImage(_trimSignaturePngForPdf(s.signaturePng!)),
                          fit: pw.BoxFit.contain,
                          alignment: pw.Alignment.bottomCenter,
                        ),
                      ),
                    )
                  else
                    pw.SizedBox(height: s.caption.trim().isEmpty ? 0 : 18),
                  pw.Container(
                    width: 168,
                    alignment: pw.Alignment.center,
                    decoration: pw.BoxDecoration(
                      border: pw.Border(
                        bottom: pw.BorderSide(color: _kInk, width: 0.8),
                      ),
                    ),
                    padding: const pw.EdgeInsets.only(bottom: 2),
                    child: pw.Text(
                      t(s.name.trim().isEmpty ? ' ' : s.name.trim().toUpperCase()),
                      textAlign: pw.TextAlign.center,
                      style: pw.TextStyle(
                        fontSize: 9.5,
                        color: _kInk,
                        fontWeight: pw.FontWeight.bold,
                      ),
                    ),
                  ),
                  pw.SizedBox(height: 3),
                  pw.Text(
                    t(s.role),
                    textAlign: pw.TextAlign.center,
                    style: pw.TextStyle(fontSize: 8.5, color: _kInk),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  // DAE-1A Manual Tally: clean manager block bottom-left on the last page.
  final isDae1aManual =
      form.id == 'dae1a_manual' || form.code.toUpperCase().contains('DAE-1A');
  final showDae1aSignOff =
      isDae1aManual && (signOffs.isNotEmpty || unsignedLabels.isNotEmpty);

  pw.Widget pageChromeFooter(pw.Context context) {
    return pw.Container(
      margin: const pw.EdgeInsets.only(top: 10),
      padding: const pw.EdgeInsets.only(top: 5),
      decoration: pw.BoxDecoration(
        border: pw.Border(top: pw.BorderSide(color: _kBorder, width: 0.6)),
      ),
      child: pw.Row(
        children: [
          pw.Expanded(
            child: pw.Text(
              t(
                'Generated by ATMOS TRS — best-effort fill from current data. '
                'Not a blank official template.',
              ),
              style: pw.TextStyle(fontSize: 7, color: _kMuted),
            ),
          ),
          pw.Text(
            t('Page ${context.pageNumber} of ${context.pagesCount}'),
            style: pw.TextStyle(
              fontSize: 7,
              color: _kMuted,
              fontWeight: pw.FontWeight.bold,
            ),
          ),
        ],
      ),
    );
  }

  pw.Widget preparedAndCertifiedSection() {
    return pw.Align(
      alignment: pw.Alignment.centerLeft,
      child: pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.start,
        children: [
          if (signOffs.isNotEmpty) ...[
            pw.Text(
              t('Prepared and certified by'),
              style: pw.TextStyle(
                fontSize: 9,
                color: _kInk,
                fontWeight: pw.FontWeight.bold,
              ),
            ),
            pw.SizedBox(height: 10),
            pw.Wrap(
              spacing: 36,
              runSpacing: 14,
              children: [for (final s in signOffs) _managerSignOffBlock(s, t)],
            ),
          ],
          if (unsignedLabels.isNotEmpty) ...[
            if (signOffs.isNotEmpty) pw.SizedBox(height: 8),
            pw.Text(
              t('No signature on file: ${unsignedLabels.join('; ')}'),
              style: pw.TextStyle(fontSize: 8, color: _kMuted),
            ),
          ],
        ],
      ),
    );
  }

  doc.addPage(
    pw.MultiPage(
      // The pdf package stops a spanning table at 20 pages in debug builds.
      // Province-wide registers may run longer; keep going until the rows end.
      maxPages: 2000,
      pageFormat: landscape
          ? paperSize.pageFormat.landscape
          : paperSize.pageFormat,
      margin: const pw.EdgeInsets.fromLTRB(30, 26, 30, 22),
      header: (context) =>
          context.pageNumber == 1 ? firstPageHeader() : continuationHeader(),
      footer: (context) {
        // Pin DAE-1A signatures to the bottom-left of the last page.
        if (showDae1aSignOff && context.pageNumber == context.pagesCount) {
          return pw.Column(
            crossAxisAlignment: pw.CrossAxisAlignment.start,
            children: [
              preparedAndCertifiedSection(),
              if (signatoryLines.isNotEmpty) signatoryRow(),
              pageChromeFooter(context),
            ],
          );
        }
        return pageChromeFooter(context);
      },
      build: (context) => [
        if (!showSectionTitles && preview.rows.isEmpty)
          pw.Container(
            padding: const pw.EdgeInsets.all(16),
            decoration: pw.BoxDecoration(
              color: _kZebra,
              borderRadius: pw.BorderRadius.circular(6),
              border: pw.Border.all(color: _kBorder, width: 0.6),
            ),
            child: pw.Text(
              t(
                'No data rows for this range. Gaps below explain what ATMOS still needs.',
              ),
              style: pw.TextStyle(fontSize: 10, color: _kMuted),
            ),
          ),
        if (showSectionTitles || preview.rows.isNotEmpty) ...[
          for (var i = 0; i < sections.length; i++) ...[
            if (i > 0 && splitTables)
              pw.NewPage()
            else if (i > 0)
              pw.SizedBox(height: 16),
            if (showSectionTitles && sections[i].title.trim().isNotEmpty)
              sectionHeading(sections[i].title),
            buildTable(sections[i]),
          ],
        ],
        if (!isVar2 && preview.gaps.isNotEmpty) ...[
          pw.SizedBox(height: 16),
          pw.Container(
            padding: const pw.EdgeInsets.fromLTRB(12, 10, 12, 8),
            decoration: pw.BoxDecoration(
              color: _kGapBg,
              border: pw.Border(
                left: pw.BorderSide(color: _kGapLine, width: 3),
              ),
            ),
            child: pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: [
                pw.Text(
                  t('ATMOS gaps — not yet derivable from current data'),
                  style: pw.TextStyle(
                    fontSize: 9.5,
                    color: _kInk,
                    fontWeight: pw.FontWeight.bold,
                  ),
                ),
                pw.SizedBox(height: 6),
                for (final g in preview.gaps)
                  pw.Padding(
                    padding: const pw.EdgeInsets.only(bottom: 3),
                    child: pw.Row(
                      crossAxisAlignment: pw.CrossAxisAlignment.start,
                      children: [
                        pw.Container(
                          width: 3.5,
                          height: 3.5,
                          margin: const pw.EdgeInsets.only(top: 4, right: 7),
                          decoration: pw.BoxDecoration(
                            color: _kGapLine,
                            shape: pw.BoxShape.circle,
                          ),
                        ),
                        pw.Expanded(
                          child: pw.Text(
                            t(g),
                            style: pw.TextStyle(fontSize: 8.5, color: _kInk),
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ],
        // Non–DAE-1A forms keep sign-offs in the body (same formal layout).
        if (!isDae1aManual &&
            (signOffs.isNotEmpty || unsignedLabels.isNotEmpty)) ...[
          pw.SizedBox(height: 20),
          preparedAndCertifiedSection(),
        ],
        if (!showDae1aSignOff && signatoryLines.isNotEmpty) ...[
          pw.SizedBox(height: 16),
          signatoryRow(),
        ],
      ],
    ),
  );

  return doc.save();
}

/// Crops transparent / near-white margins from a signature PNG for PDF layout only.
/// Does not alter the stored sign-off image.
Uint8List _trimSignaturePngForPdf(Uint8List png) {
  try {
    final decoded = img.decodeImage(png);
    if (decoded == null || decoded.width < 2 || decoded.height < 2) return png;

    var minX = decoded.width;
    var minY = decoded.height;
    var maxX = -1;
    var maxY = -1;

    // Treat near-white / fully transparent pixels as empty pad space.
    bool isInk(img.Pixel p) {
      if (p.a < 24) return false;
      final r = p.r.toInt();
      final g = p.g.toInt();
      final b = p.b.toInt();
      // Light paper / anti-alias fog around strokes.
      if (r > 245 && g > 245 && b > 245) return false;
      return true;
    }

    for (final p in decoded) {
      if (!isInk(p)) continue;
      final x = p.x;
      final y = p.y;
      if (x < minX) minX = x;
      if (y < minY) minY = y;
      if (x > maxX) maxX = x;
      if (y > maxY) maxY = y;
    }

    if (maxX < minX || maxY < minY) return png;

    // Tiny 1px pad so anti-aliased stroke edges aren't clipped.
    minX = math.max(0, minX - 1);
    minY = math.max(0, minY - 1);
    maxX = math.min(decoded.width - 1, maxX + 1);
    maxY = math.min(decoded.height - 1, maxY + 1);

    final w = maxX - minX + 1;
    final h = maxY - minY + 1;
    if (w >= decoded.width - 2 && h >= decoded.height - 2) return png;

    final cropped = img.copyCrop(decoded, x: minX, y: minY, width: w, height: h);
    return Uint8List.fromList(img.encodePng(cropped));
  } catch (_) {
    return png;
  }
}

/// Formal sign-off: trimmed signature centered on name → bold name → underline → designation.
pw.Widget _managerSignOffBlock(DotPdfSignOff s, String Function(String) t) {
  final rawPng = s.signaturePng;
  final png = rawPng == null ? null : _trimSignaturePngForPdf(rawPng);
  final name = s.name.trim().isEmpty ? ' ' : s.name.trim();
  final position = s.position.trim().isEmpty
      ? DotPdfSignOff.designatedManagerTitle
      : s.position.trim();
  const nameSize = 10.0;

  return pw.Column(
    // Center signature strokes over the printed name (and designation under it).
    crossAxisAlignment: pw.CrossAxisAlignment.center,
    mainAxisSize: pw.MainAxisSize.min,
    children: [
      if (png != null)
        pw.ConstrainedBox(
          // ~25% larger than prior 130×28 cap.
          constraints: const pw.BoxConstraints(
            maxWidth: 162,
            maxHeight: 35,
          ),
          child: pw.Image(
            pw.MemoryImage(png),
            fit: pw.BoxFit.contain,
            alignment: pw.Alignment.bottomCenter,
          ),
        ),
      // ~2–4pt gap between visible strokes and the bold name.
      if (png != null) pw.SizedBox(height: 3),
      // Underline width follows the printed name only.
      pw.Container(
        decoration: pw.BoxDecoration(
          border: pw.Border(
            bottom: pw.BorderSide(color: _kInk, width: 0.8),
          ),
        ),
        padding: const pw.EdgeInsets.only(bottom: 2),
        child: pw.Text(
          t(name),
          style: pw.TextStyle(
            fontSize: nameSize,
            color: _kInk,
            fontWeight: pw.FontWeight.bold,
          ),
        ),
      ),
      pw.SizedBox(height: 3),
      pw.Text(
        t(position),
        style: pw.TextStyle(fontSize: 8.5, color: _kInk),
      ),
    ],
  );
}

String dotReportPdfFilename({
  required DotFormCatalogEntry form,
  required String scopeSlug,
  required DateTime startDate,
  required DateTime endDate,
  DotPdfPaperSize? paperSize,
}) {
  final s =
      '${startDate.year}${startDate.month.toString().padLeft(2, '0')}${startDate.day.toString().padLeft(2, '0')}';
  final e =
      '${endDate.year}${endDate.month.toString().padLeft(2, '0')}${endDate.day.toString().padLeft(2, '0')}';
  final slug = scopeSlug.trim().isEmpty ? 'report' : scopeSlug.trim();
  final paper = paperSize == null ? '' : '_${paperSize.name}';
  return 'ATMOS_${form.id}_${slug}_${s}_$e$paper.pdf';
}
