import 'package:atmos_trs_system/config/supabase_report_templates_config.dart';
import 'package:atmos_trs_system/utils/dot_report_export_service.dart';
import 'package:excel/excel.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('VAR 4 workbook keeps origin and visits in wide columns', () async {
    final service = DotReportExportService();
    addTearDown(service.dispose);
    final form = kDotFormCatalog.firstWhere((entry) => entry.id == 'var4');
    final result = await service.exportCatalog(
      form: form,
      startDate: DateTime(2026, 10, 1),
      endDate: DateTime(2026, 12, 5),
      checkIns: const [],
      tourists: const [],
      catalogSpots: const [],
      scopeLabel: 'Misamis Occidental (OPTACA)',
      scopeSlug: 'misamis',
    );

    final book = Excel.decodeBytes(result.bytes);
    final sheet = book['ATMOS_DATA'];
    String text(int row, int col) {
      return sheet
              .cell(CellIndex.indexByColumnRow(columnIndex: col, rowIndex: row))
              .value
              ?.toString() ??
          '';
    }

    expect(text(0, 0), contains('Domestic Travelers'));
    expect(text(1, 0), contains('Misamis Occidental'));
    expect(text(1, 0), contains('2026-10-01'));
    expect(text(4, 0), contains('Origin'));
    expect(text(4, 1), contains('Visits'));
    expect(sheet.getColumnWidth(0), greaterThan(30));
    expect(sheet.getColumnWidth(1), greaterThan(12));
  });

  test('VAR 5 workbook keeps country and visits in wide columns', () async {
    final service = DotReportExportService();
    addTearDown(service.dispose);
    final form = kDotFormCatalog.firstWhere((entry) => entry.id == 'var5');
    final result = await service.exportCatalog(
      form: form,
      startDate: DateTime(2026, 10, 1),
      endDate: DateTime(2026, 12, 5),
      checkIns: const [],
      tourists: const [],
      catalogSpots: const [],
      scopeLabel: 'Oroquieta City, Misamis Occidental',
      scopeSlug: 'oroquieta',
    );

    final book = Excel.decodeBytes(result.bytes);
    final sheet = book['ATMOS_DATA'];
    String text(int row, int col) {
      return sheet
              .cell(CellIndex.indexByColumnRow(columnIndex: col, rowIndex: row))
              .value
              ?.toString() ??
          '';
    }

    expect(text(0, 0), contains('International Visitors'));
    expect(text(1, 0), contains('Oroquieta City'));
    expect(text(4, 0), contains('Country'));
    expect(text(4, 1), contains('Visits'));
    expect(sheet.getColumnWidth(0), greaterThan(30));
    expect(sheet.getColumnWidth(1), greaterThan(12));
  });

  test('DAE 3B.2 workbook keeps region names in a wide column', () async {
    final service = DotReportExportService();
    addTearDown(service.dispose);
    final form = kDotFormCatalog.firstWhere((entry) => entry.id == 'dae3b2_domestic');
    final result = await service.exportCatalog(
      form: form,
      startDate: DateTime(2026, 10, 1),
      endDate: DateTime(2026, 12, 5),
      checkIns: const [],
      tourists: const [],
      catalogSpots: const [],
      scopeLabel: 'Misamis Occidental (OPTACA)',
      scopeSlug: 'misamis_occidental_optaca',
    );

    final book = Excel.decodeBytes(result.bytes);
    final sheet = book['ATMOS_DATA'];
    String text(int row, int col) {
      return sheet
              .cell(CellIndex.indexByColumnRow(columnIndex: col, rowIndex: row))
              .value
              ?.toString() ??
          '';
    }

    expect(text(0, 0), contains('DAE 3B.2'));
    expect(text(1, 0), contains('Misamis Occidental'));
    expect(text(1, 0), contains('2026-10-01'));
    expect(sheet.getColumnWidth(0), greaterThan(28));
  });
}
