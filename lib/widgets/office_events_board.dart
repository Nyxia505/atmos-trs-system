import 'dart:async' show unawaited;

import 'package:atmos_trs_system/config/session_storage.dart';
import 'package:atmos_trs_system/services/lgu_event_service.dart';
import 'package:atmos_trs_system/widgets/lgu_events_calendar.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:trip_plan/admin_event_form_page.dart';
import 'package:trip_plan/catalog_publisher.dart';
import 'package:trip_plan/data.dart';
import 'package:trip_plan/event_datetime_format.dart';
import 'package:trip_plan/event_schedule.dart';
import 'package:trip_plan/firestore_loader.dart';
import 'package:trip_plan/services/tourism_session.dart';
import 'package:trip_plan/widgets/municipality_image.dart';

/// Events feed shared by the Governor and OPTACA dashboards.
/// Posts are grouped by who published them, and the calendar matches the LGU.
class OfficeEventsBoard extends StatefulWidget {
  const OfficeEventsBoard({super.key});

  @override
  State<OfficeEventsBoard> createState() => _OfficeEventsBoardState();
}

enum _OfficeTab { lgu, governor, optaca, calendar }

class _OfficeEventsBoardState extends State<OfficeEventsBoard> {
  _OfficeTab _tab = _OfficeTab.lgu;
  bool _loading = true;
  Object? _error;
  String _calendarView = 'month';
  bool _viewerIsGovernor = false;
  late DateTime _month;
  late DateTime _selectedDay;

  static const _accent = Color(0xFFF97316);

  @override
  void initState() {
    super.initState();
    final now = LguEventService.manilaNow();
    _month = DateTime(now.year, now.month);
    _selectedDay = DateTime(now.year, now.month, now.day);
    final email = FirebaseAuth.instance.currentUser?.email ?? '';
    _viewerIsGovernor =
        SessionStorage.getRoleFromEmail(email) == UserRole.governor;
    unawaited(_confirmViewerRole());
    _loading = _posts().isEmpty;
    _load(silent: !_loading);
  }

  Future<void> _confirmViewerRole() async {
    final role = await SessionStorage.getStoredRole();
    if (!mounted || role != UserRole.governor || _viewerIsGovernor) return;
    setState(() => _viewerIsGovernor = true);
  }

  /// The Governor can change only Governor posts. LGU and OPTACA posts stay.
  bool _canManage(TourismNewsFeedItem item) {
    if (!_viewerIsGovernor) return true;
    return _officeOf(item) == _OfficeTab.governor;
  }

  List<TourismNewsFeedItem> _posts() {
    return [
      for (final item in buildNewsFeedItemsSorted())
        if (!_isMirror(item)) item,
    ];
  }

  bool _isMirror(TourismNewsFeedItem item) {
    return item is TourismNewsFeedEvent &&
        (item.event.isAnnouncementMirror ||
            isAnnouncementMirrorId(item.event.id));
  }

  Future<void> _load({bool silent = false}) async {
    if (!silent && mounted) setState(() => _loading = true);
    try {
      await loadAdminGovernorCatalogsFromFirestore().timeout(
        const Duration(seconds: 30),
      );
      if (mounted) _error = null;
    } catch (e) {
      if (mounted) _error = e;
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  CatalogPublisher _publisher(TourismNewsFeedItem item) {
    return switch (item) {
      TourismNewsFeedEvent(:final event) => resolveCatalogPublisher(
          publisherOffice: event.publisherOffice,
          createdBy: event.createdBy,
          createdByUid: event.createdByUid,
          municipalityId: event.municipalityId,
          municipalityName: event.municipality,
        ),
      TourismNewsFeedAnnouncement(:final announcement) =>
        resolveCatalogPublisher(
          publisherOffice: announcement.publisherOffice,
          createdBy: announcement.createdBy,
          createdByUid: announcement.createdByUid,
          municipalityId: announcement.municipalityId,
          municipalityName: announcement.municipality,
        ),
    };
  }

  _OfficeTab _officeOf(TourismNewsFeedItem item) {
    return switch (_publisher(item).kind) {
      CatalogPublisherKind.governor => _OfficeTab.governor,
      CatalogPublisherKind.optaca => _OfficeTab.optaca,
      _ => _OfficeTab.lgu,
    };
  }

  List<TourismNewsFeedItem> _forTab(_OfficeTab tab) {
    return [for (final item in _posts()) if (_officeOf(item) == tab) item];
  }

  String _title(TourismNewsFeedItem item) {
    return switch (item) {
      TourismNewsFeedEvent(:final event) => event.title,
      TourismNewsFeedAnnouncement(:final announcement) => announcement.title,
    };
  }

  String _image(TourismNewsFeedItem item) {
    return switch (item) {
      TourismNewsFeedEvent(:final event) => event.imagePath,
      TourismNewsFeedAnnouncement(:final announcement) =>
        announcement.imagePath,
    };
  }

  String _place(TourismNewsFeedItem item) {
    return switch (item) {
      TourismNewsFeedEvent(:final event) => event.locationNames.isNotEmpty
          ? event.locationNames.join(', ')
          : event.municipality,
      TourismNewsFeedAnnouncement(:final announcement) =>
        announcement.municipality,
    };
  }

  String _type(TourismNewsFeedItem item) {
    final raw = switch (item) {
      TourismNewsFeedEvent(:final event) => event.eventType,
      TourismNewsFeedAnnouncement(:final announcement) => announcement.type,
    };
    final type = raw.trim();
    return type.isEmpty ? 'Event' : type;
  }

  String _id(TourismNewsFeedItem item) {
    return switch (item) {
      TourismNewsFeedEvent(:final event) => event.id,
      TourismNewsFeedAnnouncement(:final announcement) => announcement.id,
    };
  }

  List<DateTime> _daysOf(TourismNewsFeedItem item) {
    return switch (item) {
      TourismNewsFeedEvent(:final event) => eventExpandedCalendarDays(event),
      TourismNewsFeedAnnouncement(:final announcement) => [
          DateTime(
            announcement.publishedAt.year,
            announcement.publishedAt.month,
            announcement.publishedAt.day,
          ),
        ],
    };
  }

  List<Map<String, dynamic>> _calendarEvents() {
    final maps = <Map<String, dynamic>>[];
    for (final item in _posts()) {
      final id = _id(item);
      final title = _title(item);
      final image = _image(item);
      for (final day in _daysOf(item)) {
        final key = DateTime(day.year, day.month, day.day);
        maps.add({
          'id': '$id-${key.year}-${key.month}-${key.day}',
          'sourceId': id,
          'title': title,
          'imageUrl': image,
          'startsAt': key.toIso8601String(),
          'allDay': true,
          'published': true,
        });
      }
    }
    return maps;
  }

  List<TourismNewsFeedItem> _onDay(DateTime day) {
    final key = DateTime(day.year, day.month, day.day);
    return [
      for (final item in _posts())
        if (_daysOf(item).any(
          (date) =>
              date.year == key.year &&
              date.month == key.month &&
              date.day == key.day,
        ))
          item,
    ];
  }

  TourismEvent _draftFrom(TourismNewsFeedItem item) {
    return switch (item) {
      TourismNewsFeedEvent(:final event) => event,
      TourismNewsFeedAnnouncement(:final announcement) => TourismEvent(
          id: '',
          title: announcement.title,
          imagePath: announcement.imagePath,
          venue: announcement.venue,
          municipality: announcement.municipality,
          municipalities: announcement.municipality.trim().isEmpty
              ? const []
              : [announcement.municipality.trim()],
          dateTime: announcement.publishedAt,
          eventType: announcement.type.trim().isEmpty
              ? 'General'
              : announcement.type.trim(),
          description: announcement.body,
        ),
    };
  }

  Future<void> _newPost() async {
    final saved = await openAdminEventForm(context);
    if (!saved || !mounted) return;
    await _load(silent: true);
  }

  Future<void> _edit(TourismNewsFeedItem item) async {
    if (!_canManage(item)) return;
    final saved = await openAdminEventForm(context, existing: _draftFrom(item));
    if (!mounted || !saved) return;
    if (item is TourismNewsFeedAnnouncement) {
      await deleteTourismAnnouncementFromFirestore(item.announcement.id);
    }
    await _load(silent: true);
  }

  Future<void> _delete(TourismNewsFeedItem item) async {
    if (!_canManage(item)) return;
    final title = _title(item);
    final yes = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Delete post?'),
        content: Text('Remove "$title"?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (yes != true || !mounted) return;
    switch (item) {
      case TourismNewsFeedEvent(:final event):
        await deleteTourismEventFromFirestore(event.id);
      case TourismNewsFeedAnnouncement(:final announcement):
        await deleteTourismAnnouncementFromFirestore(announcement.id);
    }
    await _load(silent: true);
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null && _posts().isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('Events could not be loaded'),
            const SizedBox(height: 8),
            Text('$_error', textAlign: TextAlign.center),
            const SizedBox(height: 12),
            FilledButton(onPressed: _load, child: const Text('Retry')),
          ],
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
          child: LayoutBuilder(
            builder: (context, constraints) {
              final stacked = constraints.maxWidth < 860;
              final tabs = _tabs();
              final create = FilledButton.icon(
                onPressed: _newPost,
                icon: const Icon(Icons.add_rounded, size: 18),
                label: const Text('New post'),
                style: FilledButton.styleFrom(
                  backgroundColor: _accent,
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 14,
                  ),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                ),
              );
              if (stacked) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    tabs,
                    const SizedBox(height: 10),
                    Align(alignment: Alignment.centerRight, child: create),
                  ],
                );
              }
              return Row(
                children: [
                  Expanded(child: tabs),
                  const SizedBox(width: 12),
                  create,
                ],
              );
            },
          ),
        ),
        const SizedBox(height: 12),
        Expanded(
          child: _tab == _OfficeTab.calendar ? _calendar() : _list(),
        ),
      ],
    );
  }

  Widget _tabs() {
    const specs = <(_OfficeTab, String, IconData)>[
      (_OfficeTab.lgu, 'LGU posts', Icons.location_city_rounded),
      (_OfficeTab.governor, 'Governor', Icons.account_balance_rounded),
      (_OfficeTab.optaca, 'OPTACA', Icons.apartment_rounded),
      (_OfficeTab.calendar, 'Calendar', Icons.calendar_month_rounded),
    ];
    return Container(
      padding: const EdgeInsets.all(6),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0xFFE5E7EB)),
      ),
      child: Row(
        children: [
          for (final spec in specs)
            Expanded(child: _tabChip(spec.$1, spec.$2, spec.$3)),
        ],
      ),
    );
  }

  Widget _tabChip(_OfficeTab tab, String label, IconData icon) {
    final selected = _tab == tab;
    final count = tab == _OfficeTab.calendar ? null : _forTab(tab).length;
    final fg = selected ? Colors.white : const Color(0xFF1F2937);
    return Material(
      color: selected ? _accent : const Color(0xFFF8FAFC),
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () => setState(() => _tab = tab),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 8),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, size: 18, color: fg),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  label,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: fg,
                    fontWeight: FontWeight.w800,
                    fontSize: 14,
                  ),
                ),
              ),
              if (count != null) ...[
                const SizedBox(width: 8),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                  decoration: BoxDecoration(
                    color: selected ? Colors.white : const Color(0xFFFFEDD5),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    '$count',
                    style: TextStyle(
                      color: selected ? _accent : const Color(0xFFC2410C),
                      fontSize: 12,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _list() {
    final items = _forTab(_tab);
    if (items.isEmpty) {
      final label = switch (_tab) {
        _OfficeTab.lgu => 'No posts from the cities and municipalities yet.',
        _OfficeTab.governor => 'No Governor posts yet.',
        _OfficeTab.optaca => 'No OPTACA posts yet.',
        _OfficeTab.calendar => 'Nothing scheduled.',
      };
      return Center(
        child: Text(label, style: const TextStyle(color: Color(0xFF6B7280))),
      );
    }
    return ListView.separated(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
      itemCount: items.length,
      separatorBuilder: (_, _) => const SizedBox(height: 10),
      itemBuilder: (context, index) => _card(items[index]),
    );
  }

  Widget _calendar() {
    final hits = _onDay(_selectedDay);
    const weekdays = [
      'Monday',
      'Tuesday',
      'Wednesday',
      'Thursday',
      'Friday',
      'Saturday',
      'Sunday',
    ];
    const months = [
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
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
      children: [
        LguEventsCalendar(
          month: _month,
          events: _calendarEvents(),
          accent: _accent,
          selectedDay: _selectedDay,
          viewMode: _calendarView,
          onViewModeChanged: (mode) => setState(() => _calendarView = mode),
          onMonthChanged: (month) => setState(() {
            _month = DateTime(month.year, month.month);
            if (_selectedDay.year != month.year ||
                _selectedDay.month != month.month) {
              _selectedDay = DateTime(month.year, month.month, 1);
            }
          }),
          onDaySelected: (day) => setState(() => _selectedDay = day),
          onEventTap: (event) {
            final sourceId = event['sourceId']?.toString() ?? '';
            for (final item in _posts()) {
              if (_id(item) == sourceId) {
                _edit(item);
                return;
              }
            }
          },
        ),
        const SizedBox(height: 16),
        const Text(
          'Events & Announcements',
          style: TextStyle(
            color: Color(0xFF1F2937),
            fontWeight: FontWeight.w800,
            fontSize: 20,
          ),
        ),
        const SizedBox(height: 2),
        Text(
          '${weekdays[_selectedDay.weekday - 1]}, ${months[_selectedDay.month - 1]} ${_selectedDay.day}, ${_selectedDay.year}'
          ' · ${hits.length} post${hits.length == 1 ? '' : 's'}',
          style: const TextStyle(
            color: _accent,
            fontSize: 13,
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 12),
        if (hits.isEmpty)
          const Text(
            'Nothing scheduled on this date.',
            style: TextStyle(color: Color(0xFF6B7280)),
          )
        else
          for (final item in hits) ...[
            _card(item),
            const SizedBox(height: 10),
          ],
      ],
    );
  }

  Widget _card(TourismNewsFeedItem item) {
    final image = _image(item);
    final office = switch (_officeOf(item)) {
      _OfficeTab.governor => 'Governor',
      _OfficeTab.optaca => 'OPTACA',
      _ => 'LGU',
    };
    final when = _daysOf(item);
    final canManage = _canManage(item);
    return Material(
      color: Colors.white,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: const BorderSide(color: Color(0xFFE5E7EB)),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: canManage ? () => _edit(item) : null,
        child: Padding(
          padding: const EdgeInsets.all(10),
          child: Row(
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: SizedBox(
                  width: 72,
                  height: 72,
                  child: image.isEmpty
                      ? const ColoredBox(
                          color: Color(0xFFF3F4F6),
                          child: Icon(Icons.event, color: _accent),
                        )
                      : buildMunicipalityImage(
                          image,
                          fallback: const ColoredBox(color: Color(0xFFF3F4F6)),
                        ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      children: [
                        _tag(_type(item)),
                        _tag(office),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text(
                      _title(item),
                      style: const TextStyle(
                        fontWeight: FontWeight.w800,
                        color: Color(0xFF1F2937),
                      ),
                    ),
                    if (when.isNotEmpty)
                      Text(
                        formatEventDateWords(when.first),
                        style: const TextStyle(
                          fontSize: 12,
                          color: Color(0xFF6B7280),
                        ),
                      ),
                    if (_place(item).isNotEmpty)
                      Text(
                        _place(item),
                        style: const TextStyle(
                          fontSize: 12,
                          color: Color(0xFF6B7280),
                        ),
                      ),
                  ],
                ),
              ),
              if (canManage)
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(
                      tooltip: 'Edit',
                      onPressed: () => _edit(item),
                      icon: const Icon(Icons.edit_outlined, color: Color(0xFFC2410C)),
                    ),
                    IconButton(
                      tooltip: 'Delete',
                      onPressed: () => _delete(item),
                      icon: Icon(Icons.delete_outline, color: Colors.red.shade400),
                    ),
                  ],
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _tag(String label) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: const Color(0xFFFFEDD5),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Text(
        label,
        style: const TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w700,
          color: Color(0xFFC2410C),
        ),
      ),
    );
  }
}
