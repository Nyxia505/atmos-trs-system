import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

import 'catalog_targeting.dart';
import 'data.dart';
import 'event_schedule.dart';
import 'firestore_loader.dart';
import 'services/auth_roles.dart';
import 'services/firestore_errors.dart';
import 'services/governor_event_types_store.dart';
import 'services/storage_image_upload.dart';
import 'theme/tourism_app_theme.dart';
import 'widgets/add_category_dialog.dart';
import 'widgets/catalog_image_preview.dart';
import 'widgets/event_location_multi_select.dart';

String _folderSlug(String name) {
  return name
      .toLowerCase()
      .trim()
      .replaceAll(RegExp(r'[^a-z0-9\s]'), '')
      .replaceAll(RegExp(r'\s+'), '_');
}

class AdminEventFormPage extends StatefulWidget {
  final TourismEvent? existing;

  const AdminEventFormPage({super.key, this.existing});

  @override
  State<AdminEventFormPage> createState() => _AdminEventFormPageState();
}

class _AdminEventFormPageState extends State<AdminEventFormPage> {
  final _formKey = GlobalKey<FormState>();
  late TextEditingController _titleController;
  late TextEditingController _venueController;
  late TextEditingController _descriptionController;
  late TextEditingController _imageController;
  late DateTime _dateTime;
  late String _eventType;
  late Set<String> _selectedLocations;
  late DateTime _rangeStart;
  late DateTime _rangeEnd;
  late TimeOfDay _endTime;
  late bool _allDay;
  late List<String> _galleryUrls;
  final List<Uint8List> _extraBytes = [];
  final List<String> _localTypes = [];
  bool _uploadingImage = false;
  bool _saving = false;
  Uint8List? _previewBytes;
  late String _docId;
  static const int _maxExtraPhotos = 6;
  static const List<String> _baseTypes = [
    'Event',
    'Promo',
    'Alert',
    'General',
  ];

  @override
  void initState() {
    super.initState();
    final existingId = widget.existing?.id.trim() ?? '';
    _docId = existingId;
    _titleController = TextEditingController(
      text: widget.existing?.title ?? '',
    );
    _venueController = TextEditingController(
      text: widget.existing?.venue ?? '',
    );
    _descriptionController = TextEditingController(
      text: widget.existing?.description ?? '',
    );
    _imageController = TextEditingController(
      text: widget.existing?.imagePath ?? '',
    );
    _imageController.addListener(_refreshImagePreview);
    _dateTime = widget.existing?.dateTime ?? DateTime.now();
    final existing = normalizeCatalogEventType(
      widget.existing?.eventType ?? '',
    );
    _eventType = existing.isNotEmpty ? existing : 'Event';
    _allDay = widget.existing == null ? true : widget.existing!.allDay;
    _galleryUrls = [
      for (final url in widget.existing?.galleryImagePaths ?? const <String>[])
        if (url.trim().isNotEmpty) url.trim(),
    ];
    final end = widget.existing?.endsAt;
    _endTime = end == null
        ? const TimeOfDay(hour: 17, minute: 0)
        : TimeOfDay(hour: end.hour, minute: end.minute);
    _selectedLocations = {
      for (final name in widget.existing?.locationNames ?? const <String>[])
        if (name.trim().isNotEmpty) name.trim(),
    };
    if (_selectedLocations.isEmpty) {
      _selectedLocations = {
        for (final name in splitEventLocationNames(
          widget.existing?.municipality ?? '',
        ))
          name,
      };
    }
    final existingDays = widget.existing == null
        ? <DateTime>[eventCalendarDay(_dateTime)]
        : eventExpandedCalendarDays(widget.existing!);
    _rangeStart = existingDays.isEmpty
        ? eventCalendarDay(_dateTime)
        : eventCalendarDay(existingDays.first);
    _rangeEnd = existingDays.isEmpty
        ? eventCalendarDay(_dateTime)
        : eventCalendarDay(existingDays.last);
    _loadCustomEventTypes();
  }

  Future<void> _loadCustomEventTypes() async {
    await loadGovernorEventTypesFromFirestore();
    if (!mounted) return;
    setState(() {});
  }

  void _refreshImagePreview() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _imageController.removeListener(_refreshImagePreview);
    _titleController.dispose();
    _venueController.dispose();
    _descriptionController.dispose();
    _imageController.dispose();
    super.dispose();
  }

  Future<void> _pickImage() async {
    final picker = ImagePicker();
    final xFile = await picker.pickImage(source: ImageSource.gallery);
    if (xFile == null) return;
    final bytes = await xFile.readAsBytes();
    if (!mounted) return;
    setState(() {
      _previewBytes = bytes;
      _uploadingImage = true;
    });
    try {
      final slug = _folderSlug(
        _titleController.text.trim().isEmpty
            ? 'event'
            : _titleController.text.trim(),
      );
      // File bytes → Supabase Storage (`tourist-images/events/...`).
      // Firestore only stores the returned public URL on save.
      final url = await uploadTourismCatalogImage(bytes, 'events/$slug');
      if (mounted) {
        setState(() {
          _imageController.text = url;
          _uploadingImage = false;
        });
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Image uploaded to Supabase Storage.')),
        );
      }
    } catch (e) {
      if (mounted) {
        setState(() => _uploadingImage = false);
        final network =
            e.toString().contains('network-request-failed') ||
            e.toString().contains('SocketException') ||
            e.toString().contains('ClientException');
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              network
                  ? 'Image upload timed out. Check your connection, then tap the image to retry — or Save without an image.'
                  : 'Image upload failed: $e',
            ),
            backgroundColor: Colors.red,
          ),
        );
      }
    }
  }

  Widget _buildImagePlaceholder() {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(
            Icons.add_photo_alternate,
            size: 48,
            color: AppColors.primary.withValues(alpha: 0.6),
          ),
          const SizedBox(height: 8),
          Text(
            'Tap to pick from device',
            style: TextStyle(fontSize: 13, color: AppColors.textGrey),
          ),
        ],
      ),
    );
  }

  Future<List<String>?> _uploadExtraPhotos() async {
    if (_extraBytes.isEmpty) return List<String>.from(_galleryUrls);
    final slug = _folderSlug(
      _titleController.text.trim().isEmpty
          ? 'event'
          : _titleController.text.trim(),
    );
    final gallery = List<String>.from(_galleryUrls);
    setState(() => _uploadingImage = true);
    try {
      for (final bytes in _extraBytes) {
        final url = await uploadTourismCatalogImage(
          bytes,
          'events/$slug/gallery',
        );
        gallery.add(url);
      }
      _extraBytes.clear();
      _galleryUrls = gallery;
      return gallery;
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Could not upload extra photos: $e'),
            backgroundColor: Colors.redAccent,
          ),
        );
      }
      return null;
    } finally {
      if (mounted) setState(() => _uploadingImage = false);
    }
  }

  Future<void> _save() async {
    if (_saving || _uploadingImage) return;
    if (!_formKey.currentState!.validate()) return;
    if (_selectedLocations.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Select at least one municipality.'),
          backgroundColor: Colors.redAccent,
        ),
      );
      return;
    }
    setState(() => _saving = true);
    if (_docId.trim().isEmpty) {
      _docId = newTourismEventDocId();
    }

    // Retry pending image upload before writing Firestore (URL may still be empty).
    if (_imageController.text.trim().isEmpty &&
        _previewBytes != null &&
        _previewBytes!.isNotEmpty) {
      setState(() => _uploadingImage = true);
      try {
        final slug = _folderSlug(
          _titleController.text.trim().isEmpty
              ? 'event'
              : _titleController.text.trim(),
        );
        final url = await uploadTourismCatalogImage(
          _previewBytes!,
          'events/$slug',
        );
        if (mounted) _imageController.text = url;
      } catch (e) {
        if (mounted) {
          setState(() => _uploadingImage = false);
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                'Could not upload image ($e). Saving event without image.',
              ),
              backgroundColor: Colors.orange,
            ),
          );
        }
      } finally {
        if (mounted) setState(() => _uploadingImage = false);
      }
    }

    var rangeStart = eventCalendarDay(_rangeStart);
    var rangeEnd = eventCalendarDay(_rangeEnd);
    if (rangeEnd.isBefore(rangeStart)) {
      if (mounted) {
        setState(() => _saving = false);
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('End date must be on or after the start date.'),
          ),
        );
      }
      return;
    }
    if (!_allDay &&
        rangeStart == rangeEnd &&
        _endTime.hour * 60 + _endTime.minute <=
            _dateTime.hour * 60 + _dateTime.minute) {
      if (mounted) {
        setState(() => _saving = false);
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('End time must be after the start time.'),
          ),
        );
      }
      return;
    }
    final gallery = await _uploadExtraPhotos();
    if (!mounted || gallery == null) {
      if (mounted) setState(() => _saving = false);
      return;
    }
    final oneDay = rangeStart == rangeEnd;
    final startWhen = DateTime(
      rangeStart.year,
      rangeStart.month,
      rangeStart.day,
      _allDay ? 0 : _dateTime.hour,
      _allDay ? 0 : _dateTime.minute,
    );
    final endWhen = DateTime(
      rangeEnd.year,
      rangeEnd.month,
      rangeEnd.day,
      _allDay ? 0 : _endTime.hour,
      _allDay ? 0 : _endTime.minute,
    );
    final locationNames = _selectedLocations.toList()
      ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    final ev = TourismEvent(
      id: _docId,
      title: _titleController.text.trim(),
      imagePath: _imageController.text.trim(),
      venue: _venueController.text.trim(),
      municipality: locationNames.join(', '),
      municipalities: locationNames,
      dateTime: startWhen,
      dateMode: oneDay
          ? TourismEventDateMode.single
          : TourismEventDateMode.range,
      eventDates: const [],
      rangeStart: oneDay ? null : rangeStart,
      rangeEnd: oneDay ? null : rangeEnd,
      eventType: _eventType,
      description: _descriptionController.text.trim(),
      audienceScope: widget.existing?.audienceScope ?? '',
      municipalityId: widget.existing?.municipalityId ?? '',
      allDay: _allDay,
      endsAt: endWhen,
      galleryImagePaths: gallery,
    );
    try {
      await upsertTourismEventToFirestore(ev);
    } catch (e, st) {
      debugPrint('upsertTourismEventToFirestore failed: $e\n$st');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Failed to save event: ${friendlyFirestoreError(e)}'),
            backgroundColor: Colors.redAccent,
          ),
        );
      }
      return;
    } finally {
      if (mounted) setState(() => _saving = false);
    }
    if (mounted) Navigator.pop(context, true);
  }

  List<String> get _typeChips {
    final chips = <String>[..._baseTypes];
    void add(String raw) {
      final label = normalizeCatalogEventType(raw);
      if (label.isEmpty) return;
      if (chips.any((item) => item.toLowerCase() == label.toLowerCase())) {
        return;
      }
      chips.add(label);
    }

    for (final type in governorCustomEventTypes) {
      add(type);
    }
    for (final type in _localTypes) {
      add(type);
    }
    add(_eventType);
    return chips;
  }

  int get _extraPhotoCount => _galleryUrls.length + _extraBytes.length;

  String _ymd(DateTime value) {
    final month = value.month.toString().padLeft(2, '0');
    final day = value.day.toString().padLeft(2, '0');
    return '${value.year}-$month-$day';
  }

  String _hhmm(TimeOfDay time) =>
      '${time.hour.toString().padLeft(2, '0')}:${time.minute.toString().padLeft(2, '0')}';

  String _scheduleHint() {
    final start = eventCalendarDay(_rangeStart);
    final end = eventCalendarDay(_rangeEnd);
    if (end.isBefore(start)) {
      return 'End date must be on or after the start date.';
    }
    if (!_allDay &&
        start == end &&
        _endTime.hour * 60 + _endTime.minute <=
            _dateTime.hour * 60 + _dateTime.minute) {
      return 'End time must be after the start time.';
    }
    final days = end.difference(start).inDays + 1;
    final when = _allDay
        ? 'all day'
        : '${_hhmm(TimeOfDay.fromDateTime(_dateTime))}–${_hhmm(_endTime)}';
    return 'Duration: $days day${days == 1 ? '' : 's'} · $when · Asia/Manila. '
        'It goes live at the start and expires at the end.';
  }

  Future<void> _pickDate({
    required DateTime current,
    required ValueChanged<DateTime> onPicked,
  }) async {
    final picked = await showDatePicker(
      context: context,
      initialDate: current,
      firstDate: DateTime.now().subtract(const Duration(days: 365)),
      lastDate: DateTime.now().add(const Duration(days: 730)),
    );
    if (picked != null) onPicked(eventCalendarDay(picked));
  }

  Future<void> _pickClock({
    required TimeOfDay current,
    required ValueChanged<TimeOfDay> onPicked,
  }) async {
    final picked = await showTimePicker(context: context, initialTime: current);
    if (picked != null) onPicked(picked);
  }

  Future<void> _pickExtraPhoto() async {
    if (_extraPhotoCount >= _maxExtraPhotos || _uploadingImage || _saving) {
      return;
    }
    final picker = ImagePicker();
    final file = await picker.pickImage(
      source: ImageSource.gallery,
      imageQuality: 82,
      maxWidth: 1600,
    );
    if (file == null) return;
    final bytes = await file.readAsBytes();
    if (!mounted || bytes.isEmpty) return;
    setState(() => _extraBytes.add(bytes));
  }

  Future<void> _addCategory() async {
    final entered = await showAddCategoryDialog(
      context,
      hint: 'e.g. sports',
      alreadyExists: (label) => eventTypeAlreadyExists(label, _typeChips),
    );
    final label = normalizeCatalogEventType(entered ?? '');
    if (label.isEmpty || !mounted) return;
    // Let the dialog finish closing before this form rebuilds.
    await Future<void>.delayed(const Duration(milliseconds: 300));
    if (!mounted) return;
    if (AuthRoles.isGovernorPortalUser()) {
      try {
        final saved = await addGovernorCustomEventType(label);
        if (!mounted) return;
        setState(() => _eventType = saved);
        return;
      } catch (e) {
        if (e is ArgumentError) {
          if (!mounted) return;
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(e.message.toString())),
          );
          return;
        }
      }
    }
    if (!mounted) return;
    setState(() {
      if (!_localTypes.any((type) => type.toLowerCase() == label.toLowerCase())) {
        _localTypes.add(label);
      }
      _eventType = label;
    });
  }

  bool _isBuiltInEventType(String name) {
    return _baseTypes.any((item) => item.toLowerCase() == name.toLowerCase());
  }

  Future<void> _deleteCategory(String name) async {
    if (_isBuiltInEventType(name)) return;
    final yes = await confirmDeleteCategory(context, name);
    if (!yes || !mounted) return;
    await Future<void>.delayed(const Duration(milliseconds: 300));
    if (!mounted) return;
    await deleteGovernorCustomEventType(name);
    if (!mounted) return;
    setState(() {
      _localTypes.removeWhere(
        (item) => item.toLowerCase() == name.toLowerCase(),
      );
      if (_eventType.toLowerCase() == name.toLowerCase()) {
        _eventType = _baseTypes.first;
      }
    });
  }

  bool get _hasCover =>
      _previewBytes != null || _imageController.text.trim().isNotEmpty;

  Widget _scheduleTile({
    required String label,
    required String value,
    required IconData icon,
    required VoidCallback onTap,
  }) {
    return Material(
      color: Colors.white,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: const Color(0xFFE5E7EB)),
          ),
          child: Row(
            children: [
              Icon(icon, size: 18, color: OptacaAdminTheme.primary),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      label,
                      style: const TextStyle(
                        color: OptacaAdminTheme.textMuted,
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    Text(
                      value,
                      style: const TextStyle(
                        color: OptacaAdminTheme.text,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _photoButton({
    required IconData icon,
    required String label,
    required VoidCallback? onPressed,
  }) {
    return OutlinedButton.icon(
      onPressed: onPressed,
      icon: Icon(icon, size: 18),
      label: Text(label),
      style: OutlinedButton.styleFrom(
        foregroundColor: OptacaAdminTheme.primary,
        side: const BorderSide(color: OptacaAdminTheme.primary),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final isEdit = widget.existing != null;
    final startTime = TimeOfDay.fromDateTime(_dateTime);
    final hint = _scheduleHint();
    final hintIsError = hint.startsWith('End ');
    return Scaffold(
      backgroundColor: Colors.white,
      body: Form(
        key: _formKey,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 18, 8, 4),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      isEdit ? 'Edit Post' : 'New Post',
                      style: const TextStyle(
                        fontSize: 22,
                        fontWeight: FontWeight.w800,
                        color: OptacaAdminTheme.text,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: 'Close',
                    onPressed: _saving ? null : () => Navigator.pop(context),
                    icon: const Icon(Icons.close_rounded),
                  ),
                ],
              ),
            ),
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    TextFormField(
                      controller: _titleController,
                      textInputAction: TextInputAction.next,
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                      ),
                      decoration: const InputDecoration(
                        labelText: 'Title',
                        border: OutlineInputBorder(),
                      ),
                      validator: (value) => value?.trim().isEmpty ?? true
                          ? 'Enter an event title'
                          : null,
                    ),
                    const SizedBox(height: 14),
                    const Text(
                      'Category / Type',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: OptacaAdminTheme.text,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final type in _typeChips)
                          if (_isBuiltInEventType(type))
                            ChoiceChip(
                              label: Text(type),
                              selected: _eventType.toLowerCase() ==
                                  type.toLowerCase(),
                              showCheckmark: true,
                              checkmarkColor: Colors.white,
                              selectedColor: OptacaAdminTheme.primary,
                              labelStyle: TextStyle(
                                color: _eventType.toLowerCase() ==
                                        type.toLowerCase()
                                    ? Colors.white
                                    : OptacaAdminTheme.text,
                                fontWeight: FontWeight.w600,
                                fontSize: 12,
                              ),
                              onSelected: (_) =>
                                  setState(() => _eventType = type),
                            )
                          else
                            InputChip(
                              label: Text(type),
                              selected: _eventType.toLowerCase() ==
                                  type.toLowerCase(),
                              selectedColor: OptacaAdminTheme.primary,
                              checkmarkColor: Colors.white,
                              labelStyle: TextStyle(
                                color: _eventType.toLowerCase() ==
                                        type.toLowerCase()
                                    ? Colors.white
                                    : OptacaAdminTheme.text,
                                fontWeight: FontWeight.w600,
                                fontSize: 12,
                              ),
                              deleteIconColor: _eventType.toLowerCase() ==
                                      type.toLowerCase()
                                  ? Colors.white
                                  : OptacaAdminTheme.textMuted,
                              onSelected: (_) =>
                                  setState(() => _eventType = type),
                              onDeleted: _saving
                                  ? null
                                  : () => _deleteCategory(type),
                            ),
                        ActionChip(
                          avatar: const Icon(
                            Icons.add_rounded,
                            size: 16,
                            color: OptacaAdminTheme.primary,
                          ),
                          label: const Text('Add category'),
                          onPressed: _saving ? null : _addCategory,
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('All day'),
                      subtitle: const Text(
                        'Times use Asia/Manila.',
                        style: TextStyle(fontSize: 12),
                      ),
                      value: _allDay,
                      activeThumbColor: Colors.white,
                      activeTrackColor: OptacaAdminTheme.primary,
                      onChanged: (value) => setState(() => _allDay = value),
                    ),
                    Row(
                      children: [
                        Expanded(
                          child: _scheduleTile(
                            label: 'Start date',
                            value: _ymd(_rangeStart),
                            icon: Icons.calendar_month_rounded,
                            onTap: () => _pickDate(
                              current: _rangeStart,
                              onPicked: (value) => setState(() {
                                _rangeStart = value;
                                if (_rangeEnd.isBefore(_rangeStart)) {
                                  _rangeEnd = _rangeStart;
                                }
                              }),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: _scheduleTile(
                            label: 'End date',
                            value: _ymd(_rangeEnd),
                            icon: Icons.event_rounded,
                            onTap: () => _pickDate(
                              current: _rangeEnd.isBefore(_rangeStart)
                                  ? _rangeStart
                                  : _rangeEnd,
                              onPicked: (value) => setState(() {
                                _rangeEnd = value.isBefore(_rangeStart)
                                    ? _rangeStart
                                    : value;
                              }),
                            ),
                          ),
                        ),
                      ],
                    ),
                    if (!_allDay) ...[
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          Expanded(
                            child: _scheduleTile(
                              label: 'Start time',
                              value: _hhmm(startTime),
                              icon: Icons.schedule_rounded,
                              onTap: () => _pickClock(
                                current: startTime,
                                onPicked: (value) => setState(() {
                                  _dateTime = DateTime(
                                    _dateTime.year,
                                    _dateTime.month,
                                    _dateTime.day,
                                    value.hour,
                                    value.minute,
                                  );
                                }),
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: _scheduleTile(
                              label: 'End time',
                              value: _hhmm(_endTime),
                              icon: Icons.schedule_rounded,
                              onTap: () => _pickClock(
                                current: _endTime,
                                onPicked: (value) =>
                                    setState(() => _endTime = value),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                    const SizedBox(height: 8),
                    Text(
                      hint,
                      style: TextStyle(
                        fontSize: 12,
                        height: 1.35,
                        color: hintIsError
                            ? Colors.red.shade700
                            : OptacaAdminTheme.textMuted,
                      ),
                    ),
                    const SizedBox(height: 14),
                    TextFormField(
                      controller: _descriptionController,
                      minLines: 4,
                      maxLines: 6,
                      decoration: const InputDecoration(
                        labelText: 'Details',
                        alignLabelWithHint: true,
                        border: OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: 14),
                    FormField<Set<String>>(
                      validator: (_) => _selectedLocations.isEmpty
                          ? 'Select a municipality'
                          : null,
                      builder: (state) => EventLocationMultiSelect(
                        selectedNames: _selectedLocations,
                        errorText: state.errorText,
                        onChanged: (next) {
                          setState(() => _selectedLocations = next);
                          state.didChange(next);
                        },
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextFormField(
                      controller: _venueController,
                      decoration: const InputDecoration(
                        labelText: 'Venue',
                        hintText: 'Specific place (e.g. plaza, gym, church)',
                        border: OutlineInputBorder(),
                      ),
                      validator: (value) => value?.trim().isEmpty ?? true
                          ? 'Enter a venue'
                          : null,
                    ),
                    if (_hasCover) ...[
                      const SizedBox(height: 14),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(12),
                        child: CatalogImagePreview(
                          bytes: _previewBytes,
                          imagePath: _imageController.text,
                          height: 160,
                          borderRadius: BorderRadius.zero,
                          fallback: _buildImagePlaceholder(),
                        ),
                      ),
                    ],
                    if (_extraPhotoCount > 0) ...[
                      const SizedBox(height: 8),
                      SizedBox(
                        height: 64,
                        child: ListView(
                          scrollDirection: Axis.horizontal,
                          children: [
                            for (var i = 0; i < _galleryUrls.length; i++)
                              Padding(
                                padding: const EdgeInsets.only(right: 8),
                                child: ClipRRect(
                                  borderRadius: BorderRadius.circular(8),
                                  child: Image.network(
                                    _galleryUrls[i],
                                    width: 64,
                                    height: 64,
                                    fit: BoxFit.cover,
                                    errorBuilder: (_, _, _) => const SizedBox(
                                      width: 64,
                                      height: 64,
                                      child: ColoredBox(color: Color(0xFFF3F4F6)),
                                    ),
                                  ),
                                ),
                              ),
                            for (final bytes in _extraBytes)
                              Padding(
                                padding: const EdgeInsets.only(right: 8),
                                child: ClipRRect(
                                  borderRadius: BorderRadius.circular(8),
                                  child: Image.memory(
                                    bytes,
                                    width: 64,
                                    height: 64,
                                    fit: BoxFit.cover,
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ],
                    const SizedBox(height: 12),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        _photoButton(
                          icon: Icons.photo_library_outlined,
                          label: _hasCover ? 'Change photo' : 'Add photo',
                          onPressed: _uploadingImage || _saving ? null : _pickImage,
                        ),
                        _photoButton(
                          icon: Icons.add_photo_alternate_outlined,
                          label:
                              'More photos ($_extraPhotoCount/$_maxExtraPhotos)',
                          onPressed: _extraPhotoCount >= _maxExtraPhotos ||
                                  _uploadingImage ||
                                  _saving
                              ? null
                              : _pickExtraPhoto,
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 14),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TextButton(
                    onPressed: _saving ? null : () => Navigator.pop(context),
                    child: const Text(
                      'Cancel',
                      style: TextStyle(color: OptacaAdminTheme.textMuted),
                    ),
                  ),
                  const SizedBox(width: 8),
                  FilledButton.icon(
                    onPressed: _saving || _uploadingImage ? null : _save,
                    style: FilledButton.styleFrom(
                      backgroundColor: OptacaAdminTheme.primary,
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 18,
                        vertical: 12,
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(24),
                      ),
                    ),
                    icon: _saving
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Colors.white,
                            ),
                          )
                        : Icon(
                            isEdit ? Icons.check_rounded : Icons.send_rounded,
                            size: 18,
                          ),
                    label: Text(
                      _saving ? 'Saving…' : (isEdit ? 'Save' : 'Publish'),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}


Future<bool> openAdminEventForm(
  BuildContext context, {
  TourismEvent? existing,
}) async {
  final size = MediaQuery.sizeOf(context);
  final saved = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: SizedBox(
        width: size.width < 640 ? size.width : 560,
        height: size.height * 0.9,
        child: AdminEventFormPage(existing: existing),
      ),
    ),
  );
  if (saved == true && context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Event saved successfully!')),
    );
  }
  return saved == true;
}
