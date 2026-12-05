import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter/material.dart';

import 'admin_event_form_page.dart';
import 'catalog_publisher.dart';
import 'data.dart';
import 'event_datetime_format.dart';
import 'firestore_loader.dart';
import 'event_schedule.dart';
import 'services/tourism_session.dart';
import 'widgets/admin_bulk_selection_bar.dart';
import 'widgets/municipality_image.dart';
import 'widgets/optaca_portal_ui.dart';
import 'widgets/tourism_plan_ui.dart';

enum GovernorFeedPhase { upcoming, ongoing, expired }

GovernorFeedPhase governorFeedPhase(DateTime when, DateTime now) {
  return switch (governorBoardPhase(when, now)) {
    GovernorBoardPhase.upcoming => GovernorFeedPhase.upcoming,
    GovernorBoardPhase.ongoing => GovernorFeedPhase.ongoing,
    GovernorBoardPhase.expired => GovernorFeedPhase.expired,
  };
}

/// Upcoming first (soonest), then ongoing, then expired (most recently ended).
List<TourismNewsFeedItem> sortGovernorEventsFeed(
  List<TourismNewsFeedItem> items,
  DateTime now,
) {
  final copy = List<TourismNewsFeedItem>.from(items);
  copy.sort((a, b) {
    final phaseA = governorFeedPhase(a.sortDate, now);
    final phaseB = governorFeedPhase(b.sortDate, now);
    if (phaseA != phaseB) return phaseA.index.compareTo(phaseB.index);
    if (phaseA == GovernorFeedPhase.expired) {
      return b.sortDate.compareTo(a.sortDate);
    }
    return a.sortDate.compareTo(b.sortDate);
  });
  return copy;
}

TourismEvent _eventDraftFromAnnouncement(TourismAnnouncement announcement) {
  final place = announcement.municipality.trim();
  final type = announcement.type.trim();
  return TourismEvent(
    id: '',
    title: announcement.title,
    imagePath: announcement.imagePath,
    venue: announcement.venue,
    municipality: place,
    municipalities: place.isEmpty ? const [] : [place],
    dateTime: announcement.publishedAt,
    eventType: type.isEmpty ? 'General' : type,
    description: announcement.body,
  );
}

void _confirmAnnouncementDelete(
  BuildContext context,
  String title,
  VoidCallback onConfirm,
) {
  showDialog<void>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('Delete'),
      content: Text('Remove announcement "$title"?'),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      actionsPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () {
            Navigator.pop(ctx);
            onConfirm();
          },
          style: FilledButton.styleFrom(
            backgroundColor: Colors.red.shade500,
            foregroundColor: Colors.white,
          ),
          child: const Text('Delete'),
        ),
      ],
    ),
  );
}

void _confirmEventDelete(
  BuildContext context,
  String title,
  VoidCallback onConfirm,
) {
  showDialog<void>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('Delete'),
      content: Text('Remove event "$title"?'),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      actionsPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () {
            Navigator.pop(ctx);
            onConfirm();
          },
          style: FilledButton.styleFrom(
            backgroundColor: Colors.red.shade500,
            foregroundColor: Colors.white,
          ),
          child: const Text('Delete'),
        ),
      ],
    ),
  );
}

/// Governor portal: Firestore `announcements` plus `events` (same feed as user notifications).
class AdminAnnouncementsTab extends StatefulWidget {
  final VoidCallback onChanged;

  const AdminAnnouncementsTab({super.key, required this.onChanged});

  @override
  State<AdminAnnouncementsTab> createState() => _AdminAnnouncementsTabState();
}

class _AdminAnnouncementsTabState extends State<AdminAnnouncementsTab> {
  bool _loading = true;
  Object? _error;
  final Set<String> _selectedIds = {};
  bool _deleting = false;

  @override
  void initState() {
    super.initState();
    _loading = sortGovernorEventsFeed(
      buildNewsFeedItemsSorted(),
      DateTime.now(),
    ).isEmpty;
    _load(silent: !_loading);
  }

  Future<void> _load({bool silent = false}) async {
    if (!silent && mounted) setState(() => _loading = true);
    try {
      await loadAdminGovernorCatalogsFromFirestore().timeout(
        const Duration(seconds: 30),
      );
      if (mounted) _error = null;
    } catch (e, st) {
      debugPrint('Announcements feed load: $e\n$st');
      if (mounted) _error = e;
    } finally {
      if (mounted) {
        final visible = {for (final a in tourismAnnouncements) a.id};
        _selectedIds.removeWhere((id) => !visible.contains(id));
        setState(() => _loading = false);
      }
    }
  }

  void _toggleAnnouncement(String id) {
    if (_deleting) return;
    setState(() {
      if (!_selectedIds.add(id)) _selectedIds.remove(id);
    });
  }

  void _selectAllAnnouncements() {
    if (_deleting) return;
    setState(() {
      _selectedIds
        ..clear()
        ..addAll(tourismAnnouncements.map((a) => a.id));
    });
  }

  Future<void> _deleteSelectedAnnouncements() async {
    if (_deleting || _selectedIds.isEmpty) return;
    final count = _selectedIds.length;
    final confirmed = await confirmAdminBulkDelete(
      context,
      count: count,
      nounSingular: 'announcement',
      nounPlural: 'announcements',
    );
    if (!confirmed || !mounted) return;
    final ids = Set<String>.from(_selectedIds);
    setState(() => _deleting = true);
    try {
      final result = await deleteTourismAnnouncementsByIds(ids);
      if (!mounted) return;
      setState(() {
        _selectedIds.removeAll(result.deletedIds);
        _deleting = false;
      });
      widget.onChanged();
      final deletedCount = result.deletedIds.length;
      final message = result.hasFailures
          ? '$deletedCount announcements deleted. ${result.failedIds.length} could not be deleted.'
          : '$deletedCount announcements deleted successfully.';
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(message)),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => _deleting = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Failed to delete announcements: $e'),
          backgroundColor: Colors.redAccent,
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null &&
        sortGovernorEventsFeed(buildNewsFeedItemsSorted(), DateTime.now())
            .isEmpty) {
      return OptacaLoadError(
        title: 'Announcements could not be loaded',
        message: '$_error',
        onRetry: _load,
      );
    }
    final feed = sortGovernorEventsFeed(
      buildNewsFeedItemsSorted(),
      DateTime.now(),
    );
    final announcementCount = tourismAnnouncements.length;
    final selectedCount = _selectedIds.length;
    final allSelected =
        announcementCount > 0 && selectedCount == announcementCount;
    final selectAllTristate = selectedCount == 0
        ? false
        : allSelected
            ? true
            : null;
    return Stack(
      children: [
        Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Expanded(
                    child: TourismPlanUi.sectionTitleBar(
                      title: 'All announcements',
                    ),
                  ),
                  Flexible(
                    child: AdminBulkSelectionBar(
                      selectedCount: selectedCount,
                      totalVisible: announcementCount,
                      nounPlural: 'announcements',
                      onSelectAllVisible: _selectAllAnnouncements,
                      onClear: () => setState(_selectedIds.clear),
                      onDelete: _deleteSelectedAnnouncements,
                      deleting: _deleting,
                      selectAllChecked: allSelected,
                      selectAllTristate: selectAllTristate,
                      alignEnd: true,
                      compact: true,
                    ),
                  ),
                ],
              ),
            ),
            Expanded(
              child: feed.isEmpty
                  ? const Center(
                      child: Text(
                        'No announcements or events yet.\n'
                        'Tap + for news or the calendar button for an event.',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: AppColors.textGrey,
                          fontSize: 15,
                        ),
                      ),
                    )
                  : ListView.builder(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 140),
            itemCount: feed.length,
            itemBuilder: (context, index) {
              final item = feed[index];
              switch (item) {
                case TourismNewsFeedAnnouncement(:final announcement):
                  final a = announcement;
                  final selected = _selectedIds.contains(a.id);
                  return Card(
                    margin: const EdgeInsets.only(bottom: 10),
                    color: selected
                        ? AppColors.primary.withValues(alpha: 0.06)
                        : null,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Checkbox(
                          value: selected,
                          onChanged: (_) => _toggleAnnouncement(a.id),
                        ),
                        Expanded(
                          child: ListTile(
                      contentPadding: const EdgeInsets.fromLTRB(0, 8, 8, 8),
                      leading: ClipRRect(
                        borderRadius: BorderRadius.circular(8),
                        child: SizedBox(
                          width: 56,
                          height: 56,
                          child: a.imagePath.isNotEmpty
                              ? buildMunicipalityImage(
                                  a.imagePath,
                                  fallback: Container(
                                    color: AppColors.primary
                                        .withValues(alpha: 0.15),
                                    child: const Icon(
                                      Icons.campaign_outlined,
                                      color: AppColors.primary,
                                    ),
                                  ),
                                )
                              : Container(
                                  color: AppColors.primary
                                      .withValues(alpha: 0.15),
                                  child: const Icon(
                                    Icons.campaign_outlined,
                                    color: AppColors.primary,
                                  ),
                                ),
                        ),
                      ),
                      title: Text(
                        a.title,
                        style: const TextStyle(
                          fontWeight: FontWeight.w600,
                          color: AppColors.textDark,
                        ),
                      ),
                      subtitle: Text(
                        [
                          formatEventDateTimeDisplay(a.publishedAt),
                          if (a.body.isNotEmpty)
                            a.body.length > 120
                                ? '${a.body.substring(0, 120)}…'
                                : a.body,
                        ].join('\n'),
                        style: const TextStyle(
                          fontSize: 13,
                          color: AppColors.textGrey,
                        ),
                      ),
                      isThreeLine: true,
                      trailing: SizedBox(
                        width: 88,
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            IconButton(
                              icon: const Icon(Icons.edit_outlined, size: 22),
                              onPressed: () async {
                                final saved = await openAdminEventForm(
                                  context,
                                  existing: _eventDraftFromAnnouncement(a),
                                );
                                if (saved) {
                                  await deleteTourismAnnouncementFromFirestore(
                                    a.id,
                                  );
                                }
                                await _load();
                                widget.onChanged();
                              },
                            ),
                            IconButton(
                              icon: Icon(
                                Icons.delete_outline,
                                size: 22,
                                color: Colors.red.shade400,
                              ),
                              onPressed: () {
                                _confirmAnnouncementDelete(
                                    context, a.title, () async {
                                  await deleteTourismAnnouncementFromFirestore(
                                      a.id);
                                  await _load();
                                  widget.onChanged();
                                });
                              },
                            ),
                          ],
                        ),
                      ),
                    ),
                        ),
                      ],
                    ),
                  );
                case TourismNewsFeedEvent(:final event):
                  final e = event;
                  return Card(
                    margin: const EdgeInsets.only(bottom: 10),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: ListTile(
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 8,
                      ),
                      leading: ClipRRect(
                        borderRadius: BorderRadius.circular(8),
                        child: SizedBox(
                          width: 56,
                          height: 56,
                          child: e.imagePath.isNotEmpty
                              ? buildMunicipalityImage(
                                  e.imagePath,
                                  fallback: Container(
                                    color: AppColors.primary
                                        .withValues(alpha: 0.15),
                                    child: const Icon(
                                      Icons.event,
                                      color: AppColors.primary,
                                    ),
                                  ),
                                )
                              : Container(
                                  color: AppColors.primary
                                      .withValues(alpha: 0.15),
                                  child: const Icon(
                                    Icons.event,
                                    color: AppColors.primary,
                                  ),
                                ),
                        ),
                      ),
                      title: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                            child: Text(
                              e.title,
                              style: const TextStyle(
                                fontWeight: FontWeight.w600,
                                color: AppColors.textDark,
                              ),
                            ),
                          ),
                          Container(
                            margin: const EdgeInsets.only(left: 8),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color:
                                  AppColors.primary.withValues(alpha: 0.12),
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Text(
                              'Event',
                              style: TextStyle(
                                fontSize: 10,
                                fontWeight: FontWeight.w700,
                                color: AppColors.primary,
                              ),
                            ),
                          ),
                        ],
                      ),
                      subtitle: Text(
                        [
                          e.eventType,
                          formatEventScheduleSubtitle(e),
                          if (formatEventListLocationLine(e).isNotEmpty)
                            formatEventListLocationLine(e),
                          e.venue,
                          if (e.description.isNotEmpty)
                            e.description.length > 100
                                ? '${e.description.substring(0, 100)}…'
                                : e.description,
                        ].join('\n'),
                        style: const TextStyle(
                          fontSize: 13,
                          color: AppColors.textGrey,
                        ),
                      ),
                      isThreeLine: true,
                      trailing: SizedBox(
                        width: 88,
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            IconButton(
                              icon: const Icon(Icons.edit_outlined, size: 22),
                              onPressed: () async {
                                await openAdminEventForm(context, existing: e);
                                await _load();
                                widget.onChanged();
                              },
                            ),
                            IconButton(
                              icon: Icon(
                                Icons.delete_outline,
                                size: 22,
                                color: Colors.red.shade400,
                              ),
                              onPressed: () {
                                _confirmEventDelete(context, e.title, () async {
                                  await deleteTourismEventFromFirestore(e.id);
                                  await _load();
                                  widget.onChanged();
                                });
                              },
                            ),
                          ],
                        ),
                      ),
                    ),
                  );
              }
            },
          ),
            ),
          ],
        ),
        Positioned(
          right: 16,
          bottom: 16,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              FloatingActionButton(
                heroTag: 'announcementsFab',
                backgroundColor: AppColors.primary,
                tooltip: 'New post',
                onPressed: () async {
                  await openAdminEventForm(context);
                  await _load();
                  widget.onChanged();
                },
                child: const Icon(Icons.add, color: Colors.white),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
