import 'dart:typed_data';

import 'package:atmos_trs_system/data/misamis_occidental_municipalities.dart';
import 'package:atmos_trs_system/models/municipality.dart';
import 'package:atmos_trs_system/utils/municipality_helper.dart';

/// Who is issuing the generated DOT report.
enum DotReportLetterheadKind { lgu, establishment, province }

/// One signature block under the report (name may be blank for a wet signature).
class DotReportSignatory {
  const DotReportSignatory({
    required this.caption,
    required this.role,
    this.name = '',
    this.signaturePng,
    this.showOnPdf = true,
  });

  /// e.g. "Prepared by", "Noted by".
  final String caption;

  /// Printed designation, e.g. "City Tourism Officer", "Manager".
  final String role;

  final String name;

  /// Drawn signature printed above [name]. Null leaves a blank line.
  final Uint8List? signaturePng;

  /// False when a saved signature image is already printed for this person.
  final bool showOnPdf;
}

/// Official heading printed on LGU and establishment DOT reports.
class DotReportLetterhead {
  const DotReportLetterhead({
    required this.kind,
    required this.lines,
    this.signatories = const [],
    this.governmentSeals = false,
  });

  final DotReportLetterheadKind kind;

  /// Centered heading, top to bottom.
  final List<String> lines;

  final List<DotReportSignatory> signatories;

  /// Provincial seal and tourism logo beside a government heading.
  final bool governmentSeals;

  static const republic = 'Republic of the Philippines';
  static const provinceLine = 'PROVINCE OF MISAMIS OCCIDENTAL';

  /// City or municipal tourism office. [municipalityName] is a display name
  /// ("Oroquieta City", "Aloran") or a canonical id.
  static DotReportLetterhead lgu({
    required String municipalityName,
    String officerName = '',
    String mayorName = '',
    Uint8List? officerSignature,
    Uint8List? mayorSignature,
  }) {
    final office = lguOfficeFor(municipalityName);
    return DotReportLetterhead(
      kind: DotReportLetterheadKind.lgu,
      governmentSeals: true,
      lines: [
        republic,
        provinceLine,
        office.heading,
        office.officeLine,
      ],
      signatories: [
        DotReportSignatory(
          caption: 'Prepared by',
          role: office.officerRole,
          name: officerName.trim(),
          signaturePng: officerSignature,
        ),
        DotReportSignatory(
          caption: 'Noted by',
          role: office.mayorRole,
          name: mayorName.trim(),
          signaturePng: mayorSignature,
        ),
      ],
    );
  }

  /// Provincial Tourism / OPTACA / Governor compilations.
  static const DotReportLetterhead province = DotReportLetterhead(
    kind: DotReportLetterheadKind.province,
    governmentSeals: true,
    lines: [
      republic,
      provinceLine,
      'PROVINCIAL TOURISM OFFICE',
    ],
  );

  /// Hotel or other accommodation establishment issuing its own register report.
  static DotReportLetterhead establishment({
    required String name,
    String municipalityName = '',
    String barangay = '',
    String managerName = '',
    Uint8List? managerSignature,
    bool showManagerOnPdf = true,
  }) {
    final place = establishmentPlaceLine(
      barangay: barangay,
      municipalityName: municipalityName,
    );
    final title = name.trim().isEmpty ? 'Accommodation Establishment' : name.trim();
    return DotReportLetterhead(
      kind: DotReportLetterheadKind.establishment,
      lines: [
        title,
        if (place.isNotEmpty) place,
        'Province of Misamis Occidental',
      ],
      signatories: [
        DotReportSignatory(
          caption: 'Prepared and certified by',
          role: 'Manager',
          name: managerName.trim(),
          signaturePng: managerSignature,
          showOnPdf: showManagerOnPdf,
        ),
      ],
    );
  }
}

class LguOfficeHeading {
  const LguOfficeHeading({
    required this.heading,
    required this.officeLine,
    required this.officerRole,
    required this.mayorRole,
    required this.isCity,
  });

  final String heading;
  final String officeLine;
  final String officerRole;
  final String mayorRole;
  final bool isCity;
}

/// Resolves "Oroquieta City" / "oroquieta" to the official office lines.
LguOfficeHeading lguOfficeFor(String municipalityName) {
  final match = _matchMunicipality(municipalityName);
  if (match != null) {
    return match.isCity ? _cityOffice(match.name) : _municipalOffice(match.name);
  }
  final raw = municipalityName.trim();
  final looksCity = RegExp(r'\bcity\b', caseSensitive: false).hasMatch(raw);
  if (looksCity) return _cityOffice(raw);
  if (raw.isEmpty) {
    return const LguOfficeHeading(
      heading: 'MUNICIPAL TOURISM OFFICE',
      officeLine: 'Office of the Municipal Tourism Officer',
      officerRole: 'Municipal Tourism Officer',
      mayorRole: 'Municipal Mayor',
      isCity: false,
    );
  }
  return _municipalOffice(raw);
}

String establishmentPlaceLine({
  String barangay = '',
  String municipalityName = '',
}) {
  final b = barangay.trim();
  final m = municipalityName.trim();
  if (b.isEmpty && m.isEmpty) return '';
  if (b.isEmpty) return m;
  final lower = b.toLowerCase();
  final brgy = lower.startsWith('brgy') || lower.startsWith('barangay')
      ? b
      : 'Barangay $b';
  if (m.isEmpty) return brgy;
  return '$brgy, $m';
}

Municipality? _matchMunicipality(String raw) {
  final text = raw.trim();
  if (text.isEmpty) return null;
  final id = normalizeMunicipalityId(getMunicipalityIdFromName(text));
  final direct = normalizeMunicipalityId(text);
  for (final m in getMisamisOccidentalMunicipalities()) {
    final mid = normalizeMunicipalityId(m.id);
    if (id.isNotEmpty && mid == id) return m;
    if (direct.isNotEmpty && mid == direct) return m;
    if (m.name.trim().toLowerCase() == text.toLowerCase()) return m;
  }
  return null;
}

LguOfficeHeading _cityOffice(String name) {
  final base = name
      .replaceAll(RegExp(r'\s+city\s*$', caseSensitive: false), '')
      .trim();
  final label = (base.isEmpty ? name : base).toUpperCase();
  return LguOfficeHeading(
    heading: 'CITY OF $label',
    officeLine: 'Office of the City Tourism Officer',
    officerRole: 'City Tourism Officer',
    mayorRole: 'City Mayor',
    isCity: true,
  );
}

LguOfficeHeading _municipalOffice(String name) {
  return LguOfficeHeading(
    heading: 'MUNICIPALITY OF ${name.trim().toUpperCase()}',
    officeLine: 'Office of the Municipal Tourism Officer',
    officerRole: 'Municipal Tourism Officer',
    mayorRole: 'Municipal Mayor',
    isCity: false,
  );
}
