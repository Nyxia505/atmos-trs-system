import 'package:excel/excel.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:http/http.dart' as http;

import 'package:atmos_trs_system/config/supabase_report_templates_config.dart';
import 'package:atmos_trs_system/models/mice_register.dart';
import 'package:atmos_trs_system/utils/mice_register_calculator.dart';
import 'package:atmos_trs_system/utils/mice_report_query.dart';
import 'package:atmos_trs_system/utils/checkin_report_summary_csv.dart';
import 'package:atmos_trs_system/utils/checkin_visitor_expansion.dart';
import 'package:atmos_trs_system/utils/dae3_aggregates.dart';
import 'package:atmos_trs_system/utils/dae1b2_template_fill.dart';
import 'package:atmos_trs_system/utils/dae3_form_a_template_fill.dart';
import 'package:atmos_trs_system/utils/dae_ae_styled_xlsx.dart';
import 'package:atmos_trs_system/utils/dot_report_letterhead.dart';
import 'package:atmos_trs_system/utils/dot_report_preview.dart';
import 'package:atmos_trs_system/utils/ae_register_report_query.dart';
import 'package:atmos_trs_system/utils/dot_var2_visitor_record_report.dart';

/// Result of a filled (or blank) DOT template export.
class DotReportExportResult {
  const DotReportExportResult({
    required this.bytes,
    required this.filename,
    required this.gaps,
    required this.summary,
    required this.checkInsProcessed,
  });

  final List<int> bytes;
  final String filename;
  final List<String> gaps;
  final String summary;
  final int checkInsProcessed;
}

class DotReportTemplateFetchException implements Exception {
  DotReportTemplateFetchException(this.message);
  final String message;

  @override
  String toString() => message;
}

/// Official DAE-3 columns are a few characters wide, so province, municipality,
/// and hotel names are clipped. LGU, OPTACA, and Governor share this export.
void applyDae3ReadableColumns(Sheet sheet) {
  const widths = <int, double>{
    1: 24, // Province
    2: 20, // Municipality
    3: 10, // Year
    4: 14, // Month
    5: 32, // AE-ID
    6: 12, // Type-Class
    7: 14, // Total Rooms
    8: 18, // Total Guest Checked-in
    9: 16, // Total Guest Night
    10: 20, // Total No. of Rooms Occupied
  };
  for (final entry in widths.entries) {
    sheet.setColumnWidth(entry.key, entry.value);
  }
}

/// Fetches official DOT templates from Supabase and appends ATMOS data sheets.
class DotReportExportService {
  final http.Client _client;
  final bool _ownsClient;

  /// Set for the duration of [exportCatalog] / [exportFilled] so the final
  /// workbook encode can add a LETTERHEAD sheet without a second pass.
  DotReportLetterhead? _activeLetterhead;

  DotReportExportService({http.Client? client})
      : _client = client ?? http.Client(),
        _ownsClient = client == null;

  void dispose() {
    if (_ownsClient) _client.close();
  }

  Future<List<int>> fetchTemplateBytes(String publicUrl) async {
    late http.Response response;
    try {
      response = await _client.get(Uri.parse(publicUrl)).timeout(
            const Duration(seconds: 45),
          );
    } catch (e) {
      throw DotReportTemplateFetchException(
        'Could not reach Supabase template URL. Check your connection.\n$e',
      );
    }
    if (response.statusCode != 200) {
      throw DotReportTemplateFetchException(
        'Template download failed (HTTP ${response.statusCode}). '
        'Confirm the file exists in the "${SupabaseReportTemplatesConfig.bucket}" bucket.\n'
        'URL: $publicUrl',
      );
    }
    if (response.bodyBytes.isEmpty) {
      throw DotReportTemplateFetchException(
        'Template file was empty. Re-upload it in Supabase Storage.',
      );
    }
    return response.bodyBytes;
  }

  Future<List<int>> downloadBlankTemplate(DotBlankTemplate template) {
    return fetchTemplateBytes(template.publicUrl);
  }

  Future<List<int>> downloadCatalogBlank(DotFormCatalogEntry form) {
    return fetchTemplateBytes(form.publicUrl);
  }

  /// Primary Excel path for Analytics — filled / best-effort for every catalog form.
  Future<DotReportExportResult> exportCatalog({
    required DotFormCatalogEntry form,
    required DateTime startDate,
    required DateTime endDate,
    required List<Map<String, dynamic>> checkIns,
    required List<Map<String, dynamic>> tourists,
    required List<DotVar2SpotCatalogEntry> catalogSpots,
    required String scopeLabel,
    required String scopeSlug,
    DateTime? Function(Map<String, dynamic> checkIn)? parseTimestamp,
    AeRegisterReportData aeRegister = AeRegisterReportData.empty,
    MiceReportData mice = MiceReportData.empty,
    CusExportOptions cusOptions = const CusExportOptions(),
    DotReportLetterhead? letterhead,
  }) async {
    final previous = _activeLetterhead;
    if (letterhead != null) _activeLetterhead = letterhead;
    try {
    final type = form.reportType;
    if (type != null && form.fillMode == DotFormFillMode.atmosFill) {
      return exportFilled(
        type: type,
        startDate: startDate,
        endDate: endDate,
        checkIns: checkIns,
        tourists: tourists,
        catalogSpots: catalogSpots,
        scopeLabel: scopeLabel,
        scopeSlug: scopeSlug,
        parseTimestamp: parseTimestamp,
        aeRegister: aeRegister,
        mice: mice,
        cusOptions: cusOptions,
      );
    }

    if (form.id == 'dae3b_form_a_intl') {
      return _fillOfficialDae3FormA(
        form: form,
        register: aeRegister,
        scopeLabel: scopeLabel,
        scopeSlug: scopeSlug,
        startDate: startDate,
        endDate: endDate,
      );
    }

    if (form.id == 'dae1b2' || form.id == 'dae1b2_domestic') {
      return _fillOfficialDae1b2(
        form: form,
        register: aeRegister,
        scopeLabel: scopeLabel,
        scopeSlug: scopeSlug,
        startDate: startDate,
        endDate: endDate,
      );
    }

    final preview = buildDotReportPreview(
      form: form,
      startDate: startDate,
      endDate: endDate,
      checkIns: checkIns,
      tourists: tourists,
      catalogSpots: catalogSpots,
      scopeLabel: scopeLabel,
      parseTimestamp: parseTimestamp,
      aeRegister: aeRegister,
    );
    return _workbookFromPreview(
      form: form,
      preview: preview,
      scopeLabel: scopeLabel,
      scopeSlug: scopeSlug,
      startDate: startDate,
      endDate: endDate,
    );
    } finally {
      if (letterhead != null) _activeLetterhead = previous;
    }
  }

  Future<DotReportExportResult> exportFilled({
    required DotReportType type,
    required DateTime startDate,
    required DateTime endDate,
    required List<Map<String, dynamic>> checkIns,
    required List<Map<String, dynamic>> tourists,
    required List<DotVar2SpotCatalogEntry> catalogSpots,
    required String scopeLabel,
    required String scopeSlug,
    DateTime? Function(Map<String, dynamic> checkIn)? parseTimestamp,
    AeRegisterReportData aeRegister = AeRegisterReportData.empty,
    MiceReportData mice = MiceReportData.empty,
    CusExportOptions cusOptions = const CusExportOptions(),
    DotReportLetterhead? letterhead,
  }) async {
    final previous = _activeLetterhead;
    if (letterhead != null) _activeLetterhead = letterhead;
    try {
    if (type == DotReportType.cusMice) {
      final template = await _cusTemplateBytes(type.catalogEntry);
      return buildCusWorkbook(
        templateBytes: template.$1,
        templateSource: template.$2,
        mice: mice,
        options: cusOptions,
        scopeLabel: scopeLabel,
        scopeSlug: scopeSlug,
        startDate: startDate,
        endDate: endDate,
      );
    }
    final filtered = _checkInsInRange(
      checkIns,
      startDate,
      endDate,
      parseTimestamp: parseTimestamp,
    ).where((c) => !isExcludedFromOfficialReports(c)).toList();
    final touristById = _indexTourists(tourists);
    // Join signup profiles onto check-ins so sex / residence / origin fill.
    final enriched = _attachTouristProfiles(filtered, touristById);

    switch (type) {
      case DotReportType.var2VisitorRecord:
        final templateBytes = await fetchTemplateBytes(type.publicUrl);
        return _fillVar2(
          templateBytes: templateBytes,
          filtered: enriched,
          catalogSpots: catalogSpots,
          scopeLabel: scopeLabel,
          scopeSlug: scopeSlug,
          startDate: startDate,
          endDate: endDate,
        );
      case DotReportType.dae3FormA:
        final templateBytes = await fetchTemplateBytes(type.publicUrl);
        return _fillDae3FormA(
          templateBytes: templateBytes,
          filtered: enriched,
          register: aeRegister,
          scopeLabel: scopeLabel,
          scopeSlug: scopeSlug,
          startDate: startDate,
          endDate: endDate,
        );
      case DotReportType.dae3bFormAInternational:
        return _fillOfficialDae3FormA(
          form: type.catalogEntry,
          register: aeRegister,
          scopeLabel: scopeLabel,
          scopeSlug: scopeSlug,
          startDate: startDate,
          endDate: endDate,
        );
      case DotReportType.dae3b2Domestic:
      case DotReportType.var4DomesticTravelers:
      case DotReportType.var5InternationalVisitors:
        final form = type.catalogEntry;
        final preview = buildDotReportPreview(
          form: form,
          startDate: startDate,
          endDate: endDate,
          checkIns: checkIns,
          tourists: tourists,
          catalogSpots: catalogSpots,
          scopeLabel: scopeLabel,
          parseTimestamp: parseTimestamp,
          aeRegister: aeRegister,
        );
        return _workbookFromPreview(
          form: form,
          preview: preview,
          scopeLabel: scopeLabel,
          scopeSlug: scopeSlug,
          startDate: startDate,
          endDate: endDate,
        );
      case DotReportType.cusMice:
        throw StateError('unreachable');
    }
    } finally {
      if (letterhead != null) _activeLetterhead = previous;
    }
  }

  // ------------------------------------------------------------ CUS MICE

  /// Official CUS template: Supabase bucket first, bundled copy second.
  Future<(List<int>?, String)> _cusTemplateBytes(DotFormCatalogEntry form) async {
    try {
      return (await fetchTemplateBytes(form.publicUrl), 'Supabase bucket "${SupabaseReportTemplatesConfig.bucket}"');
    } catch (_) {}
    try {
      final data = await rootBundle.load('forms_format/${form.localFilename}');
      return (data.buffer.asUint8List().toList(), 'bundled forms_format copy');
    } catch (_) {}
    return (null, '');
  }

  static const _cusSummarySheet = 'CUS SUMMARY';
  static const _cusByEstSheet = 'CUS BY EST';

  /// Fills the official CUS workbook: CUS SUMMARY (all venues) and/or one
  /// CUS BY EST copy per venue, plus ATMOS_DATA / ATMOS_GAPS. Without a
  /// template, an equivalent workbook with the same columns is built.
  DotReportExportResult buildCusWorkbook({
    required List<int>? templateBytes,
    required MiceReportData mice,
    required String scopeLabel,
    required String scopeSlug,
    required DateTime startDate,
    required DateTime endDate,
    CusExportOptions options = const CusExportOptions(),
    String templateSource = '',
    DotReportLetterhead? letterhead,
  }) {
    final form = DotReportType.cusMice.catalogEntry;
    final preview = buildCusMicePreview(form: form, mice: mice, scopeLabel: scopeLabel);
    var official = false;
    var excel = Excel.createExcel();
    if (templateBytes != null) {
      try {
        excel = Excel.decodeBytes(templateBytes);
        official = excel.tables.containsKey(_cusSummarySheet) && excel.tables.containsKey(_cusByEstSheet);
      } catch (_) {}
    }
    if (!official) {
      excel = Excel.createExcel();
      _cusScratchSheets(excel);
    }

    final allVenues = mice.venues;
    final withEvents = allVenues.where((v) => v.events.isNotEmpty).toList();
    final single = allVenues.length <= 1;
    final layout = single ? CusLayout.venuesOnly : options.layout;
    final venueSheets = layout == CusLayout.summaryOnly ? <MiceVenueBlock>[] : (single ? allVenues : withEvents);
    final keepByEst = single && venueSheets.isEmpty;

    final used = <String>{...excel.tables.keys};
    final names = <String>[];
    for (final v in venueSheets) {
      final name = _cusSheetName(v.aeName, used);
      used.add(name);
      names.add(name);
      excel.copy(_cusByEstSheet, name);
    }
    excel['ATMOS_DATA'];
    excel['ATMOS_GAPS'];
    // excel 4.0.6 writes new sheets at encode time to sheet{first free
    // sheetId}.xml; the template's CUS SUMMARY is sheetId 17 in sheet1.xml, so
    // new sheets must be materialized before any template sheet is deleted.
    excel = Excel.decodeBytes(excel.encode()!);
    for (final name in excel.tables.keys.toList()) {
      final keep = names.contains(name) ||
          name == 'ATMOS_DATA' ||
          name == 'ATMOS_GAPS' ||
          (name == _cusSummarySheet && layout != CusLayout.venuesOnly) ||
          (name == _cusByEstSheet && keepByEst);
      if (!keep) excel.delete(name);
    }

    for (var i = 0; i < venueSheets.length; i++) {
      _fillCusByEst(excel[names[i]], venueSheets[i], mice, options);
    }
    if (keepByEst) {
      names.add(_cusByEstSheet);
      _fillCusByEst(excel[_cusByEstSheet], null, mice, options, scopeLabel: scopeLabel);
    }
    if (layout != CusLayout.venuesOnly) _fillCusSummary(excel[_cusSummarySheet], mice, scopeLabel);

    final data = excel['ATMOS_DATA'];
    _writeHeaderRow(data, 0, [form.code, form.title, scopeLabel, mice.periodLabel]);
    _writeHeaderRow(data, 1, [preview.summaryLine]);
    _writeHeaderRow(data, 3, preview.headers);
    for (var i = 0; i < preview.rows.length; i++) {
      _writeRow(data, 4 + i, preview.rows[i]);
    }
    if (preview.footer != null) _writeRow(data, 4 + preview.rows.length, preview.footer!);
    var r = 6 + preview.rows.length;
    _writeHeaderRow(data, r++, ['By category', 'Events', 'Attendees', 'Hours']);
    for (final (c, ct) in MiceRegisterCalculator.categoryBreakdown(mice.combined)) {
      _writeRow(data, r++, [c.label, ct.events, ct.attendees, MiceRegisterCalculator.hoursLabel(ct.hours)]);
    }
    final countries = mice.combined.byCountry.entries.toList()..sort((a, b) => b.value.compareTo(a.value));
    if (countries.isNotEmpty) {
      r++;
      _writeHeaderRow(data, r++, ['Foreign attendees by country (optional)', 'Attendees']);
      for (final e in countries) {
        _writeRow(data, r++, [e.key, e.value]);
      }
    }

    final gapList = <String>[
      ...preview.gaps,
      official
          ? 'Official CUS template from $templateSource: '
              '${layout == CusLayout.venuesOnly ? '' : '"$_cusSummarySheet" (all venues)'}'
              '${layout == CusLayout.summaryAndVenues ? ' + ' : ''}'
              '${venueSheets.isEmpty ? '' : '${venueSheets.length} "$_cusByEstSheet" sheet(s) (one per venue)'}.'
          : 'Official CUS template unavailable — equivalent workbook built with the same columns.',
      if (!single && layout != CusLayout.summaryOnly && withEvents.length < allVenues.length)
        '${allVenues.length - withEvents.length} venue(s) with no events in range have no BY EST sheet.',
      if (options.officerName.trim().isEmpty || options.mayorName.trim().isEmpty)
        'Tourism Officer / Mayor names left blank — type them in the export panel to print them.',
    ];
    _writeGapsSheet(excel['ATMOS_GAPS'], gapList);
    final previousHead = _activeLetterhead;
    if (letterhead != null) _activeLetterhead = letterhead;
    _stampLetterhead(excel);
    if (letterhead != null) _activeLetterhead = previousHead;
    final first = layout == CusLayout.venuesOnly ? names.first : _cusSummarySheet;
    excel.setDefaultSheet(first);

    final filename = 'dot_cus_mice_${scopeSlug.trim().isEmpty ? 'report' : scopeSlug.trim()}_'
        '${_ym(startDate)}_to_${_ym(endDate)}.xlsx';
    return DotReportExportResult(
      bytes: excel.encode() ?? <int>[],
      filename: filename,
      gaps: gapList,
      summary: preview.summaryLine,
      checkInsProcessed: mice.combined.events,
    );
  }

  /// Excel sheet names: ≤ 31 chars, no []:*?/\ and unique.
  static String _cusSheetName(String venue, Set<String> used) {
    var base = venue.replaceAll(RegExp(r'[\[\]:*?/\\]'), ' ').replaceAll(RegExp(r'\s+'), ' ').trim();
    if (base.isEmpty) base = 'Venue';
    if (base.length > 28) base = base.substring(0, 28).trim();
    var name = base;
    var i = 2;
    while (used.any((u) => u.toLowerCase() == name.toLowerCase())) {
      name = '${base.length > 25 ? base.substring(0, 25) : base} ($i)';
      i++;
    }
    return name;
  }

  static String _cusMonthYear(MiceReportData mice) {
    final s = mice.startDate, e = mice.endDate;
    if (s == null || e == null) return '';
    String m(int x) => _monthNames[x - 1].toUpperCase();
    if (s.year == e.year && s.month == e.month) return 'MONTH : ${m(s.month)}   YEAR : ${s.year}';
    if (s.year == e.year) return 'MONTH : ${m(s.month)} – ${m(e.month)}   YEAR : ${s.year}';
    return 'MONTH : ${m(s.month)} ${s.year} – ${m(e.month)} ${e.year}';
  }

  static const _monthNames = [
    'January', 'February', 'March', 'April', 'May', 'June', 'July',
    'August', 'September', 'October', 'November', 'December',
  ];

  /// CUS SUMMARY: data rows 8–27 (A–O); establishment in column D.
  void _fillCusSummary(Sheet sheet, MiceReportData mice, String scopeLabel) {
    const first = 7;
    const capacity = 20;
    final rows = mice.summaryRows;
    _cusEnsureRows(sheet, first, capacity, rows.length + 1, 15);
    _cusSet(sheet, 1, 2, _cusMonthYear(mice));
    _cusSet(sheet, 1, 12, 'CITY/PROVINCE : $scopeLabel');
    for (var i = 0; i < rows.length; i++) {
      final (v, e) = rows[i];
      _cusEventRow(sheet, first + i, e, v.controlNumbers[e.id], venue: v.aeName);
    }
    if (rows.isNotEmpty) _cusTotalRow(sheet, first + rows.length, mice.combined, summary: true);
  }

  /// CUS BY EST: establishment A4, city L4, data rows 10–29 (A–N),
  /// Tourism Officer / Mayor names on row 33.
  void _fillCusByEst(
    Sheet sheet,
    MiceVenueBlock? v,
    MiceReportData mice,
    CusExportOptions options, {
    String scopeLabel = '',
  }) {
    const first = 9;
    const capacity = 20;
    final events = v?.events ?? const <MiceEvent>[];
    final extra = _cusEnsureRows(sheet, first, capacity, events.length + 1, 14);
    final period = mice.periodLabel.toUpperCase();
    _cusSet(sheet, 1, 0, period.isEmpty ? 'BY ESTABLISHMENT' : 'BY ESTABLISHMENT · $period');
    _cusSet(sheet, 3, 0, 'NAME OF ESTABLISHMENT: ${v?.aeName ?? ''}');
    final city = v?.municipality.isNotEmpty == true ? v!.municipality : scopeLabel;
    _cusSet(sheet, 3, 11, 'CITY/PROVINCE : ${city.isEmpty ? 'Misamis Occidental' : '$city, Misamis Occidental'}');
    for (var i = 0; i < events.length; i++) {
      _cusEventRow(sheet, first + i, events[i], v?.controlNumbers[events[i].id]);
    }
    if (events.isNotEmpty) _cusTotalRow(sheet, first + events.length, MiceRegisterCalculator.totals(events));
    final footer = 32 + extra;
    if (options.officerName.trim().isNotEmpty) _cusSet(sheet, footer, 2, options.officerName.trim().toUpperCase());
    if (options.mayorName.trim().isNotEmpty) _cusSet(sheet, footer, 10, options.mayorName.trim().toUpperCase());
  }

  /// Inserts styled rows when [needed] exceeds the template's [capacity].
  /// Returns how many rows were inserted (footer rows shift by that much).
  int _cusEnsureRows(Sheet sheet, int first, int capacity, int needed, int cols) {
    final extra = needed > capacity ? needed - capacity : 0;
    for (var k = 0; k < extra; k++) {
      final at = first + capacity + k;
      sheet.insertRow(at);
      for (var c = 0; c < cols; c++) {
        final style = sheet.cell(CellIndex.indexByColumnRow(columnIndex: c, rowIndex: at - 1)).cellStyle;
        if (style != null) sheet.cell(CellIndex.indexByColumnRow(columnIndex: c, rowIndex: at)).cellStyle = style;
      }
    }
    return extra;
  }

  /// One event: SUMMARY has the establishment in D (shifts later columns).
  void _cusEventRow(Sheet sheet, int row, MiceEvent e, int? cn, {String? venue}) {
    var c = 0;
    _cusSet(sheet, row, c++, cn);
    _cusSet(sheet, row, c++, MiceRegisterCalculator.dateLabel(e));
    _cusSet(sheet, row, c++, e.eventName);
    if (venue != null) _cusSet(sheet, row, c++, venue);
    _cusSet(sheet, row, c++, e.hours);
    _cusSet(sheet, row, c++, e.eventType);
    _cusSet(sheet, row, c++, e.foreign);
    _cusSet(sheet, row, c++, e.local);
    _cusSet(sheet, row, c++, e.total);
    _cusSet(sheet, row, c++, e.male);
    _cusSet(sheet, row, c++, e.female);
    _cusSet(sheet, row, c++, e.hasExhibit ? e.exhibitors : null);
    _cusSet(sheet, row, c++, e.hasExhibit ? e.exhibitVisitors : null);
    _cusSet(sheet, row, c++, e.organizerCell);
    _cusSet(sheet, row, c++, e.remarks);
  }

  void _cusTotalRow(Sheet sheet, int row, MiceMonthTotals t, {bool summary = false}) {
    final o = summary ? 1 : 0;
    _cusSet(sheet, row, 1, 'TOTAL');
    _cusSet(sheet, row, 2, '${t.events} event(s)');
    _cusSet(sheet, row, 3 + o, t.hours);
    _cusSet(sheet, row, 5 + o, t.foreign);
    _cusSet(sheet, row, 6 + o, t.local);
    _cusSet(sheet, row, 7 + o, t.attendees);
    _cusSet(sheet, row, 8 + o, t.male);
    _cusSet(sheet, row, 9 + o, t.female);
    _cusSet(sheet, row, 10 + o, t.exhibitors == 0 ? null : t.exhibitors);
    _cusSet(sheet, row, 11 + o, t.exhibitVisitors == 0 ? null : t.exhibitVisitors);
  }

  /// Like [_setCellValue] but keeps fractional numbers (2.5 hours).
  void _cusSet(Sheet sheet, int row, int col, Object? value) {
    final cell = sheet.cell(CellIndex.indexByColumnRow(columnIndex: col, rowIndex: row));
    if (value == null || (value is String && value.isEmpty)) {
      cell.value = null;
    } else if (value is int) {
      cell.value = IntCellValue(value);
    } else if (value is double) {
      cell.value = value == value.roundToDouble() ? IntCellValue(value.round()) : DoubleCellValue(value);
    } else {
      cell.value = TextCellValue(value.toString());
    }
  }

  /// Template-free fallback with the official labels at the same cells.
  void _cusScratchSheets(Excel excel) {
    final defaultName = excel.getDefaultSheet();
    if (defaultName != null) excel.rename(defaultName, _cusSummarySheet);
    final s = excel[_cusSummarySheet];
    _writeRow(s, 0, ['MONTHLY SUMMARY OF MICE UTILIZATION SURVEY FORM']);
    _writeRow(s, 6, [
      'CN', 'DATE', 'EVENT NAME', 'NAME OF ESTABLISHMENT', 'No. of Hour', 'TYPE OF EVENT',
      'Foreign', 'Local', 'Total Number', 'Male', 'Female',
      'Number of Exhibitor', 'Number of Visitors', 'Name and Address of Organizer, Contact Person & Tel. No.', 'REMARKS',
    ]);
    _writeRow(s, 27, ['NOTE:  PLEASE FILL UP ONLY COLUMNS WITH QUESTION MARK (?).']);
    final b = excel[_cusByEstSheet];
    _writeRow(b, 0, ['MICE UTILIZATION SURVEY FORM']);
    _writeRow(b, 1, ['BY ESTABLISHMENT']);
    _writeRow(b, 8, [
      'CN', 'DATE', 'EVENT NAME', 'No. of Hour', 'TYPE OF EVENT',
      'Foreign', 'Local', 'Total Number', 'Male', 'Female',
      'Number of Exhibitor', 'Number of Visitors', 'Name and Address of Organizer, Contact Person & Tel. No.', 'REMARKS',
    ]);
    _writeRow(b, 29, ['NOTE:  PLEASE FILL UP ONLY COLUMNS WITH QUESTION MARK (?).']);
    _writeRow(b, 33, ['', '', 'Name of Tourism Officer', '', '', '', '', '', '', '', 'Mayor']);
  }

  Future<DotReportExportResult> _fillOfficialDae3FormA({
    required DotFormCatalogEntry form,
    required AeRegisterReportData register,
    required String scopeLabel,
    required String scopeSlug,
    required DateTime startDate,
    required DateTime endDate,
  }) async {
    List<int>? bytes;
    try {
      final data = await rootBundle.load('forms_format/${form.localFilename}');
      bytes = data.buffer.asUint8List().toList();
    } catch (_) {}
    if (bytes == null) {
      try {
        bytes = await fetchTemplateBytes(form.publicUrl);
      } catch (_) {}
    }
    final s =
        '${startDate.year}${startDate.month.toString().padLeft(2, '0')}${startDate.day.toString().padLeft(2, '0')}';
    final e =
        '${endDate.year}${endDate.month.toString().padLeft(2, '0')}${endDate.day.toString().padLeft(2, '0')}';
    final slug = scopeSlug.trim().isEmpty ? 'report' : scopeSlug.trim();
    if (bytes == null) {
      final preview = buildDotReportPreview(
        form: form,
        startDate: startDate,
        endDate: endDate,
        checkIns: const [],
        tourists: const [],
        catalogSpots: const [],
        scopeLabel: scopeLabel,
        aeRegister: register,
      );
      return _workbookFromPreview(
        form: form,
        preview: preview,
        scopeLabel: scopeLabel,
        scopeSlug: scopeSlug,
        startDate: startDate,
        endDate: endDate,
      );
    }
    final filled = Dae3FormATemplateFill.fill(
      templateBytes: bytes,
      register: register,
      scopeLabel: scopeLabel,
    );
    return DotReportExportResult(
      bytes: filled.bytes,
      filename: 'DAE3_FORM_A_${slug}_${s}_$e.xlsx',
      gaps: filled.gaps,
      summary: filled.summary,
      checkInsProcessed: filled.arrivals,
    );
  }

  Future<DotReportExportResult> _fillOfficialDae1b2({
    required DotFormCatalogEntry form,
    required AeRegisterReportData register,
    required String scopeLabel,
    required String scopeSlug,
    required DateTime startDate,
    required DateTime endDate,
  }) async {
    List<int>? bytes;
    try {
      final data = await rootBundle.load('forms_format/${form.localFilename}');
      bytes = data.buffer.asUint8List().toList();
    } catch (_) {}
    if (bytes == null) {
      try {
        bytes = await fetchTemplateBytes(form.publicUrl);
      } catch (_) {}
    }
    final s =
        '${startDate.year}${startDate.month.toString().padLeft(2, '0')}${startDate.day.toString().padLeft(2, '0')}';
    final e =
        '${endDate.year}${endDate.month.toString().padLeft(2, '0')}${endDate.day.toString().padLeft(2, '0')}';
    final slug = scopeSlug.trim().isEmpty ? 'report' : scopeSlug.trim();
    if (bytes == null) {
      final preview = buildDotReportPreview(
        form: form,
        startDate: startDate,
        endDate: endDate,
        checkIns: const [],
        tourists: const [],
        catalogSpots: const [],
        scopeLabel: scopeLabel,
        aeRegister: register,
      );
      return _workbookFromPreview(
        form: form,
        preview: preview,
        scopeLabel: scopeLabel,
        scopeSlug: scopeSlug,
        startDate: startDate,
        endDate: endDate,
      );
    }
    final filled = Dae1b2TemplateFill.fill(
      templateBytes: bytes,
      register: register,
      scopeLabel: scopeLabel,
      withAeSheet: form.id == 'dae1b2_domestic',
    );
    return DotReportExportResult(
      bytes: filled.bytes,
      filename: 'DAE1B2_${form.id}_${slug}_${s}_$e.xlsx',
      gaps: filled.gaps,
      summary: filled.summary,
      checkInsProcessed: filled.arrivals,
    );
  }

  DotReportExportResult _workbookFromPreview({
    required DotFormCatalogEntry form,
    required DotReportPreviewTable preview,
    required String scopeLabel,
    required String scopeSlug,
    required DateTime startDate,
    required DateTime endDate,
  }) {
    final gapList = preview.gaps.isEmpty
        ? <String>[
            'Best-effort ATMOS workbook — official cell layout not fully mapped yet.',
          ]
        : List<String>.from(preview.gaps);

    final s =
        '${startDate.year}${startDate.month.toString().padLeft(2, '0')}${startDate.day.toString().padLeft(2, '0')}';
    final e =
        '${endDate.year}${endDate.month.toString().padLeft(2, '0')}${endDate.day.toString().padLeft(2, '0')}';
    final slug = scopeSlug.trim().isEmpty ? 'report' : scopeSlug.trim();
    final filename = 'ATMOS_${form.id}_${slug}_${s}_$e.xlsx';

    // AE DAE-1A / DAE-1B: styled Report sheet (print-ready). Other forms keep
    // the compact ATMOS_DATA workbook.
    if (form.id == 'dae1a_manual' || form.id == 'dae1b_macro') {
      final bytes = DaeAeStyledXlsx.build(
        form: form,
        preview: preview,
        scopeLabel: scopeLabel,
        startDate: startDate,
        endDate: endDate,
      );
      return DotReportExportResult(
        bytes: bytes,
        filename: filename,
        gaps: gapList,
        summary: preview.summaryLine,
        checkInsProcessed: preview.rows.length,
      );
    }

    final excel = Excel.createExcel();
    final data = excel['ATMOS_DATA'];
    _removeSheetIfExists(excel, 'Sheet1');
    if (form.id == 'dae3b2_domestic') {
      _writeDae3b2DomesticSheet(
        data,
        form: form,
        preview: preview,
        scopeLabel: scopeLabel,
        startDate: startDate,
        endDate: endDate,
      );
    } else if (form.id == 'var4' || form.id == 'var5') {
      _writeVar4DomesticSheet(
        data,
        form: form,
        preview: preview,
        scopeLabel: scopeLabel,
        startDate: startDate,
        endDate: endDate,
      );
    } else {
      _writeHeaderRow(data, 0, [
        form.code,
        form.title,
        scopeLabel,
        '${startDate.toIso8601String().split('T').first} → ${endDate.toIso8601String().split('T').first}',
      ]);
      _writeHeaderRow(data, 1, [preview.summaryLine]);
      _writeHeaderRow(data, 3, preview.headers);
      for (var i = 0; i < preview.rows.length; i++) {
        _writeRow(data, 4 + i, preview.rows[i]);
      }
      if (preview.footer != null) {
        _writeRow(data, 4 + preview.rows.length, preview.footer!);
      }
    }
    final gaps = excel['ATMOS_GAPS'];
    _writeGapsSheet(gaps, gapList);
    if (form.id == 'var4' ||
        form.id == 'var5' ||
        form.id == 'dae3b2_domestic') {
      gaps.setColumnWidth(0, 8);
      gaps.setColumnWidth(1, 88);
    }

    _stampLetterhead(excel);
    final bytes = excel.encode() ?? <int>[];

    return DotReportExportResult(
      bytes: bytes,
      filename: filename,
      gaps: gapList,
      summary: preview.summaryLine,
      checkInsProcessed: preview.rows.length,
    );
  }

  DotReportExportResult _fillVar2({
    required List<int> templateBytes,
    required List<Map<String, dynamic>> filtered,
    required List<DotVar2SpotCatalogEntry> catalogSpots,
    required String scopeLabel,
    required String scopeSlug,
    required DateTime startDate,
    required DateTime endDate,
  }) {
    final var2 = buildDotVar2VisitorRecordReport(
      checkIns: filtered,
      catalogSpots: catalogSpots,
      municipalityName: scopeLabel,
      startDate: startDate,
      endDate: endDate,
    );

    final excel = _decodeOrEmpty(templateBytes);
    final filledRows = _writeOfficialVar2Sheet(excel, var2);

    _removeSheetIfExists(excel, 'ATMOS_GAPS');
    final gaps = excel['ATMOS_GAPS'];
    final gapList = <String>[
      'Official "${_var2SheetName(excel)}" sheet filled from QR check-ins in the selected period.',
      'Sex and residence come from tourist signup profiles linked to each check-in.',
      'Missing profiles: visit counted in Grand Total only (residence columns left blank).',
      'DOT attraction codes blank when not set on tourist spots.',
      if (var2.rows.where((r) => r.grandTotal.total > 0).length > filledRows)
        'More attractions with visits than template rows ($filledRows) — overflow listed in gaps only.',
      var2.note,
    ];
    _writeGapsSheet(gaps, gapList);

    // Keep a compact ATMOS_DATA mirror for audit / copy-paste.
    _removeSheetIfExists(excel, 'ATMOS_DATA');
    final data = excel['ATMOS_DATA'];
    _writeHeaderRow(data, 0, ['Check-in based VAR 2 values written to official sheet']);
    _writeHeaderRow(data, 1, ['Month/Year', var2.monthYearLabel]);
    _writeHeaderRow(data, 2, ['Scope', var2.municipalityName]);
    _writeHeaderRow(data, 3, ['Check-ins', '${var2.checkInsProcessed}']);
    _writeHeaderRow(data, 5, [
      'Name',
      'Code',
      'ThisMun M',
      'ThisMun F',
      'ThisMun T',
      'ThisProv M',
      'ThisProv F',
      'ThisProv T',
      'OtherProv M',
      'OtherProv F',
      'OtherProv T',
      'Foreign M',
      'Foreign F',
      'Foreign T',
      'Grand M',
      'Grand F',
      'Grand T',
    ]);
    var auditRow = 6;
    for (final r in var2.rows.where((r) => r.grandTotal.total > 0)) {
      _writeRow(data, auditRow++, [
        r.name,
        r.attractionCode,
        r.thisMunicipality.male,
        r.thisMunicipality.female,
        r.thisMunicipality.total,
        r.thisProvince.male,
        r.thisProvince.female,
        r.thisProvince.total,
        r.otherProvince.male,
        r.otherProvince.female,
        r.otherProvince.total,
        r.foreign.male,
        r.foreign.female,
        r.foreign.total,
        r.grandTotal.male,
        r.grandTotal.female,
        r.grandTotal.total,
      ]);
    }

    _stampLetterhead(excel);
    final bytes = excel.encode() ?? templateBytes;
    final filename = var2XlsxFilename(
      municipalitySlug: scopeSlug,
      startDate: startDate,
      endDate: endDate,
    ).replaceFirst('dot_var2_visitor_record_', 'dot_var2_filled_');

    return DotReportExportResult(
      bytes: bytes,
      filename: filename,
      gaps: gapList,
      summary:
          'VAR 2 official sheet filled from ${var2.checkInsProcessed} check-ins '
          '($filledRows attraction rows)',
      checkInsProcessed: var2.checkInsProcessed,
    );
  }

  String _var2SheetName(Excel excel) {
    for (final name in excel.tables.keys) {
      if (name.toLowerCase().contains('var')) return name;
    }
    return excel.tables.keys.isNotEmpty ? excel.tables.keys.first : 'VAR 2';
  }

  /// Writes check-in aggregates into the official VAR 2M layout.
  /// Returns how many attraction data rows were written.
  int _writeOfficialVar2Sheet(Excel excel, DotVar2VisitorRecordResult var2) {
    final sheetName = _var2SheetName(excel);
    final sheet = excel[sheetName];

    // Header fields (label at col 4 → value at col 5).
    _setCellValue(sheet, 4, 5, var2.monthYearLabel);
    _setCellValue(sheet, 5, 5, var2.municipalityName);

    // Template data body: Excel rows 12–25 → indices 11–24 (14 slots).
    const firstDataRow = 11;
    const lastDataRow = 24;
    const capacity = lastDataRow - firstDataRow + 1;

    // Male/Female input cols; totals also written so export works if formulas drop.
    const maleFemaleCols = <(int male, int female, int total)>[
      (3, 4, 5), // This Municipality
      (6, 7, 8), // This Province
      (9, 10, 11), // Other Province
      (12, 13, 14), // Foreign
      (15, 16, 17), // Grand Total
    ];

    for (var r = firstDataRow; r <= lastDataRow; r++) {
      _setCellValue(sheet, r, 1, '');
      _setCellValue(sheet, r, 2, '');
      for (final cols in maleFemaleCols) {
        _setCellValue(sheet, r, cols.$1, null);
        _setCellValue(sheet, r, cols.$2, null);
        _setCellValue(sheet, r, cols.$3, null);
      }
    }

    final ordered = [
      ...var2.rows.where((r) => r.grandTotal.total > 0),
      // Keep empty catalog rows only if there is spare capacity.
    ];
    final withVisits = ordered.take(capacity).toList();
    final remaining = capacity - withVisits.length;
    if (remaining > 0) {
      withVisits.addAll(
        var2.rows
            .where((r) => r.grandTotal.total == 0)
            .take(remaining),
      );
    }

    for (var i = 0; i < withVisits.length; i++) {
      final row = withVisits[i];
      final r = firstDataRow + i;
      _setCellValue(sheet, r, 1, row.name);
      _setCellValue(sheet, r, 2, row.attractionCode);
      final buckets = [
        row.thisMunicipality,
        row.thisProvince,
        row.otherProvince,
        row.foreign,
        row.grandTotal,
      ];
      for (var b = 0; b < buckets.length; b++) {
        final counts = buckets[b];
        final cols = maleFemaleCols[b];
        _setCellValue(sheet, r, cols.$1, counts.male);
        _setCellValue(sheet, r, cols.$2, counts.female);
        _setCellValue(sheet, r, cols.$3, counts.total);
      }
    }

    // Footer totals (row index 25).
    const footerRow = 25;
    final f = var2.footerTotals;
    final footerBuckets = [
      f.thisMunicipality,
      f.thisProvince,
      f.otherProvince,
      f.foreign,
      f.grandTotal,
    ];
    for (var b = 0; b < footerBuckets.length; b++) {
      final counts = footerBuckets[b];
      final cols = maleFemaleCols[b];
      _setCellValue(sheet, footerRow, cols.$1, counts.male);
      _setCellValue(sheet, footerRow, cols.$2, counts.female);
      _setCellValue(sheet, footerRow, cols.$3, counts.total);
    }

    return withVisits.length;
  }

  DotReportExportResult _fillDae3FormA({
    required List<int> templateBytes,
    required List<Map<String, dynamic>> filtered,
    required AeRegisterReportData register,
    required String scopeLabel,
    required String scopeSlug,
    required DateTime startDate,
    required DateTime endDate,
  }) {
    // Official DAE-3 template is AE monthly record.
    // Prefer hotel DOT registers; fall back to attraction/LGU check-in proxy.
    final excel = _decodeOrEmpty(templateBytes);
    final targetName = excel.tables.keys.contains('DAE3')
        ? 'DAE3'
        : (excel.tables.keys.isNotEmpty ? excel.tables.keys.first : 'DAE3');
    final sheet = excel[targetName];

    // Clear sample demo rows (indices 3..43).
    for (var r = 3; r <= 43; r++) {
      for (var c = 1; c <= 10; c++) {
        _setCellValue(sheet, r, c, null);
      }
    }

    final fromRegister = register.isNotEmpty;
    final rows = fromRegister
        ? aggregateDae3PreferringRegister(
            reports: register.reports,
            checkIns: const [],
            scopeLabel: scopeLabel,
          )
        : const <Dae3AggregateRow>[];

    const first = 3;
    const last = 43;
    final capacity = last - first + 1;
    final written = rows.take(capacity).toList();
    for (var i = 0; i < written.length; i++) {
      final row = written[i];
      final r = first + i;
      _setCellValue(sheet, r, 1, row.province);
      _setCellValue(sheet, r, 2, row.municipality);
      _setCellValue(sheet, r, 3, row.year);
      _setCellValue(sheet, r, 4, _monthName(row.month));
      _setCellValue(sheet, r, 5, row.aeId);
      _setCellValue(sheet, r, 6, row.typeClass);
      _setCellValue(sheet, r, 7, row.roomsAvailable);
      _setCellValue(sheet, r, 8, row.guestsCheckedIn);
      _setCellValue(sheet, r, 9, row.guestNights);
      _setCellValue(sheet, r, 10, row.roomsOccupied);
    }
    applyDae3ReadableColumns(sheet);
    final monthSheet = excel.tables['AUG'];
    if (monthSheet != null) applyDae3ReadableColumns(monthSheet);

    _removeSheetIfExists(excel, 'ATMOS_GAPS');
    final gaps = excel['ATMOS_GAPS'];
    final gapList = <String>[
      if (fromRegister) ...[
        ...register.sourceGaps('DAE-3'),
        'Type/class = register classification code (else AE type); rooms available = AE total rooms.',
        'Guests = check-ins; guest nights = Σ register guests; rooms occupied = register rows.',
      ] else ...[
        'No hotel DOT register months in range. Attraction QR visits are not used on DAE-3.',
        'Hotels file the Daily Register on the establishment dashboard.',
      ],
      'Base file: ${DotReportType.dae3FormA.objectFilename} (Supabase bucket "${SupabaseReportTemplatesConfig.bucket}").',
      if (rows.length > capacity)
        'Overflow: ${rows.length - capacity} AE-month rows omitted (template capacity $capacity).',
    ];
    _writeGapsSheet(gaps, gapList);

    _stampLetterhead(excel);
    final bytes = excel.encode() ?? templateBytes;
    final filename =
        'dot_dae3_filled_${scopeSlug}_${_ym(startDate)}_to_${_ym(endDate)}.xlsx';

    return DotReportExportResult(
      bytes: bytes,
      filename: filename,
      gaps: gapList,
      summary: fromRegister
          ? 'DAE-3 filled from ${register.reports.length} hotel register month(s) (${written.length} rows)'
          : 'DAE-3 is waiting for hotel DOT register months (0 rows)',
      checkInsProcessed: fromRegister ? register.combined.checkIns : 0,
    );
  }

  // Kept so older call sites can be traced; DAE 3B.2 with no register
  // now exports the gap preview instead of QR rows.
  // ignore: unused_element
  DotReportExportResult _fillDae3b2Domestic({
    required List<int> templateBytes,
    required List<Map<String, dynamic>> filtered,
    required Map<String, Map<String, dynamic>> touristById,
    required String scopeLabel,
    required String scopeSlug,
    required DateTime startDate,
    required DateTime endDate,
  }) {
    // Official DAE3B.2 uses styles the excel package cannot decode — build a
    // filled workbook with the same sheet titles instead.
    final fetchedOfficialBytes = templateBytes.length;
    final byOriginMonth = <String, Map<String, int>>{};
    final bySex = <String, int>{'Male': 0, 'Female': 0, 'Unknown': 0};
    var missingProfile = 0;
    var foreignSkipped = 0;
    var missingOrigin = 0;

    var hasProxy = false;
    for (final entry in expandCheckInsToVisitors(
      filtered,
      profileFor: (c) {
        if (c['touristProfile'] is Map) {
          return Map<String, dynamic>.from(c['touristProfile'] as Map);
        }
        final uid = _userIdFromCheckIn(c);
        return uid == null ? null : touristById[uid];
      },
    )) {
      final c = entry.checkIn;
      final unit = entry.unit;
      if (unit.isProxy) hasProxy = true;
      final tourist = (!unit.hasProfile ||
              (unit.isProxy && !visitorHasResidencyInfo(unit.profile)))
          ? null
          : unit.profile;

      if (tourist == null) {
        missingProfile++;
        continue;
      }
      if (!_isDomesticTourist(tourist)) {
        foreignSkipped++;
        continue;
      }
      final origin = _domesticOriginLabel(tourist);
      if (origin.isEmpty) {
        missingOrigin++;
        continue;
      }
      const weight = 1;
      var addMale = 0;
      var addFemale = 0;
      final sex = (tourist['sex']?.toString() ?? '').trim().toLowerCase();
      if (sex.startsWith('m')) {
        addMale = 1;
      } else if (sex.startsWith('f')) {
        addFemale = 1;
      } else {
        bySex['Unknown'] = bySex['Unknown']! + 1;
      }

      final monthKey = _monthKeyFromCheckIn(c);
      byOriginMonth.putIfAbsent(origin, () => <String, int>{});
      byOriginMonth[origin]![monthKey] =
          (byOriginMonth[origin]![monthKey] ?? 0) + weight;
      bySex['Male'] = bySex['Male']! + addMale;
      bySex['Female'] = bySex['Female']! + addFemale;
    }

    final months = _monthKeysBetween(startDate, endDate);
    final excel = Excel.createExcel();
    final defaultName = excel.getDefaultSheet()!;
    excel.rename(defaultName, 'DAE3B.2 (Monthly)');
    final sheet = excel['DAE3B.2 (Monthly)'];

    _writeHeaderRow(sheet, 0, [
      'FORM: DAE 3B.2 Domestic — filled from ATMOS check-ins (proxy)',
    ]);
    _writeHeaderRow(sheet, 1, ['Scope', scopeLabel]);
    _writeHeaderRow(sheet, 2, [
      'Period',
      '${_ymd(startDate)} to ${_ymd(endDate)}',
    ]);
    _writeHeaderRow(sheet, 3, [
      'Sex totals',
      'Male ${bySex['Male']}',
      'Female ${bySex['Female']}',
      'Unknown ${bySex['Unknown']}',
    ]);
    _writeHeaderRow(sheet, 5, [
      'Province / City of origin',
      ...months,
      'Total',
    ]);

    var row = 6;
    final origins = byOriginMonth.keys.toList()..sort();
    for (final origin in origins) {
      final monthMap = byOriginMonth[origin]!;
      var total = 0;
      final cells = <dynamic>[origin];
      for (final m in months) {
        final n = monthMap[m] ?? 0;
        total += n;
        cells.add(n);
      }
      cells.add(total);
      _writeRow(sheet, row++, cells);
    }
    if (origins.isEmpty) {
      _writeRow(sheet, row, [
        '(no domestic-origin check-ins in period)',
        ...List.filled(months.length, 0),
        0,
      ]);
    }

    final gapsSheet = excel['ATMOS_GAPS'];
    final gapList = <String>[
      'No hotel DOT register months in range — filled from attraction/LGU check-ins as proxy.',
      'Official DAE3B.2 template ($fetchedOfficialBytes bytes) could not be merged '
          'by the Excel library — this file is filled with equivalent columns.',
      'Download the blank official template separately if you need the exact DOT layout.',
      'PSA region not collected.',
      'Missing tourist profile / unknown residence: $missingProfile',
      'Foreign / non-domestic skipped: $foreignSkipped',
      'Domestic with empty province/city: $missingOrigin',
      if (hasProxy) kCompanionProxyGapNote,
    ];
    _writeGapsSheet(gapsSheet, gapList);

    _stampLetterhead(excel);
    final bytes = excel.encode() ?? <int>[];
    final filename =
        'dot_dae3b2_domestic_filled_${scopeSlug}_${_ym(startDate)}_to_${_ym(endDate)}.xlsx';

    return DotReportExportResult(
      bytes: bytes,
      filename: filename,
      gaps: gapList,
      summary:
          'DAE 3B.2 filled from check-ins (${origins.length} origins, ${filtered.length} visits)',
      checkInsProcessed: filtered.length,
    );
  }

  List<Map<String, dynamic>> _attachTouristProfiles(
    List<Map<String, dynamic>> checkIns,
    Map<String, Map<String, dynamic>> touristById,
  ) {
    return checkIns.map((c) {
      if (c['touristProfile'] is Map) return c;
      final uid = _userIdFromCheckIn(c);
      if (uid == null) return c;
      final profile = touristById[uid];
      if (profile == null) return c;
      return <String, dynamic>{...c, 'touristProfile': profile};
    }).toList();
  }

  void _setCellValue(Sheet sheet, int row, int col, dynamic value) {
    final cell = sheet.cell(
      CellIndex.indexByColumnRow(columnIndex: col, rowIndex: row),
    );
    if (value == null || (value is String && value.isEmpty)) {
      cell.value = null;
      return;
    }
    if (value is int) {
      cell.value = IntCellValue(value);
    } else if (value is num) {
      cell.value = IntCellValue(value.toInt());
    } else {
      cell.value = TextCellValue(value.toString());
    }
  }

  String _monthName(int month) {
    const names = [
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
    if (month < 1 || month > 12) return '$month';
    return names[month - 1];
  }

  // --- helpers ---

  Excel _decodeOrEmpty(List<int> bytes) {
    try {
      return Excel.decodeBytes(bytes);
    } catch (_) {
      // Corrupt or unsupported workbook — start fresh but still deliver data.
      return Excel.createExcel();
    }
  }

  void _removeSheetIfExists(Excel excel, String name) {
    if (excel.sheets.containsKey(name)) {
      excel.delete(name);
    }
  }

  /// Adds a LETTERHEAD sheet. Official DOT cell positions are left alone.
  /// Zip-filled templates (DAE-1B.2, DAE-3 Form A) are not re-encoded; their
  /// PDF carries the same heading.
  void _stampLetterhead(Excel excel) {
    final head = _activeLetterhead;
    if (head == null) return;
    const name = 'LETTERHEAD';
    final current = excel.getDefaultSheet();
    _removeSheetIfExists(excel, name);
    final sheet = excel[name];
    for (var i = 0; i < head.lines.length; i++) {
      _writeRow(sheet, i, [head.lines[i]]);
    }
    var row = head.lines.length + 1;
    for (final s in head.signatories) {
      _writeRow(sheet, row, [s.caption]);
      _writeRow(sheet, row + 1, [
        s.name.trim().isEmpty ? '' : s.name.trim().toUpperCase(),
      ]);
      _writeRow(sheet, row + 2, [s.role]);
      row += 4;
    }
    sheet.setColumnWidth(0, 46);
    if (current != null &&
        current.isNotEmpty &&
        current != name &&
        excel.sheets.containsKey(current)) {
      excel.setDefaultSheet(current);
    }
  }

  void _writeGapsSheet(Sheet sheet, List<String> gaps) {
    _writeHeaderRow(sheet, 0, ['ATMOS field gaps vs official DOT form']);
    _writeHeaderRow(sheet, 1, [
      'See also docs/DOT_REPORT_ATMOS_FIELD_AUDIT.md in the repo',
    ]);
    for (var i = 0; i < gaps.length; i++) {
      _writeRow(sheet, i + 3, ['${i + 1}', gaps[i]]);
    }
  }

  /// DAE 3B.2 region × month sheet. Region names and month counts each get a column.
  void _writeDae3b2DomesticSheet(
    Sheet sheet, {
    required DotFormCatalogEntry form,
    required DotReportPreviewTable preview,
    required String scopeLabel,
    required DateTime startDate,
    required DateTime endDate,
  }) {
    const orange = 'FFFF7900';
    const cream = 'FFFFF7ED';
    const ink = 'FF171721';
    const muted = 'FF6B7280';
    const white = 'FFFFFFFF';
    const zebra = 'FFFFF7ED';
    const line = 'FFF2D5BD';
    final headers = preview.headers.isEmpty
        ? const ['PH Region of Residence', 'Total Arrivals', 'Guest Nights']
        : preview.headers;
    final lastCol = headers.length - 1;

    CellStyle paint({
      bool bold = false,
      String color = ink,
      String fill = white,
      int size = 11,
      HorizontalAlign align = HorizontalAlign.Left,
    }) {
      final edge = Border(
        borderStyle: BorderStyle.Thin,
        borderColorHex: ExcelColor.fromHexString(line),
      );
      return CellStyle(
        bold: bold,
        fontSize: size,
        fontColorHex: ExcelColor.fromHexString(color),
        backgroundColorHex: ExcelColor.fromHexString(fill),
        horizontalAlign: align,
        verticalAlign: VerticalAlign.Center,
        leftBorder: edge,
        rightBorder: edge,
        topBorder: edge,
        bottomBorder: edge,
      );
    }

    void banner(int row, String text, CellStyle style, double height) {
      for (var c = 0; c <= lastCol; c++) {
        final cell = sheet.cell(
          CellIndex.indexByColumnRow(columnIndex: c, rowIndex: row),
        );
        cell.value = TextCellValue(c == 0 ? text : '');
        cell.cellStyle = style;
      }
      if (lastCol > 0) {
        sheet.merge(
          CellIndex.indexByColumnRow(columnIndex: 0, rowIndex: row),
          CellIndex.indexByColumnRow(columnIndex: lastCol, rowIndex: row),
        );
      }
      sheet.setRowHeight(row, height);
    }

    String day(DateTime d) =>
        '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

    double widthFor(String header, {required bool first}) {
      final h = header.toLowerCase();
      if (first || h.contains('region') || h.contains('detail')) return 36;
      if (h.contains('arrival')) return 16;
      if (h.contains('night')) return 14;
      if (RegExp(r'^\d{4}-\d{2}$').hasMatch(header.trim())) return 12;
      return 16;
    }

    banner(
      0,
      form.title,
      paint(bold: true, color: white, fill: orange, size: 16),
      28,
    );
    banner(
      1,
      '$scopeLabel  ·  ${day(startDate)} → ${day(endDate)}',
      paint(bold: true, color: ink, fill: cream, size: 11),
      20,
    );
    banner(
      2,
      preview.summaryLine,
      paint(color: muted, fill: white, size: 10),
      18,
    );

    for (var c = 0; c < headers.length; c++) {
      final numeric = c > 0;
      final cell = sheet.cell(
        CellIndex.indexByColumnRow(columnIndex: c, rowIndex: 4),
      );
      cell.value = TextCellValue(headers[c]);
      cell.cellStyle = paint(
        bold: true,
        color: white,
        fill: orange,
        size: 11,
        align: numeric ? HorizontalAlign.Right : HorizontalAlign.Left,
      );
      sheet.setColumnWidth(c, widthFor(headers[c], first: c == 0));
    }
    sheet.setRowHeight(4, 22);

    void writeBody(int rowIndex, List<String> values, {required bool total, required bool band}) {
      final fill = total ? cream : (band ? zebra : white);
      for (var c = 0; c < headers.length; c++) {
        final raw = c < values.length ? values[c] : '';
        final count = c == 0 ? null : int.tryParse(raw.trim());
        final cell = sheet.cell(
          CellIndex.indexByColumnRow(columnIndex: c, rowIndex: rowIndex),
        );
        cell.value = count == null ? TextCellValue(raw) : IntCellValue(count);
        cell.cellStyle = paint(
          bold: total || c > 0,
          color: total && c > 0 ? orange : ink,
          fill: fill,
          size: total ? 12 : 11,
          align: c == 0 ? HorizontalAlign.Left : HorizontalAlign.Right,
        );
      }
      sheet.setRowHeight(rowIndex, total ? 22 : 18);
    }

    for (var i = 0; i < preview.rows.length; i++) {
      writeBody(5 + i, preview.rows[i], total: false, band: i.isOdd);
    }
    if (preview.footer != null) {
      writeBody(
        5 + preview.rows.length,
        preview.footer!,
        total: true,
        band: false,
      );
    }
  }

  /// Readable VAR 4 / VAR 5 sheet: wide label column and visit counts.
  /// Same rows as the dashboard preview. LGU, OPTACA, and Governor share it.
  void _writeVar4DomesticSheet(
    Sheet sheet, {
    required DotFormCatalogEntry form,
    required DotReportPreviewTable preview,
    required String scopeLabel,
    required DateTime startDate,
    required DateTime endDate,
  }) {
    const orange = 'FFFF7900';
    const cream = 'FFFFF7ED';
    const ink = 'FF171721';
    const muted = 'FF6B7280';
    const white = 'FFFFFFFF';
    const zebra = 'FFFFF7ED';
    const line = 'FFF2D5BD';

    CellStyle paint({
      bool bold = false,
      String color = ink,
      String fill = white,
      int size = 11,
      HorizontalAlign align = HorizontalAlign.Left,
    }) {
      final edge = Border(
        borderStyle: BorderStyle.Thin,
        borderColorHex: ExcelColor.fromHexString(line),
      );
      return CellStyle(
        bold: bold,
        fontSize: size,
        fontColorHex: ExcelColor.fromHexString(color),
        backgroundColorHex: ExcelColor.fromHexString(fill),
        horizontalAlign: align,
        verticalAlign: VerticalAlign.Center,
        leftBorder: edge,
        rightBorder: edge,
        topBorder: edge,
        bottomBorder: edge,
      );
    }

    void banner(int row, String text, CellStyle style, double height) {
      for (var c = 0; c < 2; c++) {
        final cell = sheet.cell(
          CellIndex.indexByColumnRow(columnIndex: c, rowIndex: row),
        );
        cell.value = TextCellValue(c == 0 ? text : '');
        cell.cellStyle = style;
      }
      sheet.merge(
        CellIndex.indexByColumnRow(columnIndex: 0, rowIndex: row),
        CellIndex.indexByColumnRow(columnIndex: 1, rowIndex: row),
      );
      sheet.setRowHeight(row, height);
    }

    String day(DateTime d) =>
        '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

    banner(
      0,
      form.title,
      paint(bold: true, color: white, fill: orange, size: 16),
      28,
    );
    banner(
      1,
      '$scopeLabel  ·  ${day(startDate)} → ${day(endDate)}',
      paint(bold: true, color: ink, fill: cream, size: 11),
      20,
    );
    banner(
      2,
      preview.summaryLine,
      paint(color: muted, fill: white, size: 10),
      18,
    );

    final headerStyle = paint(
      bold: true,
      color: white,
      fill: orange,
      size: 11,
    );
    final originHeader = preview.headers.isNotEmpty
        ? preview.headers.first
        : 'Origin (city / province)';
    final visitsHeader =
        preview.headers.length > 1 ? preview.headers[1] : 'Visits';
    final originHead = sheet.cell(
      CellIndex.indexByColumnRow(columnIndex: 0, rowIndex: 4),
    );
    originHead.value = TextCellValue(originHeader);
    originHead.cellStyle = headerStyle;
    final visitsHead = sheet.cell(
      CellIndex.indexByColumnRow(columnIndex: 1, rowIndex: 4),
    );
    visitsHead.value = TextCellValue(visitsHeader);
    visitsHead.cellStyle = paint(
      bold: true,
      color: white,
      fill: orange,
      size: 11,
      align: HorizontalAlign.Right,
    );
    sheet.setRowHeight(4, 22);

    for (var i = 0; i < preview.rows.length; i++) {
      final row = preview.rows[i];
      final fill = i.isOdd ? zebra : white;
      final origin = row.isEmpty ? '' : row.first;
      final visits = row.length > 1 ? row[1] : '';
      final originCell = sheet.cell(
        CellIndex.indexByColumnRow(columnIndex: 0, rowIndex: 5 + i),
      );
      originCell.value = TextCellValue(origin);
      originCell.cellStyle = paint(fill: fill, size: 11);
      final visitsCell = sheet.cell(
        CellIndex.indexByColumnRow(columnIndex: 1, rowIndex: 5 + i),
      );
      final count = int.tryParse(visits.trim());
      visitsCell.value =
          count == null ? TextCellValue(visits) : IntCellValue(count);
      visitsCell.cellStyle = paint(
        bold: true,
        fill: fill,
        size: 11,
        align: HorizontalAlign.Right,
      );
      sheet.setRowHeight(5 + i, 18);
    }

    if (preview.footer != null) {
      final r = 5 + preview.rows.length;
      final label = preview.footer!.isEmpty ? 'TOTAL' : preview.footer!.first;
      final visits = preview.footer!.length > 1 ? preview.footer![1] : '';
      final labelCell = sheet.cell(
        CellIndex.indexByColumnRow(columnIndex: 0, rowIndex: r),
      );
      labelCell.value = TextCellValue(label);
      labelCell.cellStyle = paint(bold: true, fill: cream, size: 12);
      final totalCell = sheet.cell(
        CellIndex.indexByColumnRow(columnIndex: 1, rowIndex: r),
      );
      final count = int.tryParse(visits.trim());
      totalCell.value =
          count == null ? TextCellValue(visits) : IntCellValue(count);
      totalCell.cellStyle = paint(
        bold: true,
        color: orange,
        fill: cream,
        size: 12,
        align: HorizontalAlign.Right,
      );
      sheet.setRowHeight(r, 22);
    }

    sheet.setColumnWidth(0, 46);
    sheet.setColumnWidth(1, 16);
  }

  void _writeHeaderRow(Sheet sheet, int row, List<dynamic> values) {
    _writeRow(sheet, row, values);
  }

  void _writeRow(Sheet sheet, int row, List<dynamic> values) {
    for (var c = 0; c < values.length; c++) {
      final v = values[c];
      final cell = sheet.cell(
        CellIndex.indexByColumnRow(columnIndex: c, rowIndex: row),
      );
      if (v == null) continue;
      if (v is int) {
        cell.value = IntCellValue(v);
      } else if (v is num) {
        cell.value = IntCellValue(v.toInt());
      } else {
        cell.value = TextCellValue(v.toString());
      }
    }
  }

  List<Map<String, dynamic>> _checkInsInRange(
    List<Map<String, dynamic>> checkIns,
    DateTime start,
    DateTime end, {
    DateTime? Function(Map<String, dynamic> checkIn)? parseTimestamp,
  }) {
    final startNorm = DateTime(start.year, start.month, start.day);
    final endNorm = DateTime(end.year, end.month, end.day, 23, 59, 59, 999);
    return checkIns.where((c) {
      final t = parseTimestamp?.call(c) ?? parseCheckInTimestampFromMap(c);
      if (t == null) return false;
      return !t.isBefore(startNorm) && !t.isAfter(endNorm);
    }).toList();
  }

  String _monthKeyFromCheckIn(Map<String, dynamic> c) {
    final t = parseCheckInTimestampFromMap(c) ?? DateTime.now();
    return _ym(t);
  }

  Map<String, Map<String, dynamic>> _indexTourists(
    List<Map<String, dynamic>> tourists,
  ) {
    final map = <String, Map<String, dynamic>>{};
    for (final t in tourists) {
      final id = t['id']?.toString() ??
          t['uid']?.toString() ??
          t['userId']?.toString() ??
          t['firebaseUid']?.toString() ??
          '';
      if (id.isNotEmpty) map[id] = t;
      final touristId = t['tourist_id']?.toString() ?? t['touristId']?.toString();
      if (touristId != null && touristId.isNotEmpty) map[touristId] = t;
      final firebaseUid = t['firebaseUid']?.toString();
      if (firebaseUid != null && firebaseUid.isNotEmpty) map[firebaseUid] = t;
    }
    return map;
  }

  String? _userIdFromCheckIn(Map<String, dynamic> c) {
    final uid = c['userId']?.toString() ??
        c['user_id']?.toString() ??
        c['tourist_id']?.toString() ??
        c['touristId']?.toString();
    if (uid == null || uid.trim().isEmpty) return null;
    return uid.trim();
  }

  bool _isDomesticTourist(Map<String, dynamic> t) {
    if (t['isLocal'] == true) return true;
    final localOrForeign = (t['localOrForeign']?.toString() ?? '').toLowerCase();
    if (localOrForeign.contains('local') || localOrForeign.contains('domestic')) {
      return true;
    }
    if (localOrForeign.contains('foreign')) return false;
    final country = (t['country']?.toString() ?? '').toLowerCase();
    if (country.contains('philippin') || country == 'ph' || country == 'phl') {
      return true;
    }
    final nationality = (t['nationality']?.toString() ?? '').toLowerCase();
    if (nationality.contains('filipino') || nationality.contains('philippin')) {
      return true;
    }
    // Unknown — treat as domestic only if explicitly local flags above.
    return false;
  }

  String _domesticOriginLabel(Map<String, dynamic> t) {
    final province = (t['province']?.toString() ?? '').trim();
    final city = (t['city']?.toString() ?? t['municipality']?.toString() ?? '')
        .trim();
    if (province.isNotEmpty && city.isNotEmpty) return '$province / $city';
    if (province.isNotEmpty) return province;
    if (city.isNotEmpty) return city;
    return '';
  }

  List<String> _monthKeysBetween(DateTime start, DateTime end) {
    final keys = <String>[];
    var cursor = DateTime(start.year, start.month, 1);
    final last = DateTime(end.year, end.month, 1);
    while (!cursor.isAfter(last)) {
      keys.add(_ym(cursor));
      cursor = DateTime(cursor.year, cursor.month + 1, 1);
    }
    return keys;
  }

  String _ym(DateTime d) =>
      '${d.year}-${d.month.toString().padLeft(2, '0')}';

  String _ymd(DateTime d) =>
      '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
}
