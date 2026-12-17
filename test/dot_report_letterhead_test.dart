import 'dart:io';

import 'package:excel/excel.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:atmos_trs_system/config/supabase_report_templates_config.dart';
import 'package:atmos_trs_system/utils/dot_report_export_service.dart';
import 'package:atmos_trs_system/utils/dot_report_letterhead.dart';
import 'package:atmos_trs_system/utils/dot_report_pdf_export.dart';
import 'package:atmos_trs_system/utils/dot_report_preview.dart';
import 'package:atmos_trs_system/utils/mice_report_query.dart';

void main() {
  test('city letterhead uses the city tourism office and mayor', () {
    final head = DotReportLetterhead.lgu(
      municipalityName: 'Oroquieta City',
      officerName: 'Ana Reyes',
      mayorName: 'Luis Cruz',
    );
    expect(head.governmentSeals, isTrue);
    expect(head.lines, [
      'Republic of the Philippines',
      'PROVINCE OF MISAMIS OCCIDENTAL',
      'CITY OF OROQUIETA',
      'Office of the City Tourism Officer',
    ]);
    expect(head.signatories.map((s) => s.role), [
      'City Tourism Officer',
      'City Mayor',
    ]);
    expect(head.signatories.map((s) => s.caption), ['Prepared by', 'Noted by']);
    expect(head.signatories.first.name, 'Ana Reyes');
  });

  test('municipality letterhead uses the municipal tourism office', () {
    final head = DotReportLetterhead.lgu(municipalityName: 'aloran');
    expect(head.lines[2], 'MUNICIPALITY OF ALORAN');
    expect(head.lines[3], 'Office of the Municipal Tourism Officer');
    expect(head.signatories.last.role, 'Municipal Mayor');
  });

  test('establishment letterhead uses the business name and manager', () {
    final head = DotReportLetterhead.establishment(
      name: 'Hotel Bijoux',
      municipalityName: 'Oroquieta City',
      barangay: 'Poblacion',
      managerName: 'Mara Santos',
    );
    expect(head.governmentSeals, isFalse);
    expect(head.lines, [
      'Hotel Bijoux',
      'Barangay Poblacion, Oroquieta City',
      'Province of Misamis Occidental',
    ]);
    expect(head.signatories.single.role, 'Manager');
    expect(head.signatories.single.caption, 'Prepared and certified by');
    expect(head.signatories.single.showOnPdf, isTrue);
  });

  test('PDF builds with an LGU letterhead', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final form = DotReportType.var4DomesticTravelers.catalogEntry;
    final bytes = await buildDotReportPdfBytes(
      form: form,
      preview: const DotReportPreviewTable(
        title: 'VAR-4',
        headers: ['Origin', 'Visits'],
        rows: [
          ['Misamis Occidental', '3'],
        ],
        summaryLine: '1 origin',
      ),
      scopeLabel: 'Oroquieta City',
      startDate: DateTime(2026, 10, 1),
      endDate: DateTime(2026, 10, 31),
      letterhead: DotReportLetterhead.lgu(
        municipalityName: 'Oroquieta City',
        officerName: 'Ana Reyes',
        mayorName: 'Luis Cruz',
      ),
    );
    expect(String.fromCharCodes(bytes.take(5)), '%PDF-');
    expect(bytes.length, greaterThan(800));
  });

  test('CUS workbook gains a LETTERHEAD sheet', () {
    final template = File('forms_format/CUS-FORM-MICE-UTILIZATION-SURVEY-FORM.xlsx');
    final result = DotReportExportService().buildCusWorkbook(
      templateBytes: template.existsSync() ? template.readAsBytesSync() : null,
      mice: MiceReportData.empty,
      scopeLabel: 'Oroquieta City',
      scopeSlug: 'oroquieta',
      startDate: DateTime(2026, 10, 1),
      endDate: DateTime(2026, 10, 31),
      letterhead: DotReportLetterhead.lgu(
        municipalityName: 'Oroquieta City',
        officerName: 'Ana Reyes',
        mayorName: 'Luis Cruz',
      ),
    );
    final book = Excel.decodeBytes(result.bytes);
    expect(book.tables.keys, contains('LETTERHEAD'));
    final sheet = book['LETTERHEAD'];
    final top = sheet.cell(CellIndex.indexByString('A1')).value?.toString() ?? '';
    expect(top, contains('Republic of the Philippines'));
    final noted = sheet.rows.expand((r) => r).map((c) => c?.value?.toString() ?? '').join('\n');
    expect(noted, contains('ANA REYES'));
    expect(noted, contains('City Mayor'));
  });
}
