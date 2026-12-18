import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:atmos_trs_system/config/mice_event_types.dart';
import 'package:atmos_trs_system/config/supabase_report_templates_config.dart';
import 'package:atmos_trs_system/data/misamis_occidental_municipalities.dart';
import 'package:atmos_trs_system/models/sign_off.dart';
import 'package:atmos_trs_system/services/establishment_approval_service.dart';
import 'package:atmos_trs_system/services/lgu_checkin_report_query.dart';
import 'package:atmos_trs_system/services/sign_off_service.dart';
import 'package:atmos_trs_system/utils/dot_report_entity_scope.dart';
import 'package:atmos_trs_system/utils/dot_report_letterhead.dart';
import 'package:atmos_trs_system/utils/dot_report_export_service.dart';
import 'package:atmos_trs_system/utils/dot_report_pdf_export.dart';
import 'package:atmos_trs_system/utils/dot_report_preview.dart';
import 'package:atmos_trs_system/utils/portal_summary_dot_export.dart';
import 'package:atmos_trs_system/utils/portal_summary_dot_report.dart';
import 'package:trip_plan/services/reports/report_format.dart';
import 'package:trip_plan/services/reports/report_models.dart';
import 'package:trip_plan/services/reports/reports_service.dart';
import 'package:atmos_trs_system/utils/dot_var2_visitor_record_report.dart';
import 'package:atmos_trs_system/utils/ae_register_report_query.dart';
import 'package:atmos_trs_system/utils/mice_report_query.dart';
import 'package:atmos_trs_system/utils/municipality_helper.dart';
import 'package:atmos_trs_system/utils/pdf_file_download.dart';
import 'package:atmos_trs_system/utils/xlsx_file_download.dart';
import 'package:atmos_trs_system/widgets/atmos_table_kit.dart';
import 'package:atmos_trs_system/widgets/sign_off/signature_pad.dart';
import 'package:atmos_trs_system/widgets/dot_report_form_type_dropdown.dart';

/// Shared DOT / DAE export panel for LGU (municipal) and Governor (provincial).
class DotReportExportPanel extends StatefulWidget {
  const DotReportExportPanel({
    super.key,
    required this.primaryColor,
    required this.textDark,
    required this.textMuted,
    required this.borderColor,
    required this.scopeLabel,
    required this.scopeSlug,
    required this.isProvincial,
    required this.isMobile,
    required this.checkIns,
    required this.tourists,
    required this.catalogSpots,
    this.municipalityId,
    this.parseTimestamp,
    this.wrapPanel,
    this.lockedEstablishment,
    this.allowedFormIds,
    this.extraFillFormsBuilder,
    this.compactChrome = false,
  });

  final Color primaryColor;
  final Color textDark;
  final Color textMuted;
  final Color borderColor;
  final String scopeLabel;
  final String scopeSlug;
  final bool isProvincial;
  final bool isMobile;
  final List<Map<String, dynamic>> checkIns;
  final List<Map<String, dynamic>> tourists;
  final List<DotVar2SpotCatalogEntry> catalogSpots;
  /// LGU municipality id — used for ranged Firestore check-in fetch.
  final String? municipalityId;
  final DateTime? Function(Map<String, dynamic> checkIn)? parseTimestamp;
  final Widget Function(Widget child)? wrapPanel;

  /// Establishment dashboard: scope fixed to this AE (scope pickers hidden).
  final DotReportEntityOption? lockedEstablishment;

  /// Restricts the form list (catalog ids). Null = full catalog.
  final Set<String>? allowedFormIds;

  /// OPTACA portal: Events & Announcements and Matrix Fares in Fill forms for.
  /// When null those dropdown items are hidden (LGU / hotel dashboards).
  final Widget Function(BuildContext context, DotReportEntityKind kind)?
      extraFillFormsBuilder;

  /// OPTACA portal only: hide helper copy that duplicates titles, cards, and
  /// preview tables. PDF / Excel still receive the same summary data.
  final bool compactChrome;

  @override
  State<DotReportExportPanel> createState() => _DotReportExportPanelState();
}

enum _DotExportOp { excel, pdf, blank }

class _DotReportExportPanelState extends State<DotReportExportPanel> {
  final _service = DotReportExportService();
  final _formSearchController = TextEditingController();
  late DotFormCatalogEntry _selected;
  DateTime? _start;
  DateTime? _end;
  /// Only one export runs at a time; labels/spinners follow this op.
  _DotExportOp? _activeExport;
  bool get _busy => _activeExport != null;
  bool get _excelBusy => _activeExport == _DotExportOp.excel;
  bool get _pdfBusy => _activeExport == _DotExportOp.pdf;
  static const _kPaperPrefKey = 'dot_report_pdf_paper_size';
  DotPdfPaperSize _paperSize = DotPdfPaperSize.a4;
  String? _lastGapsPreview;
  DotReportPreviewTable? _preview;
  List<DotReportPreviewTable> _previewTables = const [];
  bool _previewLoading = false;
  bool _gapsExpanded = false;
  int _previewSeq = 0;
  /// Last portal summary dataset used for preview. Excel and PDF reuse this
  /// so all three outputs share the same filtered rows.
  ReportDataset? _portalDataset;
  String? _portalCacheKey;

  /// all | spot | establishment
  DotReportEntityKind _entityKind = DotReportEntityKind.all;
  DotReportEntityOption? _selectedEntity;
  /// Provincial only: narrow spot/AE lists to one LGU (empty = all LGUs).
  String _entityMunicipalityFilter = '';
  List<DotReportEntityOption> _establishments = const [];
  Set<String> _miceVenueIds = const {};
  StreamSubscription<List<EstablishmentRegistryEntry>>? _estSub;

  // CUS MICE options.
  static const _kCusLayoutPrefKey = 'dot_report_cus_layout';
  final Set<MiceCategory> _miceCategories = {};
  bool _miceIncludeDrafts = true;
  CusLayout _cusLayout = CusLayout.summaryAndVenues;
  final _officerController = TextEditingController();
  final _mayorController = TextEditingController();
  final _managerController = TextEditingController();
  final _officerPad = SignaturePadController();
  final _mayorPad = SignaturePadController();
  final _managerPad = SignaturePadController();
  Uint8List? _officerSignature;
  Uint8List? _mayorSignature;
  Uint8List? _managerSignature;
  Timer? _signatureSaveTimer;

  bool get _locked => widget.lockedEstablishment != null;
  bool get _isCus => _selected.reportType == DotReportType.cusMice;

  String get _signatoryPrefKey {
    final slug = widget.scopeSlug.trim().isEmpty ? 'default' : widget.scopeSlug.trim();
    return 'dot_report_cus_signatories_$slug';
  }

  List<DotFormCatalogEntry> get _catalog {
    final allowed = widget.allowedFormIds;
    if (allowed == null) return kDotFormCatalog;
    return [for (final f in kDotFormCatalog) if (allowed.contains(f.id)) f];
  }

  /// Spot / municipality-spots scope lists VAR only. Establishment scope lists
  /// DAE and CUS. All spots and establishments lists every family.
  List<DotFormCatalogEntry> get _scopedCatalog {
    final base = _catalog;
    return switch (_entityKind) {
      DotReportEntityKind.spot || DotReportEntityKind.municipalitySpots => [
          for (final f in base)
            if (f.category == DotFormCategory.attraction) f,
        ],
      DotReportEntityKind.establishment => [
          for (final f in base)
            if (f.category == DotFormCategory.accommodation ||
                f.category == DotFormCategory.mice)
              f,
        ],
      DotReportEntityKind.all => base,
      DotReportEntityKind.eventsAnnouncements ||
      DotReportEntityKind.matrixFares =>
        PortalSummaryDotReport.formsFor(_entityKind),
    };
  }

  bool get _isAttractionScope =>
      _entityKind == DotReportEntityKind.spot ||
      _entityKind == DotReportEntityKind.municipalitySpots;

  bool get _isExtraFillScope => _entityKind.isPortalSummary;

  bool get _showExtraFillItems =>
      !_locked && widget.extraFillFormsBuilder != null;

  /// Municipality id used for "all spots in municipality" / LGU filter.
  String get _resolvedMunicipalityFilter {
    if (!widget.isProvincial) {
      return normalizeMunicipalityId(widget.municipalityId);
    }
    return normalizeMunicipalityId(_entityMunicipalityFilter);
  }

  String get _resolvedMunicipalityDisplayName {
    final mid = _resolvedMunicipalityFilter;
    if (mid.isNotEmpty) {
      return DotReportEntityScope.municipalityDisplayName(mid);
    }
    if (!widget.isProvincial) return widget.scopeLabel;
    return '';
  }

  void _syncFormToScope() {
    final forms = _scopedCatalog;
    if (forms.isEmpty) return;
    if (forms.any((f) => f.id == _selected.id)) return;
    _selected = forms.first;
    _formSearchController.text = _selected.title;
  }

  @override
  void initState() {
    super.initState();
    final catalog = _catalog;
    _selected = catalog.isEmpty ? kDotFormCatalogById['var2']! : catalog.first;
    _formSearchController.text = _selected.title;
    final now = DateTime.now();
    _start = DateTime(now.year, now.month, 1);
    _end = DateTime(now.year, now.month, now.day);
    if (_locked) {
      _entityKind = DotReportEntityKind.establishment;
      _selectedEntity = widget.lockedEstablishment;
    } else {
      _subscribeEstablishments();
    }
    _syncFormToScope();
    _officerPad.addListener(_scheduleSignatureCapture);
    _mayorPad.addListener(_scheduleSignatureCapture);
    _managerPad.addListener(_scheduleSignatureCapture);
    unawaited(_refreshPreview());
    unawaited(_loadPaperSize());
  }

  Future<void> _loadPaperSize() async {
    final prefs = await SharedPreferences.getInstance();
    final saved = DotPdfPaperSizeX.fromName(prefs.getString(_kPaperPrefKey));
    final layout = CusLayout.values.firstWhere(
      (l) => l.name == prefs.getString(_kCusLayoutPrefKey),
      orElse: () => CusLayout.summaryAndVenues,
    );
    final names = prefs.getStringList(_signatoryPrefKey) ?? const [];
    final managerKey = _managerPrefKey;
    final manager = managerKey == null ? '' : (prefs.getString(managerKey) ?? '');
    final officerPng = _decodePng(prefs.getString(_officerSigKey));
    final mayorPng = _decodePng(prefs.getString(_mayorSigKey));
    final managerPng = managerKey == null ? null : _decodePng(prefs.getString('${managerKey}_png'));
    if (!mounted) return;
    setState(() {
      _paperSize = saved;
      _cusLayout = layout;
      _officerSignature = officerPng;
      _mayorSignature = mayorPng;
      _managerSignature = managerPng;
    });
    if (names.isNotEmpty && _officerController.text.isEmpty) _officerController.text = names.first;
    if (names.length > 1 && _mayorController.text.isEmpty) _mayorController.text = names[1];
    if (manager.isNotEmpty && _managerController.text.isEmpty) {
      _managerController.text = manager;
    }
  }

  String? get _managerPrefKey {
    final id = widget.lockedEstablishment?.id.trim() ?? '';
    if (id.isEmpty) return null;
    return 'dot_report_manager_signatory_$id';
  }

  String get _officerSigKey => '${_signatoryPrefKey}_officer_png';
  String get _mayorSigKey => '${_signatoryPrefKey}_mayor_png';

  Uint8List? _decodePng(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    try {
      final bytes = base64Decode(raw);
      return bytes.isEmpty ? null : bytes;
    } catch (_) {
      return null;
    }
  }

  void _scheduleSignatureCapture() {
    _signatureSaveTimer?.cancel();
    _signatureSaveTimer = Timer(const Duration(milliseconds: 450), () {
      unawaited(_captureSignatures());
    });
  }

  Future<void> _captureSignatures() async {
    Future<Uint8List?> take(SignaturePadController pad, Uint8List? current) async {
      if (pad.isEmpty) return current;
      return await pad.toPng() ?? current;
    }

    final officer = await take(_officerPad, _officerSignature);
    final mayor = await take(_mayorPad, _mayorSignature);
    final manager = await take(_managerPad, _managerSignature);
    if (!mounted) return;
    final changed = !identical(officer, _officerSignature) ||
        !identical(mayor, _mayorSignature) ||
        !identical(manager, _managerSignature);
    if (changed) {
      setState(() {
        _officerSignature = officer;
        _mayorSignature = mayor;
        _managerSignature = manager;
      });
    }
    _saveSignatories();
  }

  void _clearSignature({
    required SignaturePadController pad,
    required void Function(Uint8List?) assign,
  }) {
    pad.clear();
    setState(() => assign(null));
    _saveSignatories();
  }

  /// Officer / Mayor (per LGU) and Manager (per establishment) on this device.
  void _saveSignatories() {
    unawaited(SharedPreferences.getInstance().then((p) async {
      if (_locked) {
        final key = _managerPrefKey;
        if (key == null) return;
        await p.setString(key, _managerController.text.trim());
        await _writePng(p, '${key}_png', _managerSignature);
        return;
      }
      await p.setStringList(_signatoryPrefKey, [
        _officerController.text.trim(),
        _mayorController.text.trim(),
      ]);
      await _writePng(p, _officerSigKey, _officerSignature);
      await _writePng(p, _mayorSigKey, _mayorSignature);
    }));
  }

  Future<void> _writePng(SharedPreferences prefs, String key, Uint8List? bytes) {
    if (bytes == null || bytes.isEmpty) return prefs.remove(key);
    return prefs.setString(key, base64Encode(bytes));
  }

  DotReportLetterhead _buildLetterhead({
    bool establishmentSignatureOnFile = false,
    String managerFromSignOff = '',
  }) {
    if (_locked) {
      final ae = widget.lockedEstablishment!;
      final typed = _managerController.text.trim();
      return DotReportLetterhead.establishment(
        name: ae.name,
        municipalityName: ae.municipalityName.trim().isNotEmpty
            ? ae.municipalityName
            : widget.scopeLabel,
        barangay: ae.barangay,
        managerName: typed.isNotEmpty ? typed : managerFromSignOff,
        managerSignature: _managerSignature,
        showManagerOnPdf: !establishmentSignatureOnFile,
      );
    }
    if (widget.isProvincial) return DotReportLetterhead.province;
    final mun = _resolvedMunicipalityDisplayName.trim().isNotEmpty
        ? _resolvedMunicipalityDisplayName
        : widget.scopeLabel;
    return DotReportLetterhead.lgu(
      municipalityName: mun,
      officerName: _officerController.text,
      mayorName: _mayorController.text,
      officerSignature: _officerSignature,
      mayorSignature: _mayorSignature,
    );
  }

  CusExportOptions get _cusOptions => CusExportOptions(
        layout: _cusLayout,
        officerName: _officerController.text.trim(),
        mayorName: _mayorController.text.trim(),
      );

  List<DotPdfSignatory> get _cusSignatories => [
        DotPdfSignatory(
          role: 'Name of Tourism Officer',
          name: _officerController.text,
          signaturePng: _officerSignature,
        ),
        DotPdfSignatory(
          role: 'Mayor',
          name: _mayorController.text,
          signaturePng: _mayorSignature,
        ),
      ];

  void _onPaperSizeChanged(DotPdfPaperSize? size) {
    if (size == null || size == _paperSize) return;
    setState(() => _paperSize = size);
    unawaited(
      SharedPreferences.getInstance()
          .then((p) => p.setString(_kPaperPrefKey, size.name)),
    );
  }

  Widget _paperSizeField({bool expand = false}) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          'PDF paper size',
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w600,
            color: widget.textMuted,
          ),
        ),
        const SizedBox(height: 6),
        DropdownButtonFormField<DotPdfPaperSize>(
          key: ValueKey(_paperSize),
          initialValue: _paperSize,
          isExpanded: expand,
          isDense: true,
          onChanged: _busy ? null : _onPaperSizeChanged,
          decoration: InputDecoration(
            prefixIcon: Icon(
              Icons.description_outlined,
              size: 18,
              color: widget.primaryColor,
            ),
            prefixIconConstraints:
                const BoxConstraints(minWidth: 38, minHeight: 20),
            contentPadding:
                const EdgeInsets.symmetric(horizontal: 10, vertical: 12),
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(12),
              borderSide: BorderSide(color: widget.borderColor),
            ),
            enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(12),
              borderSide: BorderSide(color: widget.borderColor),
            ),
          ),
          items: [
            for (final p in DotPdfPaperSize.values)
              DropdownMenuItem(
                value: p,
                child: Text.rich(
                  TextSpan(
                    children: [
                      TextSpan(
                        text: p.label,
                        style: TextStyle(
                          fontWeight: FontWeight.w700,
                          color: widget.textDark,
                        ),
                      ),
                      TextSpan(
                        text: '  ${p.dimensionsLabel}',
                        style: TextStyle(
                          fontSize: 12,
                          color: widget.textMuted,
                        ),
                      ),
                    ],
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
          ],
        ),
      ],
    );
  }

  @override
  void didUpdateWidget(covariant DotReportExportPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_locked &&
        (oldWidget.municipalityId != widget.municipalityId ||
            oldWidget.isProvincial != widget.isProvincial)) {
      _subscribeEstablishments();
    }
    if (oldWidget.checkIns.length != widget.checkIns.length ||
        oldWidget.tourists.length != widget.tourists.length ||
        oldWidget.scopeLabel != widget.scopeLabel ||
        oldWidget.catalogSpots.length != widget.catalogSpots.length) {
      unawaited(_refreshPreview());
    }
  }

  @override
  void dispose() {
    _estSub?.cancel();
    _formSearchController.dispose();
    _signatureSaveTimer?.cancel();
    _officerPad.removeListener(_scheduleSignatureCapture);
    _mayorPad.removeListener(_scheduleSignatureCapture);
    _managerPad.removeListener(_scheduleSignatureCapture);
    _officerPad.dispose();
    _mayorPad.dispose();
    _managerPad.dispose();
    _officerController.dispose();
    _mayorController.dispose();
    _managerController.dispose();
    _service.dispose();
    super.dispose();
  }

  void _subscribeEstablishments() {
    _estSub?.cancel();
    if (widget.isProvincial) {
      _estSub = EstablishmentApprovalService.watchAll().listen(_onEstablishments);
      return;
    }
    final mid = normalizeMunicipalityId(widget.municipalityId);
    if (mid.isEmpty) {
      setState(() => _establishments = const []);
      return;
    }
    _estSub = EstablishmentApprovalService.watchForMunicipality(mid).listen(_onEstablishments);
  }

  void _onEstablishments(List<EstablishmentRegistryEntry> entries) {
    if (!mounted) return;
    final active = entries.where((e) => e.isActive);
    setState(() {
      _establishments = [
        for (final e in active)
          DotReportEntityOption(
            id: e.id,
            name: e.businessName,
            kind: DotReportEntityKind.establishment,
            municipalityId: e.municipalityId,
            municipalityName: e.municipality,
          ),
      ]..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
      _miceVenueIds = {for (final e in active) if (e.hostsMice) e.id};
    });
    unawaited(_refreshPreview());
  }

  List<DotVar2SpotCatalogEntry> get _catalogForMunicipalityFilter {
    final munFilter = normalizeMunicipalityId(_entityMunicipalityFilter);
    if (!widget.isProvincial || munFilter.isEmpty) {
      return widget.catalogSpots;
    }
    final filtered = [
      for (final s in widget.catalogSpots)
        if (_catalogEntryInMunicipality(s, munFilter)) s,
    ];
    // If catalog rows lack municipality metadata, do not silently drop them
    // for single-spot pickers — keep the full list.
    final anyMeta = widget.catalogSpots.any(
      (s) =>
          s.municipalityId.trim().isNotEmpty ||
          s.municipalityName.trim().isNotEmpty,
    );
    return anyMeta ? filtered : widget.catalogSpots;
  }

  bool _catalogEntryInMunicipality(
    DotVar2SpotCatalogEntry s,
    String munFilter,
  ) {
    final mid = normalizeMunicipalityId(s.municipalityId);
    if (mid.isNotEmpty) {
      return municipalityIdsForQuery(munFilter)
          .map(normalizeMunicipalityId)
          .contains(mid);
    }
    final fromName = normalizeMunicipalityId(
      getMunicipalityIdFromName(s.municipalityName),
    );
    return fromName.isNotEmpty && fromName == munFilter;
  }

  /// Eligible spots for the selected municipality (VAR 2 all-spots scope).
  List<DotVar2SpotCatalogEntry> get _eligibleMunicipalitySpots {
    final mid = _resolvedMunicipalityFilter;
    final source = !widget.isProvincial
        ? widget.catalogSpots
        : [
            for (final s in widget.catalogSpots)
              if (mid.isNotEmpty && _catalogEntryInMunicipality(s, mid)) s,
          ];
    return [
      for (final s in source)
        if (s.isEligibleForVar2 &&
            (s.spotId.trim().isNotEmpty || s.name.trim().isNotEmpty))
          s,
    ];
  }

  List<DotReportEntityOption> get _spotOptions {
    final out = <DotReportEntityOption>[];
    for (final s in _catalogForMunicipalityFilter) {
      if (s.spotId.trim().isEmpty && s.name.trim().isEmpty) continue;
      final munId = s.municipalityId.trim().isNotEmpty
          ? s.municipalityId.trim()
          : (widget.isProvincial ? '' : (widget.municipalityId ?? ''));
      final munName = s.municipalityName.trim().isNotEmpty
          ? s.municipalityName.trim()
          : (widget.isProvincial ? '' : widget.scopeLabel);
      out.add(
        DotReportEntityOption(
          id: s.spotId.trim().isNotEmpty ? s.spotId.trim() : s.name.trim(),
          name: s.name.trim().isEmpty ? s.spotId : s.name.trim(),
          kind: DotReportEntityKind.spot,
          municipalityId: munId,
          municipalityName: munName,
        ),
      );
    }
    out.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    return out;
  }

  List<DotReportEntityOption> get _establishmentOptions {
    final munFilter = normalizeMunicipalityId(_entityMunicipalityFilter);
    final list = [
      for (final e in _establishments)
        if ((!_isCus || _miceVenueIds.contains(e.id)) &&
            (!widget.isProvincial ||
                munFilter.isEmpty ||
                normalizeMunicipalityId(e.municipalityId) == munFilter ||
                normalizeMunicipalityId(
                      getMunicipalityIdFromName(e.municipalityName),
                    ) ==
                    munFilter))
          e,
    ];
    return list;
  }

  String get _effectiveScopeLabel => DotReportEntityScope.labelFor(
        baseLabel: widget.scopeLabel,
        kind: _entityKind,
        entity: _selectedEntity,
        municipalityName: _entityKind == DotReportEntityKind.municipalitySpots ||
                _isExtraFillScope
            ? _resolvedMunicipalityDisplayName
            : null,
      );

  String get _effectiveScopeSlug => DotReportEntityScope.slugFor(
        baseSlug: widget.scopeSlug,
        kind: _entityKind,
        entityId: _selectedEntity?.id,
        municipalityId: _entityKind == DotReportEntityKind.municipalitySpots ||
                _isExtraFillScope
            ? _resolvedMunicipalityFilter
            : null,
      );

  List<DotVar2SpotCatalogEntry> get _effectiveCatalog {
    if (_entityKind == DotReportEntityKind.municipalitySpots) {
      return _eligibleMunicipalitySpots;
    }
    if (_entityKind != DotReportEntityKind.spot || _selectedEntity == null) {
      return widget.catalogSpots;
    }
    final id = _selectedEntity!.id.toLowerCase();
    final name = _selectedEntity!.name.toLowerCase();
    final matched = [
      for (final s in _catalogForMunicipalityFilter)
        if (s.spotId.trim().toLowerCase() == id ||
            s.name.trim().toLowerCase() == name)
          s,
    ];
    if (matched.isNotEmpty) return matched;
    return [
      DotVar2SpotCatalogEntry(
        spotId: _selectedEntity!.id,
        name: _selectedEntity!.name,
        municipalityId: _selectedEntity!.municipalityId,
        municipalityName: _selectedEntity!.municipalityName,
      ),
    ];
  }

  Future<void> _refreshPreview() async {
    if (_start == null || _end == null) return;
    final seq = ++_previewSeq;
    setState(() => _previewLoading = true);

    if (_isExtraFillScope) {
      try {
        _portalDataset = null;
        _portalCacheKey = null;
        final dataset = await PortalSummaryDotReport.buildDataset(
          kind: _entityKind,
          form: _selected,
          start: _start,
          end: _end,
          municipalityName: _resolvedMunicipalityDisplayName,
        );
        _portalDataset = dataset;
        _portalCacheKey = _currentPortalCacheKey();
        if (!mounted || seq != _previewSeq) return;
        final tables = PortalSummaryDotReport.previewTables(
          dataset,
          form: _selected,
          matrixFares: _entityKind == DotReportEntityKind.matrixFares,
        );
        setState(() {
          _previewTables = tables;
          _preview = tables.isEmpty ? null : tables.first;
          _previewLoading = false;
        });
      } catch (e) {
        debugPrint('[DotReportExportPanel] portal preview: $e');
        if (!mounted || seq != _previewSeq) return;
        setState(() {
          _preview = null;
          _previewTables = const [];
          _previewLoading = false;
          _portalDataset = null;
          _portalCacheKey = null;
        });
      }
      return;
    }

    try {
      final end = DateTime(_end!.year, _end!.month, _end!.day, 23, 59, 59, 999);
      final checkIns = await _resolveCheckInsForExport(
        start: _start!,
        end: end,
      );
      final aeRegister = await _resolveAeRegisterForDae(
        form: _selected,
        start: _start!,
        end: end,
      );
      final mice = await _resolveMiceForCus(form: _selected, start: _start!, end: end);
      if (!mounted || seq != _previewSeq) return;
      final preview = buildDotReportPreview(
        form: _selected,
        startDate: _start!,
        endDate: end,
        checkIns: checkIns,
        tourists: widget.tourists,
        catalogSpots: _effectiveCatalog,
        scopeLabel: _effectiveScopeLabel,
        parseTimestamp: widget.parseTimestamp,
        aeRegister: aeRegister,
        mice: mice,
      );
      if (!mounted || seq != _previewSeq) return;
      setState(() {
        _preview = preview;
        _previewTables = const [];
        _previewLoading = false;
      });
    } catch (e) {
      debugPrint('[DotReportExportPanel] preview: $e');
      if (!mounted || seq != _previewSeq) return;
      setState(() {
        _preview = null;
        _previewTables = const [];
        _previewLoading = false;
      });
    }
  }

  void _onFormSelected(DotFormCatalogEntry form) {
    setState(() {
      if (!_locked) {
        final spotHidesThisForm = _isAttractionScope &&
            form.category != DotFormCategory.attraction;
        final establishmentHidesThisForm =
            _entityKind == DotReportEntityKind.establishment &&
                form.category == DotFormCategory.attraction;
        if (spotHidesThisForm || establishmentHidesThisForm) {
          _entityKind = DotReportEntityKind.all;
          _selectedEntity = null;
        }
      }
      _selected = form;
      _formSearchController.text = form.title;
      _lastGapsPreview = null;
      _preview = null;
      _previewTables = const [];
      _portalDataset = null;
      _portalCacheKey = null;
      _previewLoading = true;
      if (!_locked &&
          _selectedEntity != null &&
          _entityKind == DotReportEntityKind.establishment &&
          !_establishmentOptions.any((e) => e.id == _selectedEntity!.id)) {
        _selectedEntity = null;
      }
    });
    unawaited(_refreshPreview());
  }

  void _onDateChanged(DateTime d, {required bool isStart}) {
    var start = isStart ? d : _start;
    var end = isStart ? _end : d;
    var invalid = false;
    if (start != null && end != null && end.isBefore(start)) {
      invalid = true;
      if (isStart) {
        end = start;
      } else {
        start = end;
      }
    }
    setState(() {
      _start = start;
      _end = end;
    });
    if (invalid) {
      _snack('End date must be on or after start date', Colors.orange);
    }
    unawaited(_refreshPreview());
  }

  @override
  Widget build(BuildContext context) {
    final body = _buildBody();

    if (widget.wrapPanel != null) {
      return widget.wrapPanel!(body);
    }

    return Container(
      width: double.infinity,
      padding: EdgeInsets.all(widget.isMobile ? 16 : 20),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: widget.borderColor),
        boxShadow: [
          BoxShadow(
            color: const Color(0xFF0F172A).withValues(alpha: 0.045),
            blurRadius: 18,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      child: body,
    );
  }

  Widget _sectionCard({
    required String title,
    String? subtitle,
    IconData? icon,
    required List<Widget> children,
  }) {
    return Container(
      width: double.infinity,
      padding: EdgeInsets.fromLTRB(
        widget.isMobile ? 14 : 16,
        14,
        widget.isMobile ? 14 : 16,
        16,
      ),
      decoration: BoxDecoration(
        color: const Color(0xFFF8FAFC),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: widget.borderColor.withValues(alpha: 0.9)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              if (icon != null) ...[
                Container(
                  width: 34,
                  height: 34,
                  decoration: BoxDecoration(
                    color: widget.primaryColor.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Icon(icon, size: 18, color: widget.primaryColor),
                ),
                const SizedBox(width: 10),
              ],
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: TextStyle(
                        color: widget.textDark,
                        fontSize: 14,
                        fontWeight: FontWeight.w800,
                        letterSpacing: -0.2,
                      ),
                    ),
                    if (subtitle != null && subtitle.trim().isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        subtitle,
                        style: TextStyle(
                          color: widget.textMuted,
                          fontSize: 12,
                          height: 1.35,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          ...children,
        ],
      ),
    );
  }

  Widget _buildBody() {
    final extra = _isExtraFillScope;
    final scopeHint = extra
        ? (_entityKind == DotReportEntityKind.eventsAnnouncements
            ? 'Scheduled events and public notices. Pick a form type and date range, then preview and download Excel or PDF.'
            : 'Municipality transport fees and hub to tourist spot fares. Pick a form type, then preview and download Excel or PDF.')
        : _locked
            ? 'Choose a DAE form, set the month range, preview filled data from your Daily Register, then download Excel or PDF.'
            : widget.isProvincial
                ? 'Province-wide best-effort fill: preview every form, then download Excel or PDF. Gaps update as data grows.'
                : 'Search any DOT / DAE / MICE form — preview filled data (with gaps), then download Excel or PDF.';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: 44,
              height: 44,
              decoration: BoxDecoration(
                color: const Color(0xFFFFF7ED),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: const Color(0xFFFED7AA)),
              ),
              child: Icon(
                Icons.description_outlined,
                color: widget.primaryColor,
                size: 22,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    widget.isProvincial
                        ? 'DOT templates (province-wide)'
                        : _locked
                            ? 'Official DAE forms'
                            : 'Official forms',
                    style: TextStyle(
                      color: widget.textDark,
                      fontSize: widget.isMobile ? 17 : 18,
                      fontWeight: FontWeight.w800,
                      letterSpacing: -0.3,
                    ),
                  ),
                  if (!widget.compactChrome) ...[
                    const SizedBox(height: 4),
                    Text(
                      scopeHint,
                      style: TextStyle(
                        color: widget.textMuted,
                        fontSize: 12.5,
                        height: 1.4,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
        if (_locked) ...[
          const SizedBox(height: 14),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              color: const Color(0xFFFFF7ED),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: const Color(0xFFFED7AA)),
            ),
            child: Row(
              children: [
                Icon(Icons.storefront_rounded, size: 18, color: widget.primaryColor),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Filled from your register · ${widget.lockedEstablishment!.name}',
                    style: TextStyle(
                      color: widget.textDark,
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
        const SizedBox(height: 16),
        _sectionCard(
          title: 'Form type',
          subtitle: 'Search and select the official DOT / DAE workbook to fill.',
          icon: Icons.list_alt_rounded,
          children: [
            _buildFormTypeDropdown(),
            if (!widget.compactChrome) ...[
              const SizedBox(height: 10),
              _buildSelectedFormMeta(),
            ],
            if (!_locked) ...[
              const SizedBox(height: 12),
              _buildEntityScopeSection(),
            ],
            if (!extra && _isCus) ...[
              const SizedBox(height: 12),
              _buildCusOptions(),
            ],
          ],
        ),
        if (_locked || !widget.isProvincial) ...[
          const SizedBox(height: 14),
          _buildLetterheadCard(),
        ],
        const SizedBox(height: 14),
        _sectionCard(
          title: 'Date range & download',
          subtitle: extra && _entityKind == DotReportEntityKind.matrixFares
              ? 'Fare amounts are the current published matrix. Dates appear on the export header only.'
              : 'Inclusive start and end dates. DAE forms use whole calendar months that overlap this range.',
          icon: Icons.calendar_month_rounded,
          children: [
            widget.isMobile ? _buildControlsStacked() : _buildControlsRow(),
          ],
        ),
        const SizedBox(height: 14),
        _sectionCard(
          title: 'Filled data preview',
          subtitle: _preview?.summaryLine ??
              (_locked
                  ? 'Live preview from your Daily Register for ${_selected.title}.'
                  : _isExtraFillScope
                      ? 'Rows that will be written into ${_selected.title} from current Events, Announcements, or Matrix Fares data.'
                      : 'Rows that will be written into ${_selected.title} (best effort from current data).'),
          icon: Icons.table_view_rounded,
          children: [
            if (_previewLoading)
              Align(
                alignment: Alignment.centerRight,
                child: SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: widget.primaryColor,
                  ),
                ),
              ),
            _buildPreviewTable(),
          ],
        ),
        if (_preview != null && _preview!.gaps.isNotEmpty) ...[
          const SizedBox(height: 14),
          _buildLiveGapsCard(_preview!.gaps),
        ],
        if (_lastGapsPreview != null) ...[
          const SizedBox(height: 12),
          _buildGapsPreview(),
        ],
      ],
    );
  }

  Widget _buildCusOptions() {
    final label = TextStyle(color: widget.textDark, fontSize: 13, fontWeight: FontWeight.w700);
    final hint = TextStyle(color: widget.textMuted, fontSize: 11.5, height: 1.35);
    InputDecoration deco(String text, IconData icon) => InputDecoration(
          labelText: text,
          isDense: true,
          prefixIcon: Icon(icon, size: 18, color: widget.primaryColor),
          border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
        );
    void changed(VoidCallback fn) {
      setState(fn);
      unawaited(_refreshPreview());
    }

    final officer = TextField(
      controller: _officerController,
      enabled: !_busy,
      textCapitalization: TextCapitalization.words,
      onSubmitted: (_) => _saveSignatories(),
      decoration: deco('Name of Tourism Officer', Icons.badge_outlined),
    );
    final mayor = TextField(
      controller: _mayorController,
      enabled: !_busy,
      textCapitalization: TextCapitalization.words,
      onSubmitted: (_) => _saveSignatories(),
      decoration: deco('Mayor', Icons.account_balance_outlined),
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('MICE filters & layout', style: label),
        const SizedBox(height: 4),
        Text(
          'Filled from venue event logs (Events tab). Pick categories to narrow the sheet; none selected = all events.',
          style: hint,
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            for (final c in MiceCategory.values)
              FilterChip(
                avatar: Icon(c.icon, size: 16),
                label: Text(c.label),
                selected: _miceCategories.contains(c),
                onSelected: _busy
                    ? null
                    : (on) => changed(() => on ? _miceCategories.add(c) : _miceCategories.remove(c)),
              ),
            if (_miceCategories.isNotEmpty)
              ActionChip(
                avatar: const Icon(Icons.clear_rounded, size: 16),
                label: const Text('All categories'),
                onPressed: _busy ? null : () => changed(_miceCategories.clear),
              ),
          ],
        ),
        SwitchListTile.adaptive(
          contentPadding: EdgeInsets.zero,
          dense: true,
          value: _miceIncludeDrafts,
          onChanged: _busy ? null : (v) => changed(() => _miceIncludeDrafts = v),
          title: const Text('Include draft months'),
          subtitle: Text(
            _miceIncludeDrafts
                ? 'Drafts are counted and flagged in ATMOS_GAPS.'
                : 'Only months the venue submitted to the LGU.',
            style: hint,
          ),
        ),
        if (!_locked) ...[
          const SizedBox(height: 4),
          DropdownButtonFormField<CusLayout>(
            key: ValueKey(_cusLayout),
            initialValue: _cusLayout,
            isExpanded: true,
            decoration: deco('Excel layout (several venues)', Icons.table_view_outlined),
            items: [
              for (final l in CusLayout.values) DropdownMenuItem(value: l, child: Text(l.label)),
            ],
            onChanged: _busy
                ? null
                : (v) {
                    if (v == null) return;
                    setState(() => _cusLayout = v);
                    unawaited(
                      SharedPreferences.getInstance().then((p) => p.setString(_kCusLayoutPrefKey, v.name)),
                    );
                  },
          ),
          const SizedBox(height: 4),
          Text('One venue in scope always exports its CUS BY EST sheet.', style: hint),
        ],
        if (widget.isProvincial) ...[
          const SizedBox(height: 12),
          if (widget.isMobile) ...[
            officer,
            const SizedBox(height: 8),
            mayor,
          ] else
            Row(
              children: [
                Expanded(child: officer),
                const SizedBox(width: 10),
                Expanded(child: mayor),
              ],
            ),
          const SizedBox(height: 8),
          if (widget.isMobile) ...[
            _signatureSlot(
              label: 'Tourism Officer signature',
              pad: _officerPad,
              saved: _officerSignature,
              onClear: () => _clearSignature(
                pad: _officerPad,
                assign: (v) => _officerSignature = v,
              ),
            ),
            const SizedBox(height: 8),
            _signatureSlot(
              label: 'Mayor signature',
              pad: _mayorPad,
              saved: _mayorSignature,
              onClear: () => _clearSignature(
                pad: _mayorPad,
                assign: (v) => _mayorSignature = v,
              ),
            ),
          ] else
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: _signatureSlot(
                    label: 'Tourism Officer signature',
                    pad: _officerPad,
                    saved: _officerSignature,
                    onClear: () => _clearSignature(
                      pad: _officerPad,
                      assign: (v) => _officerSignature = v,
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: _signatureSlot(
                    label: 'Mayor signature',
                    pad: _mayorPad,
                    saved: _mayorSignature,
                    onClear: () => _clearSignature(
                      pad: _mayorPad,
                      assign: (v) => _mayorSignature = v,
                    ),
                  ),
                ),
              ],
            ),
          const SizedBox(height: 4),
          Text(
            'Drawn signatures print above the names on the PDF. Remembered on this device.',
            style: hint,
          ),
        ],
      ],
    );
  }

  Widget _buildLetterheadCard() {
    InputDecoration deco(String text, IconData icon) => InputDecoration(
          labelText: text,
          isDense: true,
          prefixIcon: Icon(icon, size: 18, color: widget.primaryColor),
          border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
        );
    if (_locked) {
      final place = establishmentPlaceLine(
        barangay: widget.lockedEstablishment!.barangay,
        municipalityName: widget.lockedEstablishment!.municipalityName,
      );
      return _sectionCard(
        title: 'Letterhead & signatory',
        subtitle:
            'PDF prints ${widget.lockedEstablishment!.name}'
            '${place.isEmpty ? '' : ' · $place'}. '
            'Draw the manager signature below. It prints above the name when this month has no signature on file. '
            'Remembered on this device.',
        icon: Icons.account_balance_outlined,
        children: [
          TextField(
            controller: _managerController,
            enabled: !_busy,
            textCapitalization: TextCapitalization.words,
            onSubmitted: (_) => _saveSignatories(),
            decoration: deco('Manager', Icons.badge_outlined),
          ),
          const SizedBox(height: 8),
          _signatureSlot(
            label: 'Manager signature',
            pad: _managerPad,
            saved: _managerSignature,
            onClear: () => _clearSignature(
              pad: _managerPad,
              assign: (v) => _managerSignature = v,
            ),
          ),
        ],
      );
    }
    final office = lguOfficeFor(
      _resolvedMunicipalityDisplayName.trim().isNotEmpty
          ? _resolvedMunicipalityDisplayName
          : widget.scopeLabel,
    );
    final officer = TextField(
      controller: _officerController,
      enabled: !_busy,
      textCapitalization: TextCapitalization.words,
      onSubmitted: (_) => _saveSignatories(),
      decoration: deco(office.officerRole, Icons.badge_outlined),
    );
    final mayor = TextField(
      controller: _mayorController,
      enabled: !_busy,
      textCapitalization: TextCapitalization.words,
      onSubmitted: (_) => _saveSignatories(),
      decoration: deco(office.mayorRole, Icons.account_balance_outlined),
    );
    return _sectionCard(
      title: 'Letterhead & signatories',
      subtitle:
          'PDF prints the ${office.heading} letterhead (provincial seal and tourism logo). '
          'Prepared by ${office.officerRole}, noted by ${office.mayorRole}. '
          'Draw each signature once. It prints above the name and is remembered on this device.',
      icon: Icons.account_balance_outlined,
      children: [
        if (widget.isMobile) ...[
          officer,
          const SizedBox(height: 8),
          _signatureSlot(
            label: '${office.officerRole} signature',
            pad: _officerPad,
            saved: _officerSignature,
            onClear: () => _clearSignature(
              pad: _officerPad,
              assign: (v) => _officerSignature = v,
            ),
          ),
          const SizedBox(height: 8),
          mayor,
          const SizedBox(height: 8),
          _signatureSlot(
            label: '${office.mayorRole} signature',
            pad: _mayorPad,
            saved: _mayorSignature,
            onClear: () => _clearSignature(
              pad: _mayorPad,
              assign: (v) => _mayorSignature = v,
            ),
          ),
        ] else
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  children: [
                    officer,
                    const SizedBox(height: 8),
                    _signatureSlot(
                      label: '${office.officerRole} signature',
                      pad: _officerPad,
                      saved: _officerSignature,
                      onClear: () => _clearSignature(
                        pad: _officerPad,
                        assign: (v) => _officerSignature = v,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  children: [
                    mayor,
                    const SizedBox(height: 8),
                    _signatureSlot(
                      label: '${office.mayorRole} signature',
                      pad: _mayorPad,
                      saved: _mayorSignature,
                      onClear: () => _clearSignature(
                        pad: _mayorPad,
                        assign: (v) => _mayorSignature = v,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
      ],
    );
  }

  Widget _signatureSlot({
    required String label,
    required SignaturePadController pad,
    required Uint8List? saved,
    required VoidCallback onClear,
  }) {
    final showingSaved = pad.isEmpty && saved != null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                label,
                style: TextStyle(
                  color: widget.textMuted,
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            if (showingSaved || !pad.isEmpty)
              TextButton(
                onPressed: _busy ? null : onClear,
                child: const Text('Clear'),
              ),
          ],
        ),
        if (saved != null && pad.isEmpty)
          Container(
            height: 88,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: const Color(0xFFCBD5E1)),
            ),
            child: Image.memory(saved, height: 72, fit: BoxFit.contain),
          )
        else
          SignaturePad(controller: pad, height: 88),
      ],
    );
  }

  Widget _buildEntityScopeSection() {
    final allLabel = widget.isProvincial
        ? 'All municipalities (province)'
        : 'All spots & establishments in this LGU';
    final hint = _isExtraFillScope
        ? 'OPTACA: pick Events & Announcements or Matrix Fares, then a form type. Optionally narrow by LGU.'
        : widget.isProvincial
            ? (_showExtraFillItems
                ? 'OPTACA / Governor: pick one spot, all spots in an LGU, one establishment, events, or matrix fares.'
                : 'OPTACA / Governor: pick one spot, all spots in an LGU, or one establishment.')
            : 'LGU: only tourist spots and establishments under your municipality.';
    final munSpots = _eligibleMunicipalitySpots;
    final munName = _resolvedMunicipalityDisplayName;
    final munFilterRequired =
        _entityKind == DotReportEntityKind.municipalitySpots;
    final showMunFilter = widget.isProvincial &&
        (_isExtraFillScope ||
            _entityKind != DotReportEntityKind.all ||
            munFilterRequired);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          'Scope (spot / establishment)',
          style: TextStyle(
            color: widget.textDark,
            fontSize: 13,
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 4),
        Text(
          hint,
          style: TextStyle(
            color: widget.textMuted,
            fontSize: 12,
            height: 1.35,
          ),
        ),
        const SizedBox(height: 8),
        DropdownButtonFormField<DotReportEntityKind>(
          key: ValueKey('fill_for_${_entityKind.name}'),
          initialValue: _entityKind,
          decoration: InputDecoration(
            labelText: 'Fill forms for',
            isDense: true,
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
          ),
          items: [
            DropdownMenuItem(
              value: DotReportEntityKind.all,
              child: Text(allLabel),
            ),
            const DropdownMenuItem(
              value: DotReportEntityKind.spot,
              child: Text('One tourist spot (VAR / attraction QR)'),
            ),
            DropdownMenuItem(
              value: DotReportEntityKind.municipalitySpots,
              child: Text(
                widget.isProvincial
                    ? 'All tourist spots within selected municipality'
                    : 'All tourist spots in this municipality',
              ),
            ),
            const DropdownMenuItem(
              value: DotReportEntityKind.establishment,
              child: Text('One establishment (DAE / hotel register)'),
            ),
            if (_showExtraFillItems) ...[
              const DropdownMenuItem(
                value: DotReportEntityKind.eventsAnnouncements,
                child: Text('Events & Announcements'),
              ),
              const DropdownMenuItem(
                value: DotReportEntityKind.matrixFares,
                child: Text('Matrix Fares'),
              ),
            ],
          ],
          onChanged: _busy
              ? null
              : (v) {
                  if (v == null) return;
                  setState(() {
                    _entityKind = v;
                    _selectedEntity = null;
                    _syncFormToScope();
                  });
                  unawaited(_refreshPreview());
                },
        ),
        if (showMunFilter) ...[
          const SizedBox(height: 10),
          DropdownButtonFormField<String>(
            key: ValueKey('mun_filter_$_entityMunicipalityFilter'),
            initialValue: _entityMunicipalityFilter,
            decoration: InputDecoration(
              labelText: _isExtraFillScope
                  ? 'City / municipality (optional)'
                  : munFilterRequired
                      ? 'Select city / municipality'
                      : 'Filter list by LGU (optional)',
              isDense: true,
              border:
                  OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
            ),
            items: [
              DropdownMenuItem(
                value: '',
                child: Text(
                  munFilterRequired
                      ? 'Select city / municipality'
                      : 'All LGUs',
                ),
              ),
              for (final m in getMisamisOccidentalMunicipalities())
                DropdownMenuItem(value: m.id, child: Text(m.name)),
            ],
            onChanged: _busy
                ? null
                : (v) {
                    setState(() {
                      _entityMunicipalityFilter = v ?? '';
                      _selectedEntity = null;
                    });
                    unawaited(_refreshPreview());
                  },
          ),
        ],
        if (_entityKind == DotReportEntityKind.municipalitySpots) ...[
          const SizedBox(height: 10),
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: widget.primaryColor.withValues(alpha: 0.06),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: widget.primaryColor.withValues(alpha: 0.22),
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  munName.isEmpty
                      ? 'Select a city or municipality to include all eligible tourist spots.'
                      : 'All eligible tourist spots in $munName will be included in this report.',
                  style: TextStyle(
                    color: widget.textDark,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    height: 1.35,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  munName.isEmpty
                      ? 'Included tourist spots: —'
                      : 'Included tourist spots: ${munSpots.length}',
                  style: TextStyle(
                    color: widget.textMuted,
                    fontSize: 12,
                    height: 1.35,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  'VAR 2 counts visitor units from QR check-ins (party size / companions). '
                  'Check-in visits and unique tourist accounts are not the same — see the preview summary.',
                  style: TextStyle(
                    color: widget.textMuted,
                    fontSize: 11.5,
                    height: 1.35,
                  ),
                ),
              ],
            ),
          ),
        ],
        if (_entityKind == DotReportEntityKind.spot) ...[
          const SizedBox(height: 10),
          DropdownButtonFormField<String>(
            key: ValueKey('spot_${_selectedEntity?.id ?? 'none'}_$_entityMunicipalityFilter'),
            initialValue: _selectedEntity?.id,
            isExpanded: true,
            decoration: InputDecoration(
              labelText: 'Tourist spot',
              isDense: true,
              border:
                  OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
            ),
            items: [
              for (final s in _spotOptions)
                DropdownMenuItem(
                  value: s.id,
                  child: Text(
                    s.dropdownLabel,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
            ],
            onChanged: _busy
                ? null
                : (id) {
                    DotReportEntityOption? match;
                    for (final s in _spotOptions) {
                      if (s.id == id) {
                        match = s;
                        break;
                      }
                    }
                    setState(() => _selectedEntity = match);
                    unawaited(_refreshPreview());
                  },
          ),
          if (_selected.category == DotFormCategory.accommodation || _isCus)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                _isCus
                    ? 'Tip: CUS MICE uses venue event logs. Pick “One establishment” for a single venue.'
                    : 'Tip: DAE forms use hotel DOT registers (whole months). Pick “One establishment” for a single hotel.',
                style: TextStyle(color: widget.textMuted, fontSize: 11.5),
              ),
            ),
        ],
        if (_entityKind == DotReportEntityKind.establishment) ...[
          const SizedBox(height: 10),
          DropdownButtonFormField<String>(
            initialValue: _selectedEntity?.id,
            isExpanded: true,
            decoration: InputDecoration(
              labelText: 'Establishment',
              isDense: true,
              border:
                  OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
            ),
            items: [
              for (final e in _establishmentOptions)
                DropdownMenuItem(
                  value: e.id,
                  child: Text(
                    e.dropdownLabel,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
            ],
            onChanged: _busy
                ? null
                : (id) {
                    DotReportEntityOption? match;
                    for (final e in _establishmentOptions) {
                      if (e.id == id) {
                        match = e;
                        break;
                      }
                    }
                    setState(() => _selectedEntity = match);
                    unawaited(_refreshPreview());
                  },
          ),
          if (_selected.category == DotFormCategory.attraction || _isCus)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                _isCus
                    ? 'Only venues with “We host events (MICE)” turned on are listed.'
                    : 'Tip: VAR forms use attraction QR check-ins. Prefer “One tourist spot” for VAR.',
                style: TextStyle(color: widget.textMuted, fontSize: 11.5),
              ),
            ),
        ],
      ],
    );
  }

  Widget _buildFormTypeDropdown() {
    return DotReportFormTypeDropdown(
      key: ValueKey('${_entityKind.name}:${_selected.id}'),
      forms: _scopedCatalog,
      selected: _selected,
      controller: _formSearchController,
      enabled: !_busy,
      primaryColor: widget.primaryColor,
      textDark: widget.textDark,
      textMuted: widget.textMuted,
      borderColor: widget.borderColor,
      onSelected: (f) {
        _gapsExpanded = false;
        _onFormSelected(f);
      },
    );
  }

  Widget _buildSelectedFormMeta() {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: widget.primaryColor.withValues(alpha: 0.28),
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
            decoration: BoxDecoration(
              color: widget.primaryColor.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Text(
              _selected.capabilityLabel,
              style: TextStyle(
                color: widget.primaryColor,
                fontSize: 10.5,
                fontWeight: FontWeight.w800,
                letterSpacing: 0.2,
              ),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              _selected.subtitle,
              style: TextStyle(
                color: widget.textMuted,
                fontSize: 12.5,
                height: 1.4,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildLiveGapsCard(List<String> gaps) {
    final showAll = _gapsExpanded || gaps.length <= 3;
    final visible = showAll ? gaps : gaps.take(3).toList();
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      decoration: BoxDecoration(
        color: const Color(0xFFFFFBEB),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: const Color(0xFFFDE68A)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.info_outline_rounded, size: 18, color: Color(0xFFB45309)),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Notes & gaps (${gaps.length})',
                  style: TextStyle(
                    color: widget.textDark,
                    fontSize: 13,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              if (gaps.length > 3)
                TextButton(
                  onPressed: () => setState(() => _gapsExpanded = !_gapsExpanded),
                  style: TextButton.styleFrom(
                    foregroundColor: const Color(0xFFB45309),
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    minimumSize: Size.zero,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  child: Text(
                    _gapsExpanded ? 'Show less' : 'Show all',
                    style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 12),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 8),
          for (final g in visible)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Padding(
                    padding: EdgeInsets.only(top: 6),
                    child: Icon(Icons.circle, size: 6, color: Color(0xFFF59E0B)),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      g,
                      style: TextStyle(
                        color: widget.textMuted,
                        fontSize: 12.5,
                        height: 1.4,
                      ),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildPreviewTable() {
    final preview = _preview;
    if (_previewLoading && preview == null) {
      return Container(
        height: 120,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: const Color(0xFFF8FAFC),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: widget.borderColor),
        ),
        child: Text(
          'Building preview…',
          style: TextStyle(color: widget.textMuted, fontSize: 13),
        ),
      );
    }
    final tables = _previewTables.isNotEmpty
        ? _previewTables
        : (preview == null ? const <DotReportPreviewTable>[] : [preview]);
    final anyRows = tables.any((t) => t.rows.isNotEmpty);
    if (!anyRows) {
      final title = _isExtraFillScope
          ? 'No records for this form, date range, and municipality'
          : _locked
              ? 'No register rows for this form and date range'
              : 'No check-in rows for this form and date range';
      final hint = _isExtraFillScope
          ? 'Adjust the form type, dates, or LGU filter. Empty periods stay at zero.'
          : _locked
              ? 'Add stays in Daily Register for this month, or widen the date range. Preview updates automatically.'
              : 'Adjust the dates or seed visits, then preview updates automatically.';
      return Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 36),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: widget.borderColor),
        ),
        child: Column(
          children: [
            Container(
              width: 56,
              height: 56,
              decoration: BoxDecoration(
                color: const Color(0xFFFFF7ED),
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: const Color(0xFFFED7AA)),
              ),
              child: Icon(
                _locked ? Icons.hotel_rounded : Icons.table_chart_outlined,
                color: widget.primaryColor,
                size: 26,
              ),
            ),
            const SizedBox(height: 12),
            Text(
              title,
              textAlign: TextAlign.center,
              style: TextStyle(
                color: widget.textDark,
                fontWeight: FontWeight.w700,
                fontSize: 14,
              ),
            ),
            const SizedBox(height: 6),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: Text(
                hint,
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: widget.textMuted,
                  fontSize: 12.5,
                  height: 1.4,
                ),
              ),
            ),
          ],
        ),
      );
    }

    final cellStyle = TextStyle(color: widget.textDark, fontSize: 12.5);
    final footerStyle = TextStyle(
      color: widget.textDark,
      fontWeight: FontWeight.w800,
      fontSize: 12.5,
    );
    Widget text(String value, TextStyle style) => Text(
          value,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: style,
        );

    int previewFlex(String h) {
      final l = h.toLowerCase();
      if (l.contains('municipality') ||
          l.contains('province') ||
          l == 'ae' ||
          l.contains('destination') ||
          l.contains('announcement') ||
          l.contains('details') ||
          l.contains('venue') ||
          l == 'event') {
        return 2;
      }
      return h.length > 18 ? 2 : 1;
    }

    double previewMinWidth(String h) {
      final l = h.toLowerCase();
      if (l.contains('region')) return 260;
      if (l.contains('municipality') ||
          l.contains('province') ||
          l.contains('destination') ||
          l.contains('announcement') ||
          l.contains('details') ||
          l == 'event') {
        return 188;
      }
      if (l == 'ae') return 210;
      if (l.contains('venue') || l.contains('starting')) return 148;
      return (h.length * 7.2).clamp(96, 168).toDouble();
    }

    Widget tableFor(DotReportPreviewTable table) {
      return AtmosResponsiveTable(
        columns: [
          for (final h in table.headers)
            AtmosTableColumn(
              h,
              flex: previewFlex(h),
              minWidth: previewMinWidth(h),
            ),
        ],
        rows: [
          for (final row in table.rows)
            [for (final cell in row) text(cell, cellStyle)],
        ],
        footer: table.footer == null
            ? null
            : [for (final cell in table.footer!) text(cell, footerStyle)],
      );
    }

    if (tables.length == 1 &&
        (_selected.id == 'var4' || _selected.id == 'var5')) {
      return _buildVar4OriginPreview(tables.first);
    }
    if (tables.length == 1) return tableFor(tables.first);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < tables.length; i++) ...[
          if (i > 0) const SizedBox(height: 14),
          if (tables[i].title.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(
                tables[i].title,
                style: TextStyle(
                  color: widget.textDark,
                  fontWeight: FontWeight.w700,
                  fontSize: 12.5,
                ),
              ),
            ),
          tableFor(tables[i]),
        ],
      ],
    );
  }

  /// Two-column origin or country list. LGU, OPTACA, and Governor share it.
  Widget _buildVar4OriginPreview(DotReportPreviewTable table) {
    final header = TextStyle(
      color: Colors.white,
      fontWeight: FontWeight.w800,
      fontSize: 12.5,
      letterSpacing: 0.2,
    );
    return DecoratedBox(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: widget.borderColor),
      ),
      child: Column(
        children: [
          Container(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
            decoration: BoxDecoration(
              color: widget.primaryColor,
              borderRadius: const BorderRadius.vertical(
                top: Radius.circular(13),
              ),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    table.headers.isEmpty
                        ? 'Origin'
                        : table.headers.first,
                    style: header,
                  ),
                ),
                Text(
                  table.headers.length > 1 ? table.headers[1] : 'Visits',
                  style: header,
                ),
              ],
            ),
          ),
          if (table.rows.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 28),
              child: Text(
                'No rows in this date range.',
                style: TextStyle(color: widget.textMuted, fontSize: 13),
              ),
            )
          else
            for (var i = 0; i < table.rows.length; i++)
              Container(
                color: i.isOdd ? const Color(0xFFFFF7ED) : Colors.white,
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 11),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        table.rows[i].isEmpty ? '—' : table.rows[i].first,
                        style: TextStyle(
                          color: widget.textDark,
                          fontSize: 13.5,
                          fontWeight: FontWeight.w600,
                          height: 1.3,
                        ),
                      ),
                    ),
                    const SizedBox(width: 16),
                    Text(
                      table.rows[i].length > 1 ? table.rows[i][1] : '0',
                      style: TextStyle(
                        color: widget.textDark,
                        fontWeight: FontWeight.w800,
                        fontSize: 14,
                      ),
                    ),
                  ],
                ),
              ),
          if (table.footer != null)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
              decoration: BoxDecoration(
                color: widget.primaryColor.withValues(alpha: 0.12),
                borderRadius: const BorderRadius.vertical(
                  bottom: Radius.circular(13),
                ),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      table.footer!.isEmpty ? 'TOTAL' : table.footer!.first,
                      style: TextStyle(
                        color: widget.textDark,
                        fontWeight: FontWeight.w800,
                        fontSize: 13.5,
                      ),
                    ),
                  ),
                  Text(
                    table.footer!.length > 1 ? table.footer![1] : '',
                    style: TextStyle(
                      color: widget.primaryColor,
                      fontWeight: FontWeight.w800,
                      fontSize: 16,
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildGapsPreview() {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: widget.primaryColor.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: widget.primaryColor.withValues(alpha: 0.25),
        ),
      ),
      child: Text(
        _lastGapsPreview!,
        style: TextStyle(
          color: widget.textDark,
          fontSize: 11.5,
          height: 1.4,
        ),
      ),
    );
  }

  String get _excelActionLabel {
    if (_excelBusy) return 'Generating Excel…';
    return 'Download Excel';
  }

  String get _pdfActionLabel {
    if (_pdfBusy) return 'Generating PDF…';
    return 'Download PDF';
  }

  Widget _downloadBusyIcon() {
    return const SizedBox(
      width: 16,
      height: 16,
      child: CircularProgressIndicator(
        strokeWidth: 2,
        color: Colors.white,
      ),
    );
  }

  Widget _buildControlsRow() {
    return Wrap(
      spacing: 12,
      runSpacing: 12,
      crossAxisAlignment: WrapCrossAlignment.end,
      children: [
        SizedBox(
          width: 180,
          child: _dateField(
            'Start',
            _start,
            (d) => _onDateChanged(d, isStart: true),
          ),
        ),
        SizedBox(
          width: 180,
          child: _dateField(
            'End',
            _end,
            (d) => _onDateChanged(d, isStart: false),
          ),
        ),
        ElevatedButton.icon(
          onPressed: _busy ? null : _generateExcel,
          icon: _excelBusy
              ? _downloadBusyIcon()
              : const Icon(Icons.table_view_outlined, size: 18),
          label: Text(_excelActionLabel),
          style: ElevatedButton.styleFrom(
            backgroundColor: widget.primaryColor,
            foregroundColor: Colors.white,
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
            ),
          ),
        ),
        SizedBox(width: 210, child: _paperSizeField(expand: true)),
        OutlinedButton.icon(
          onPressed: _busy ? null : _generatePdf,
          icon: _pdfBusy
              ? SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: widget.primaryColor,
                  ),
                )
              : const Icon(Icons.picture_as_pdf_outlined, size: 18),
          label: Text(
            _pdfBusy
                ? _pdfActionLabel
                : '$_pdfActionLabel (${_paperSize.label})',
          ),
          style: OutlinedButton.styleFrom(
            foregroundColor: widget.primaryColor,
            side: BorderSide(color: widget.primaryColor.withValues(alpha: 0.55)),
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
            ),
          ),
        ),
        if (_selected.offersOfficialBlankSecondary)
          TextButton(
            onPressed: _busy ? null : () => _downloadOfficialBlank(_selected),
            child: Text(
              'Official empty template',
              style: TextStyle(color: widget.textMuted, fontSize: 12),
            ),
          ),
      ],
    );
  }

  Widget _buildControlsStacked() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _dateField('Start', _start, (d) => _onDateChanged(d, isStart: true)),
        const SizedBox(height: 10),
        _dateField('End', _end, (d) => _onDateChanged(d, isStart: false)),
        const SizedBox(height: 12),
        ElevatedButton.icon(
          onPressed: _busy ? null : _generateExcel,
          icon: _excelBusy
              ? _downloadBusyIcon()
              : const Icon(Icons.table_view_outlined, size: 18),
          label: Text(_excelActionLabel),
          style: ElevatedButton.styleFrom(
            backgroundColor: widget.primaryColor,
            foregroundColor: Colors.white,
            padding: const EdgeInsets.symmetric(vertical: 12),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
            ),
          ),
        ),
        const SizedBox(height: 12),
        _paperSizeField(expand: true),
        const SizedBox(height: 8),
        OutlinedButton.icon(
          onPressed: _busy ? null : _generatePdf,
          icon: _pdfBusy
              ? SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: widget.primaryColor,
                  ),
                )
              : const Icon(Icons.picture_as_pdf_outlined, size: 18),
          label: Text(
            _pdfBusy
                ? _pdfActionLabel
                : '$_pdfActionLabel (${_paperSize.label})',
          ),
          style: OutlinedButton.styleFrom(
            foregroundColor: widget.primaryColor,
            side: BorderSide(color: widget.primaryColor.withValues(alpha: 0.55)),
            padding: const EdgeInsets.symmetric(vertical: 12),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
            ),
          ),
        ),
        if (_selected.offersOfficialBlankSecondary)
          TextButton(
            onPressed: _busy ? null : () => _downloadOfficialBlank(_selected),
            child: Text(
              'Official empty template',
              style: TextStyle(color: widget.textMuted, fontSize: 12),
            ),
          ),
      ],
    );
  }

  Widget _dateField(
    String label,
    DateTime? value,
    ValueChanged<DateTime> onSelect,
  ) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(label, style: TextStyle(color: widget.textMuted, fontSize: 11)),
        const SizedBox(height: 4),
        InkWell(
          onTap: _busy
              ? null
              : () async {
                  final today = DateTime.now();
                  final last = _isExtraFillScope
                      ? DateTime(today.year + 2, 12, 31)
                      : DateTime(today.year, today.month, today.day);
                  var initial = value ?? today;
                  if (initial.isAfter(last)) initial = last;
                  if (initial.isBefore(DateTime(2020))) {
                    initial = DateTime(2020);
                  }
                  final picked = await showDatePicker(
                    context: context,
                    initialDate: initial,
                    firstDate: DateTime(2020),
                    lastDate: last,
                  );
                  if (picked != null) onSelect(picked);
                },
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: widget.borderColor),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    value == null
                        ? 'Select date'
                        : '${value.year}-${value.month.toString().padLeft(2, '0')}-${value.day.toString().padLeft(2, '0')}',
                    style: TextStyle(
                      color: value == null ? widget.textMuted : widget.textDark,
                      fontSize: 13,
                      fontWeight:
                          value == null ? FontWeight.normal : FontWeight.w600,
                    ),
                  ),
                ),
                Icon(
                  Icons.calendar_today_rounded,
                  color: widget.primaryColor,
                  size: 16,
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Future<List<Map<String, dynamic>>> _resolveCheckInsForExport({
    required DateTime start,
    required DateTime end,
  }) async {
    // Establishment scope: attraction QR rows are not AE stays — leave empty
    // for VAR so preview gaps stay honest when user picks AE + VAR.
    if (_entityKind == DotReportEntityKind.establishment) return const [];
    List<Map<String, dynamic>> base;
    if (widget.isProvincial) {
      base = List<Map<String, dynamic>>.from(widget.checkIns);
      final munFilter = normalizeMunicipalityId(_entityMunicipalityFilter);
      if (munFilter.isNotEmpty &&
          _entityKind != DotReportEntityKind.all) {
        base = DotReportEntityScope.filterCheckInsForMunicipality(
          base,
          municipalityId: munFilter,
        );
      }
    } else {
      final mid = normalizeMunicipalityId(widget.municipalityId);
      if (mid.isEmpty) {
        base = List<Map<String, dynamic>>.from(widget.checkIns);
      } else {
        try {
          final fetched = await LguCheckInReportQuery.fetchRange(
            municipalityQueryIds: municipalityIdsForQuery(mid),
            start: start,
            end: end,
          );
          if (fetched.isEmpty) {
            base = List<Map<String, dynamic>>.from(widget.checkIns);
          } else {
            final byId = <String, Map<String, dynamic>>{
              for (final c in fetched)
                if ((c['id']?.toString() ?? '').isNotEmpty) c['id'].toString(): c,
              for (final c in widget.checkIns)
                if ((c['id']?.toString() ?? '').isNotEmpty) c['id'].toString(): c,
            };
            base = byId.values.toList();
          }
        } catch (e) {
          debugPrint('[DotReportExportPanel] range fetch: $e');
          base = List<Map<String, dynamic>>.from(widget.checkIns);
        }
      }
    }

    if (_entityKind == DotReportEntityKind.spot && _selectedEntity != null) {
      return DotReportEntityScope.filterCheckInsForSpot(
        base,
        spotId: _selectedEntity!.id,
        spotName: _selectedEntity!.name,
      );
    }
    if (_entityKind == DotReportEntityKind.municipalitySpots) {
      final spots = _eligibleMunicipalitySpots;
      if (spots.isEmpty) return const [];
      return DotReportEntityScope.filterCheckInsForSpots(
        base,
        spotIds: [
          for (final s in spots)
            if (s.spotId.trim().isNotEmpty) s.spotId,
        ],
        spotNames: [
          for (final s in spots)
            if (s.name.trim().isNotEmpty) s.name,
        ],
      );
    }
    return base;
  }

  /// Hotel DOT registers for DAE-family forms only (VAR forms skip the query).
  Future<AeRegisterReportData> _resolveAeRegisterForDae({
    required DotFormCatalogEntry form,
    required DateTime start,
    required DateTime end,
  }) async {
    if (form.category != DotFormCategory.accommodation) {
      return AeRegisterReportData.empty;
    }
    // Attraction scopes → VAR only (switch to establishment for hotel data).
    if (_isAttractionScope) {
      return AeRegisterReportData.empty;
    }
    final oneAe =
        _entityKind == DotReportEntityKind.establishment && _selectedEntity != null;
    // fetchAeRegisterReportData catches failures and sets fetchError — never
    // collapse that into an empty "confirmed zero" period.
    return fetchAeRegisterReportData(
      startDate: start,
      endDate: end,
      aeId: oneAe ? _selectedEntity!.id : null,
      municipalityId: oneAe
          ? null
          : widget.isProvincial
              ? (normalizeMunicipalityId(_entityMunicipalityFilter).isEmpty
                  ? null
                  : _entityMunicipalityFilter)
              : widget.municipalityId,
      includeRows: form.id == 'dae1a_manual' ||
          form.id == 'dae1b2' ||
          form.id == 'dae1b2_domestic' ||
          oneAe,
    );
  }
  /// Venue MICE event logs for the CUS form only.
  Future<MiceReportData> _resolveMiceForCus({
    required DotFormCatalogEntry form,
    required DateTime start,
    required DateTime end,
  }) async {
    if (form.reportType != DotReportType.cusMice || _isAttractionScope) {
      return MiceReportData.empty;
    }
    try {
      final oneAe = _entityKind == DotReportEntityKind.establishment && _selectedEntity != null;
      return await fetchMiceReportData(
        startDate: start,
        endDate: end,
        aeId: oneAe ? _selectedEntity!.id : null,
        municipalityId: oneAe
            ? null
            : widget.isProvincial
                ? (normalizeMunicipalityId(_entityMunicipalityFilter).isEmpty ? null : _entityMunicipalityFilter)
                : widget.municipalityId,
        includeDrafts: _miceIncludeDrafts,
        categories: Set.of(_miceCategories),
      );
    } catch (e) {
      debugPrint('[DotReportExportPanel] MICE logs: $e');
      return MiceReportData.empty;
    }
  }

  /// Sign-off subjects (venue-months) behind the selected form's PDF.
  (String, List<({String id, String aeName, int year, int month})>) _signOffSubjects(
    AeRegisterReportData register,
    MiceReportData mice,
  ) {
    if (_isCus) {
      return (
        SignOffSubjects.miceRegister,
        [for (final r in mice.reports) (id: r.id, aeName: r.aeName, year: r.year, month: r.month)],
      );
    }
    return (
      SignOffSubjects.aeRegister,
      [for (final r in register.reports) (id: r.id, aeName: r.aeName, year: r.year, month: r.month)],
    );
  }

  /// Latest establishment sign-off per venue-month for the PDF signature block.
  Future<(List<DotPdfSignOff>, List<String>)> _resolveSignOffsForPdf(
    AeRegisterReportData register,
    MiceReportData mice,
  ) async {
    final (subjectType, reports) = _signOffSubjects(register, mice);
    if (reports.isEmpty) return (const <DotPdfSignOff>[], const <String>[]);
    const months = ['January', 'February', 'March', 'April', 'May', 'June', 'July',
      'August', 'September', 'October', 'November', 'December'];
    try {
      final latest = await SignOffService.latestForSubjects(
        subjectType: subjectType,
        subjectIds: reports.map((r) => r.id),
        ownerId: widget.lockedEstablishment?.id,
      );
      final signed = <DotPdfSignOff>[];
      final unsigned = <String>[];
      for (final r in reports) {
        final label = '${r.aeName.isEmpty ? 'Establishment' : r.aeName} · ${months[r.month - 1]} ${r.year}';
        final s = latest[r.id];
        if (s == null) {
          unsigned.add(label);
          continue;
        }
        // Formal report designation only. Audit still stores signerPosition as signed
        // (e.g. "Head of Hotel"); name + signature PNG are unchanged.
        signed.add(DotPdfSignOff(
          label: label,
          name: s.signerName,
          position: DotPdfSignOff.designatedManagerTitle,
          action: s.actionLabel,
          signedAt: s.createdAt,
          signaturePng: s.signaturePng,
        ));
      }
      return (signed, unsigned);
    } catch (e) {
      debugPrint('[DotReportExportPanel] sign-offs: $e');
      return (const <DotPdfSignOff>[], const <String>[]);
    }
  }

  /// Returns false and snacks when spot / municipality / AE scope is incomplete.
  bool _scopeReadyForExport() {
    if (_isExtraFillScope) return true;
    if (_entityKind == DotReportEntityKind.municipalitySpots) {
      if (widget.isProvincial && _resolvedMunicipalityFilter.isEmpty) {
        _snack('Select a city or municipality first', Colors.orange);
        return false;
      }
      return true;
    }
    if (_entityKind != DotReportEntityKind.all && _selectedEntity == null) {
      _snack(
        _entityKind == DotReportEntityKind.spot
            ? 'Select a tourist spot first'
            : 'Select an establishment first',
        Colors.orange,
      );
      return false;
    }
    return true;
  }

  Future<void> _generateExcel() async {
    if (_start == null || _end == null) {
      _snack('Please select both start and end dates', Colors.orange);
      return;
    }
    if (_end!.isBefore(_start!)) {
      _snack('End date must be on or after start date', Colors.orange);
      return;
    }
    if (!_scopeReadyForExport()) return;
    if (_activeExport != null) return;

    if (_isExtraFillScope) {
      await _generatePortalSummaryFile(excel: true);
      return;
    }

    setState(() {
      _activeExport = _DotExportOp.excel;
      _lastGapsPreview = null;
    });
    await WidgetsBinding.instance.endOfFrame;

    try {
      final end =
          DateTime(_end!.year, _end!.month, _end!.day, 23, 59, 59, 999);
      final checkIns = await _resolveCheckInsForExport(
        start: _start!,
        end: end,
      );
      final aeRegister = await _resolveAeRegisterForDae(
        form: _selected,
        start: _start!,
        end: end,
      );
      final mice = await _resolveMiceForCus(form: _selected, start: _start!, end: end);
      _saveSignatories();
      final signed = _locked
          ? await _resolveSignOffsForPdf(aeRegister, mice)
          : (const <DotPdfSignOff>[], const <String>[]);
      final result = await _service.exportCatalog(
        form: _selected,
        startDate: _start!,
        endDate: end,
        checkIns: checkIns,
        tourists: widget.tourists,
        catalogSpots: _effectiveCatalog,
        scopeLabel: _effectiveScopeLabel,
        scopeSlug: _effectiveScopeSlug,
        parseTimestamp: widget.parseTimestamp,
        aeRegister: aeRegister,
        mice: mice,
        cusOptions: _cusOptions,
        letterhead: _buildLetterhead(
          establishmentSignatureOnFile: signed.$1.isNotEmpty,
          managerFromSignOff: signed.$1.isEmpty ? '' : signed.$1.first.name,
        ),
      );
      await downloadXlsxFile(result.filename, result.bytes);
      if (!mounted) return;
      setState(() {
        _lastGapsPreview =
            '${result.summary}\nGaps noted in ATMOS_GAPS sheet (${result.gaps.length}):\n• ${result.gaps.take(3).join('\n• ')}'
            '${result.gaps.length > 3 ? '\n• …' : ''}';
      });
      unawaited(_refreshPreview());
      _snack(
        xlsxDownloadUsesShareSheet
            ? 'Excel ready — use the share sheet to save'
            : 'Download started: ${result.filename}',
        widget.primaryColor,
      );
    } on DotReportTemplateFetchException catch (e) {
      if (!mounted) return;
      _snack(e.message, Colors.red.shade700);
    } catch (e) {
      if (!mounted) return;
      _snack('Export failed: $e', Colors.red.shade700);
    } finally {
      if (mounted) setState(() => _activeExport = null);
    }
  }

  Future<void> _generatePdf() async {
    if (_start == null || _end == null) {
      _snack('Please select both start and end dates', Colors.orange);
      return;
    }
    if (_end!.isBefore(_start!)) {
      _snack('End date must be on or after start date', Colors.orange);
      return;
    }
    if (!_scopeReadyForExport()) return;
    if (_activeExport != null) return;

    if (_isExtraFillScope) {
      await _generatePortalSummaryFile(excel: false);
      return;
    }

    setState(() => _activeExport = _DotExportOp.pdf);
    await WidgetsBinding.instance.endOfFrame;
    try {
      final end =
          DateTime(_end!.year, _end!.month, _end!.day, 23, 59, 59, 999);
      final checkIns = await _resolveCheckInsForExport(
        start: _start!,
        end: end,
      );
      final aeRegister = await _resolveAeRegisterForDae(
        form: _selected,
        start: _start!,
        end: end,
      );
      final mice = await _resolveMiceForCus(form: _selected, start: _start!, end: end);
      _saveSignatories();
      final preview = buildDotReportPreview(
        form: _selected,
        startDate: _start!,
        endDate: end,
        checkIns: checkIns,
        tourists: widget.tourists,
        catalogSpots: _effectiveCatalog,
        scopeLabel: _effectiveScopeLabel,
        parseTimestamp: widget.parseTimestamp,
        aeRegister: aeRegister,
        mice: mice,
      );
      final (signOffs, unsigned) = await _resolveSignOffsForPdf(aeRegister, mice);
      final bytes = await buildDotReportPdfBytes(
        form: _selected,
        preview: preview,
        scopeLabel: _effectiveScopeLabel,
        startDate: _start!,
        endDate: end,
        paperSize: _paperSize,
        signOffs: signOffs,
        unsignedLabels: unsigned,
        signatories: widget.isProvincial && _isCus ? _cusSignatories : const [],
        letterhead: _buildLetterhead(
          establishmentSignatureOnFile: signOffs.isNotEmpty,
          managerFromSignOff: signOffs.isEmpty ? '' : signOffs.first.name,
        ),
      );
      final filename = dotReportPdfFilename(
        form: _selected,
        scopeSlug: _effectiveScopeSlug,
        startDate: _start!,
        endDate: end,
        paperSize: _paperSize,
      );
      await downloadPdfFile(filename, bytes);
      if (!mounted) return;
      setState(() => _preview = preview);
      _snack(
        pdfDownloadUsesShareSheet
            ? 'PDF ready — use the share sheet to save'
            : 'Download started: $filename',
        widget.primaryColor,
      );
    } catch (e) {
      if (!mounted) return;
      _snack('PDF export failed: $e', Colors.red.shade700);
    } finally {
      if (mounted) setState(() => _activeExport = null);
    }
  }

  String _currentPortalCacheKey() {
    return '${_entityKind.name}\u0001${_selected.id}\u0001'
        '${_start?.millisecondsSinceEpoch}\u0001'
        '${_end?.millisecondsSinceEpoch}\u0001'
        '$_resolvedMunicipalityDisplayName';
  }

  Future<ReportDataset> _portalDatasetForExport() async {
    if (_portalDataset != null &&
        _portalCacheKey == _currentPortalCacheKey()) {
      return _portalDataset!;
    }
    final dataset = await PortalSummaryDotReport.buildDataset(
      kind: _entityKind,
      form: _selected,
      start: _start,
      end: _end,
      municipalityName: _resolvedMunicipalityDisplayName,
    );
    _portalDataset = dataset;
    _portalCacheKey = _currentPortalCacheKey();
    return dataset;
  }

  Future<void> _generatePortalSummaryFile({required bool excel}) async {
    if (_activeExport != null) return;
    setState(() {
      _activeExport = excel ? _DotExportOp.excel : _DotExportOp.pdf;
      _lastGapsPreview = null;
    });
    await WidgetsBinding.instance.endOfFrame;
    try {
      final dataset = await _portalDatasetForExport();
      final start = _start ?? dataset.generatedAt;
      final end = _end ?? dataset.generatedAt;
      final bytes = excel
          ? PortalSummaryDotExport.buildXlsx(
              form: _selected,
              dataset: dataset,
              scopeLabel: _effectiveScopeLabel,
            )
          : await PortalSummaryDotExport.buildPdf(
              form: _selected,
              dataset: dataset,
              scopeLabel: _effectiveScopeLabel,
              startDate: start,
              endDate: end,
              paperSize: _paperSize,
              letterhead: _buildLetterhead(),
            );
      final mun = dataset.filters.effectiveMunicipality;
      final slug = mun == null || mun.isEmpty ? '' : '_${fileSlug(mun)}';
      final ext = excel ? 'xlsx' : 'pdf';
      final filename =
          '${dataset.kind.fileStem}_${fileSlug(_selected.code)}$slug'
          '_${formatIsoDate(dataset.generatedAt)}.$ext';
      if (excel) {
        await downloadXlsxFile(filename, bytes);
      } else {
        await downloadPdfFile(filename, bytes);
      }
      final tables = PortalSummaryDotReport.previewTables(
        dataset,
        form: _selected,
        matrixFares: _entityKind == DotReportEntityKind.matrixFares,
      );
      if (!mounted) return;
      setState(() {
        _previewTables = tables;
        _preview = tables.isEmpty ? null : tables.first;
      });
      _snack(
        excel
            ? (xlsxDownloadUsesShareSheet
                ? 'Excel ready — use the share sheet to save'
                : 'Download started: $filename')
            : (pdfDownloadUsesShareSheet
                ? 'PDF ready — use the share sheet to save'
                : 'Download started: $filename'),
        widget.primaryColor,
      );
    } on ReportDataException catch (e) {
      if (!mounted) return;
      _snack(e.message, Colors.red.shade700);
    } catch (e) {
      if (!mounted) return;
      _snack(
        excel ? 'Export failed: $e' : 'PDF export failed: $e',
        Colors.red.shade700,
      );
    } finally {
      if (mounted) setState(() => _activeExport = null);
    }
  }

  Future<void> _downloadOfficialBlank(DotFormCatalogEntry form) async {
    if (_activeExport != null) return;
    setState(() => _activeExport = _DotExportOp.blank);
    await WidgetsBinding.instance.endOfFrame;
    try {
      final bytes = await _service.downloadCatalogBlank(form);
      await downloadXlsxFile(form.objectFilename, bytes);
      if (!mounted) return;
      _snack(
        xlsxDownloadUsesShareSheet
            ? 'Empty official template ready — share sheet to save'
            : 'Empty template download started: ${form.objectFilename}',
        widget.textMuted,
      );
    } on DotReportTemplateFetchException catch (e) {
      if (!mounted) return;
      _snack(e.message, Colors.red.shade700);
    } catch (e) {
      if (!mounted) return;
      _snack('Download failed: $e', Colors.red.shade700);
    } finally {
      if (mounted) setState(() => _activeExport = null);
    }
  }

  void _snack(String message, Color color) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        backgroundColor: color,
        behavior: SnackBarBehavior.floating,
        duration: const Duration(seconds: 5),
      ),
    );
  }
}
