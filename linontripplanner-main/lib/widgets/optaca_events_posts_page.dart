import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';

import '../admin_event_form_page.dart';
import '../catalog_publisher.dart';
import '../catalog_targeting.dart';
import '../data.dart';
import '../event_datetime_format.dart';
import '../event_schedule.dart';
import '../firestore_loader.dart';
import '../services/tourism_session.dart';
import '../theme/tourism_app_theme.dart';
import 'municipality_image.dart';
import 'optaca_portal_ui.dart';

enum _OptacaEventsFilter { lgu, province, mine, calendar }

/// OPTACA Events page in the LGU Events & Posts layout.
/// LGU is every city and municipality together. Province, My posts, and
/// Calendar are the other filters.
class OptacaEventsPostsPage extends StatefulWidget {
  const OptacaEventsPostsPage({super.key, required this.onChanged});

  final VoidCallback onChanged;

  @override
  State<OptacaEventsPostsPage> createState() => _OptacaEventsPostsPageState();
}

class _OptacaEventsPostsPageState extends State<OptacaEventsPostsPage> {
  _OptacaEventsFilter _filter = _OptacaEventsFilter.calendar;
  bool _loading = true;
  Object? _error;
  late DateTime _month;
  late DateTime _selectedDay;

  @override
  void initState() {
    super.initState();
    final today = DateTime.now();
    _month = DateTime(today.year, today.month);
    _selectedDay = DateTime(today.year, today.month, today.day);
    _loading = _posts().isEmpty;
    _load(silent: !_loading);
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

  String get _uid => FirebaseAuth.instance.currentUser?.uid ?? '';

  bool _isMine(TourismNewsFeedItem item) {
    final uid = _uid;
    if (uid.isEmpty) return false;
    return switch (item) {
      TourismNewsFeedEvent(:final event) => event.createdByUid == uid,
      TourismNewsFeedAnnouncement(:final announcement) =>
        announcement.createdByUid == uid,
    };
  }

  bool _isProvince(TourismNewsFeedItem item) {
    final publisher = _publisher(item);
    if (publisher.kind == CatalogPublisherKind.optaca) return true;
    return _provinceWide(item);
  }

  bool _isLgu(TourismNewsFeedItem item) {
    if (_isProvince(item)) return false;
    final publisher = _publisher(item);
    if (publisher.kind == CatalogPublisherKind.lgu) return true;
    final place = _place(item);
    return place.isNotEmpty;
  }

  bool _provinceWide(TourismNewsFeedItem item) {
    return switch (item) {
      TourismNewsFeedEvent(:final event) => isProvinceWideTarget(
          audienceScope: event.audienceScope,
          municipality: event.municipality,
          municipalityId: event.municipalityId,
        ),
      TourismNewsFeedAnnouncement(:final announcement) => isProvinceWideTarget(
          audienceScope: announcement.audienceScope,
          municipality: announcement.municipality,
          municipalityId: announcement.municipalityId,
        ),
    };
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

  List<TourismNewsFeedItem> _filtered() {
    final posts = _posts();
    return switch (_filter) {
      _OptacaEventsFilter.lgu => posts.where(_isLgu).toList(),
      _OptacaEventsFilter.province => posts.where(_isProvince).toList(),
      _OptacaEventsFilter.mine => posts.where(_isMine).toList(),
      _OptacaEventsFilter.calendar => posts,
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

  List<TourismNewsFeedItem> _onDay(DateTime day) {
    final key = DateTime(day.year, day.month, day.day);
    return [
      for (final item in _filtered())
        if (_daysOf(item).any(
          (date) =>
              date.year == key.year &&
              date.month == key.month &&
              date.day == key.day,
        ))
          item,
    ];
  }

  Future<void> _newPost() async {
    final saved = await openAdminEventForm(context);
    if (!saved || !mounted) return;
    await _load(silent: true);
    widget.onChanged();
  }

  Future<void> _edit(TourismNewsFeedItem item) async {
    final TourismEvent existing = switch (item) {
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
    final saved = await openAdminEventForm(context, existing: existing);
    if (!mounted || !saved) return;
    if (item is TourismNewsFeedAnnouncement) {
      await deleteTourismAnnouncementFromFirestore(item.announcement.id);
    }
    await _load(silent: true);
    widget.onChanged();
  }

  Future<void> _delete(TourismNewsFeedItem item) async {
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
    widget.onChanged();
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null && _posts().isEmpty) {
      return OptacaLoadError(
        title: 'Events could not be loaded',
        message: '$_error',
        onRetry: _load,
      );
    }
    final posts = _posts();
    final shown = _filtered();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              _filterChip(
                'LGU',
                posts.where(_isLgu).length,
                _OptacaEventsFilter.lgu,
              ),
              _filterChip(
                'Province',
                posts.where(_isProvince).length,
                _OptacaEventsFilter.province,
              ),
              _filterChip(
                'My posts',
                posts.where(_isMine).length,
                _OptacaEventsFilter.mine,
              ),
              _filterChip(
                'Calendar',
                null,
                _OptacaEventsFilter.calendar,
              ),
              FilledButton.icon(
                onPressed: _newPost,
                icon: const Icon(Icons.add_rounded, size: 18),
                label: const Text('New post'),
                style: FilledButton.styleFrom(
                  backgroundColor: OptacaAdminTheme.primary,
                  foregroundColor: Colors.white,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        Expanded(
          child: _filter == _OptacaEventsFilter.calendar
              ? _calendar()
              : _list(shown, empty: _emptyLabel()),
        ),
      ],
    );
  }

  String _emptyLabel() {
    return switch (_filter) {
      _OptacaEventsFilter.lgu =>
        'No posts from the 17 cities and municipalities yet.',
      _OptacaEventsFilter.province => 'No provincial posts yet.',
      _OptacaEventsFilter.mine => 'You have not published a post yet.',
      _OptacaEventsFilter.calendar => 'Nothing scheduled.',
    };
  }

  Widget _filterChip(String label, int? count, _OptacaEventsFilter value) {
    final selected = _filter == value;
    final text = count == null ? label : '$label  $count';
    return ChoiceChip(
      label: Text(text),
      selected: selected,
      showCheckmark: false,
      selectedColor: OptacaAdminTheme.primary,
      backgroundColor: const Color(0xFFF3F4F6),
      labelStyle: TextStyle(
        color: selected ? Colors.white : OptacaAdminTheme.text,
        fontWeight: FontWeight.w700,
        fontSize: 13,
      ),
      onSelected: (_) => setState(() => _filter = value),
    );
  }

  Widget _list(List<TourismNewsFeedItem> items, {required String empty}) {
    if (items.isEmpty) {
      return Center(
        child: Text(
          empty,
          style: const TextStyle(color: OptacaAdminTheme.textMuted),
        ),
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
    final days = _onDay(_selectedDay);
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
      children: [
        _monthGrid(),
        const SizedBox(height: 16),
        Text(
          'Events & Announcements',
          style: const TextStyle(
            fontSize: 16,
            fontWeight: FontWeight.w800,
            color: OptacaAdminTheme.text,
          ),
        ),
        Text(
          '${_weekday(_selectedDay)}, ${_monthName(_selectedDay.month)} ${_selectedDay.day}, ${_selectedDay.year} · ${days.length} post${days.length == 1 ? '' : 's'}',
          style: const TextStyle(
            fontSize: 12,
            color: OptacaAdminTheme.textMuted,
          ),
        ),
        const SizedBox(height: 10),
        if (days.isEmpty)
          const Text(
            'Nothing scheduled on this date.',
            style: TextStyle(color: OptacaAdminTheme.textMuted),
          )
        else
          for (final item in days) ...[
            _card(item),
            const SizedBox(height: 10),
          ],
      ],
    );
  }

  Widget _monthGrid() {
    final first = DateTime(_month.year, _month.month, 1);
    final leading = first.weekday % 7;
    final daysInMonth = DateTime(_month.year, _month.month + 1, 0).day;
    final today = DateTime.now();
    final cells = leading + daysInMonth;
    final rows = (cells / 7).ceil();
    return DecoratedBox(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: OptacaAdminTheme.primary, width: 1.4),
      ),
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 8, 8, 4),
            child: Row(
              children: [
                IconButton(
                  onPressed: () => setState(() {
                    _month = DateTime(_month.year, _month.month - 1);
                  }),
                  icon: const Icon(Icons.chevron_left),
                ),
                Text(
                  '${_monthName(_month.month)} ${_month.year}',
                  style: const TextStyle(fontWeight: FontWeight.w800),
                ),
                IconButton(
                  onPressed: () => setState(() {
                    _month = DateTime(_month.year, _month.month + 1);
                  }),
                  icon: const Icon(Icons.chevron_right),
                ),
                const Spacer(),
                TextButton(
                  onPressed: () => setState(() {
                    _month = DateTime(today.year, today.month);
                    _selectedDay = DateTime(today.year, today.month, today.day);
                  }),
                  child: const Text('Today'),
                ),
              ],
            ),
          ),
          Container(
            color: OptacaAdminTheme.primary,
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Row(
              children: [
                for (final label in ['SUN', 'MON', 'TUE', 'WED', 'THU', 'FRI', 'SAT'])
                  Expanded(
                    child: Text(
                      label,
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 12,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
              ],
            ),
          ),
          for (var row = 0; row < rows; row++)
            SizedBox(
              height: 92,
              child: Row(
                children: [
                  for (var col = 0; col < 7; col++)
                    Expanded(
                      child: _dayCell(
                        index: row * 7 + col,
                        leading: leading,
                        daysInMonth: daysInMonth,
                        today: today,
                      ),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _dayCell({
    required int index,
    required int leading,
    required int daysInMonth,
    required DateTime today,
  }) {
    final dayNumber = index - leading + 1;
    if (dayNumber < 1 || dayNumber > daysInMonth) {
      return const DecoratedBox(
        decoration: BoxDecoration(
          border: Border(
            top: BorderSide(color: Color(0xFFF3F4F6)),
            right: BorderSide(color: Color(0xFFF3F4F6)),
          ),
        ),
      );
    }
    final day = DateTime(_month.year, _month.month, dayNumber);
    final selected = day == _selectedDay;
    final isToday = day.year == today.year &&
        day.month == today.month &&
        day.day == today.day;
    final titles = _onDay(day).map(_title).take(2).toList();
    return InkWell(
      onTap: () => setState(() => _selectedDay = day),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: selected ? OptacaAdminTheme.lightOrange : Colors.white,
          border: Border.all(
            color: isToday ? OptacaAdminTheme.primary : const Color(0xFFF3F4F6),
          ),
        ),
        child: Padding(
          padding: const EdgeInsets.all(4),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '$dayNumber',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: isToday
                      ? OptacaAdminTheme.primary
                      : OptacaAdminTheme.textMuted,
                ),
              ),
              for (final title in titles)
                Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 10,
                    color: OptacaAdminTheme.darkOrange,
                    fontWeight: FontWeight.w600,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _card(TourismNewsFeedItem item) {
    final image = _image(item);
    return Material(
      color: Colors.white,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: const BorderSide(color: OptacaAdminTheme.border),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () => _edit(item),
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
                          child: Icon(Icons.event, color: OptacaAdminTheme.primary),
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
                        _tag(_sourceLabel(item)),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text(
                      _title(item),
                      style: const TextStyle(
                        fontWeight: FontWeight.w800,
                        color: OptacaAdminTheme.text,
                      ),
                    ),
                    Text(
                      formatEventDateWords(_daysOf(item).first),
                      style: const TextStyle(
                        fontSize: 12,
                        color: OptacaAdminTheme.textMuted,
                      ),
                    ),
                    if (_place(item).isNotEmpty)
                      Text(
                        _place(item),
                        style: const TextStyle(
                          fontSize: 12,
                          color: OptacaAdminTheme.textMuted,
                        ),
                      ),
                  ],
                ),
              ),
              IconButton(
                tooltip: 'Delete',
                onPressed: () => _delete(item),
                icon: Icon(Icons.delete_outline, color: Colors.red.shade400),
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
        color: OptacaAdminTheme.lightOrange,
        borderRadius: BorderRadius.circular(20),
      ),
      child: Text(
        label,
        style: const TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w700,
          color: OptacaAdminTheme.darkOrange,
        ),
      ),
    );
  }

  String _sourceLabel(TourismNewsFeedItem item) {
    if (_isMine(item)) return 'My post';
    if (_isProvince(item)) return 'Province';
    return 'LGU';
  }

  String _title(TourismNewsFeedItem item) {
    return switch (item) {
      TourismNewsFeedEvent(:final event) => event.title,
      TourismNewsFeedAnnouncement(:final announcement) => announcement.title,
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
    return names[month - 1];
  }

  String _weekday(DateTime day) {
    const names = [
      'Monday',
      'Tuesday',
      'Wednesday',
      'Thursday',
      'Friday',
      'Saturday',
      'Sunday',
    ];
    return names[day.weekday - 1];
  }
}
