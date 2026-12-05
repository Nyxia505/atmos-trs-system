import 'dart:io';

import 'package:atmos_trs_system/utils/dot_report_export_service.dart';
import 'package:excel/excel.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('DAE-3 sheet keeps province, municipality, and hotel names readable', () {
    final bytes = File('forms_format/DAE-3-FORM.xlsx').readAsBytesSync();
    final excel = Excel.decodeBytes(bytes);
    final sheet = excel['DAE3'];
    applyDae3ReadableColumns(sheet);
    final saved = Excel.decodeBytes(excel.encode()!);
    final out = saved['DAE3'];

    expect(out.getColumnWidth(1), greaterThan(20));
    expect(out.getColumnWidth(2), greaterThan(16));
    expect(out.getColumnWidth(5), greaterThan(28));
    expect(out.getColumnWidth(8), greaterThan(14));
  });
}
