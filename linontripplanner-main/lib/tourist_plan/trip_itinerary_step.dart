import 'package:flutter/material.dart';

import '../data.dart';
import '../spot_detail_screen.dart';
import '../trip_plan_route_map_page.dart';
import '../trip_route_fare_service.dart';
import '../widgets/municipality_image.dart';
import 'day_timeline_schedule.dart';
import 'nearby_stays_section.dart';
import 'tourist_travel_estimates.dart';
import 'trip_wizard_controller.dart';

/// Step 2 - day-by-day itinerary builder.
class TripItineraryStep extends StatelessWidget {
  final TripWizardController wizard;
  final Color accent;

  const TripItineraryStep({
    super.key,
    required this.wizard,
    required this.accent,
  });

  @override
  Widget build(BuildContext context) {
    final byDay = wizard.spotsByDay;
    return CustomScrollView(
      slivers: [
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
          sliver: SliverToBoxAdapter(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${wizard.tripDays} day${wizard.tripDays == 1 ? '' : 's'}'
                  '${wizard.arrivalDate != null && wizard.departureDate != null ? ' - ${_fmtDate(wizard.arrivalDate!)} - ${_fmtDate(wizard.departureDate!)}' : ''}',
                  style: TextStyle(
                    fontWeight: FontWeight.w800,
                    fontSize: 14,
                    color: accent,
                  ),
                ),
                if (wizard.municipalitiesOnRoute.length >= 2) ...[
                  const SizedBox(height: 4),
                  Text(
                    wizard.municipalitiesOnRoute
                        .map((m) => m.shortName.isNotEmpty ? m.shortName : m.name)
                        .join(' → '),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 12.5, height: 1.3),
                  ),
                  if (wizard.routeDistanceKm != null)
                    Text(
                      '${wizard.routeDistanceKm!.toStringAsFixed(1)} km'
                      '${wizard.routeDrivingMinutes != null ? ' · ${formatHoursMinutes(wizard.routeDrivingMinutes!)}' : ''}',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: AppColors.textGrey.withValues(alpha: 0.95),
                      ),
                    ),
                ],
                if (wizard.routeSpotPool.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Builder(
                    builder: (context) {
                      final total = wizard.routeSpotPool.length;
                      final left = wizard.unvisitedSpotCount;
                      return Text(
                        '${total - left}/$total planned',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: AppColors.textGrey.withValues(alpha: 0.95),
                        ),
                      );
                    },
                  ),
                ],
                if (wizard.algorithmInsight != null) ...[
                  const SizedBox(height: 6),
                  Text(
                    wizard.algorithmInsight!,
                    style: TextStyle(
                      fontSize: 12.5,
                      height: 1.35,
                      fontWeight: FontWeight.w600,
                      color: AppColors.textGrey.withValues(alpha: 0.95),
                    ),
                  ),
                ],
                if (wizard.dayCapacityWarning != null) ...[
                  const SizedBox(height: 6),
                  Text(
                    wizard.dayCapacityWarning!,
                    style: TextStyle(
                      fontSize: 12,
                      height: 1.3,
                      fontWeight: FontWeight.w600,
                      color: Colors.orange.shade900,
                    ),
                  ),
                ],
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    OutlinedButton.icon(
                      onPressed: wizard.loadingDayPlan
                          ? null
                          : () async {
                              await wizard.suggestRouteDayPlan();
                              if (context.mounted) {
                                final n = wizard.assignedSpotNames.length;
                                final stays = wizard.chosenStayByDay.length;
                                ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(
                                    content: Text(
                                      n == 0
                                          ? 'No spots to suggest.'
                                          : stays == 0
                                              ? 'Suggested $n most-visited spots along your route.'
                                              : 'Suggested $n spots. Closest stays kept where you had not chosen yet.',
                                    ),
                                    backgroundColor: accent,
                                  ),
                                );
                              }
                            },
                      icon: const Icon(Icons.auto_awesome, size: 18),
                      label: const Text('Suggest most visited'),
                    ),
                    TextButton(
                      onPressed: wizard.loadingDayPlan
                          ? null
                          : () => wizard.clearAllDayAssignments(),
                      child: const Text('Clear all'),
                    ),
                  ],
                ),
                if (wizard.loadingDayPlan)
                  const Padding(
                    padding: EdgeInsets.only(top: 8),
                    child: LinearProgressIndicator(),
                  ),
                const SizedBox(height: 4),
              ],
            ),
          ),
        ),
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 0),
          sliver: SliverList(
            delegate: SliverChildBuilderDelegate((context, d) {
              return Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: _DaySection(
                  dayIndex: d,
                  wizard: wizard,
                  accent: accent,
                  spots: byDay[d],
                ),
              );
            }, childCount: byDay.length),
          ),
        ),
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 20),
          sliver: SliverToBoxAdapter(
            child: _TripSummaryCard(wizard: wizard, accent: accent),
          ),
        ),
      ],
    );
  }
}

class _DaySection extends StatelessWidget {
  final int dayIndex;
  final TripWizardController wizard;
  final Color accent;
  final List<TouristSpot> spots;

  const _DaySection({
    required this.dayIndex,
    required this.wizard,
    required this.accent,
    required this.spots,
  });

  @override
  Widget build(BuildContext context) {
    final dateLabel = wizard.arrivalDate == null
        ? 'Day ${dayIndex + 1}'
        : 'Day ${dayIndex + 1} - ${_fmtDate(wizard.arrivalDate!.add(Duration(days: dayIndex)))}';
    final route = wizard.dayRouteEstimate(dayIndex);
    final starts = wizard.suggestedStartMinutesForDay(dayIndex);
    final timeline = wizard.dayTimeline(dayIndex);

    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Colors.black.withValues(alpha: 0.06)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 8, 6),
            child: Row(
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: accent.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    'Day ${dayIndex + 1}',
                    style: TextStyle(
                      fontWeight: FontWeight.w800,
                      color: accent,
                      fontSize: 12.5,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    dateLabel.replaceFirst(RegExp(r'^Day \d+ - '), ''),
                    style: const TextStyle(
                      fontWeight: FontWeight.w700,
                      fontSize: 13.5,
                      color: AppColors.textDark,
                    ),
                  ),
                ),
                TextButton(
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    foregroundColor: accent,
                  ),
                  onPressed: () => _pickDayStart(context),
                  child: Text(
                    _dayClockLabel(),
                    style: const TextStyle(fontWeight: FontWeight.w800),
                  ),
                ),
              ],
            ),
          ),
          if (wizard.dayStartLabel(dayIndex).isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 6),
              child: Text(
                'From ${wizard.dayStartLabel(dayIndex)}',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: AppColors.textGrey.withValues(alpha: 0.95),
                ),
              ),
            ),
          if (spots.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 6),
              child: Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  _chip('${spots.length} spot${spots.length == 1 ? '' : 's'}'),
                  if (wizard.loadingRoadTravel)
                    _chip('Routing…')
                  else if (route.totalDistanceKm > 0)
                    _chip('${route.totalDistanceKm.toStringAsFixed(1)} km'),
                  if (!wizard.loadingRoadTravel && route.totalTravelMinutes > 0)
                    _chip(formatHoursMinutes(route.totalTravelMinutes)),
                  _chip(formatFarePhp(wizard.dayEstimatedExpensePhp(dayIndex))),
                ],
              ),
            ),
          if (wizard.roadTravelError != null && spots.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 6),
              child: Text(
                wizard.roadTravelError!,
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                  color: Colors.red.shade700,
                ),
              ),
            ),
          if (_dayRunsLate())
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 6),
              child: Text(
                'This day runs past 6:00 PM. Start earlier or move a stop to the next day.',
                style: TextStyle(
                  fontSize: 12,
                  height: 1.3,
                  fontWeight: FontWeight.w600,
                  color: Colors.orange.shade900,
                ),
              ),
            )
          else if (spots.length >= TripWizardController.absoluteMaxSpotsPerDay)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 6),
              child: Text(
                'Day full (max ${TripWizardController.absoluteMaxSpotsPerDay}).',
                style: TextStyle(
                  fontSize: 12,
                  color: AppColors.textGrey.withValues(alpha: 0.95),
                ),
              ),
            ),
          if (spots.isEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
              child: _EmptyDay(
                accent: accent,
                onAdd: () => _openAddSpotSheet(context),
                nearest: wizard.nearestUnvisitedForDay(dayIndex),
                onAddNearest: () => _addNearest(context),
              ),
            )
          else ...[
            ReorderableListView.builder(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              buildDefaultDragHandles: false,
              itemCount: spots.length,
              onReorder: (oldIndex, newIndex) {
                wizard.moveSpotWithinDay(dayIndex, oldIndex, newIndex);
              },
              itemBuilder: (context, i) {
                final spot = spots[i];
                DayTimelineBlock? visitBlock;
                var visitOrdinal = -1;
                for (final b in timeline) {
                  if (b.kind != DayTimelineKind.visit) continue;
                  visitOrdinal++;
                  if (visitOrdinal == i) {
                    visitBlock = b;
                    break;
                  }
                }
                    final fromPrev = i > 0 && i - 1 < route.legs.length
                        ? route.legs[i - 1]
                        : null;
                return Column(
                  key: ValueKey('day$dayIndex-${spot.name}'),
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (fromPrev != null)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(12, 0, 12, 4),
                        child: Text(
                          '${fromPrev.distanceLabel} · ${fromPrev.timeLabel}'
                          ' · ${transportModeLabel(wizard.transportMode)}',
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w700,
                            color: accent.withValues(alpha: 0.9),
                          ),
                        ),
                      ),
                    _ItinerarySpotCard(
                      index: i,
                      dayIndex: dayIndex,
                      spot: spot,
                      accent: accent,
                      wizard: wizard,
                      startMinutes: starts.length > i ? starts[i] : null,
                      endMinutes: visitBlock?.endMinutes,
                      fromPrev: fromPrev,
                      onReorderHandle: (ctx) => ReorderableDragStartListener(
                        index: i,
                        child: const Padding(
                          padding: EdgeInsets.all(8),
                          child: Icon(Icons.drag_handle, color: AppColors.textGrey),
                        ),
                      ),
                    ),
                  ],
                );
              },
            ),
            NearbyStaysSection(
              lastSpot: spots.last,
              accent: accent,
              wizard: wizard,
              dayIndex: dayIndex,
              arriveMinutes: () {
                int? arrive;
                for (final block in timeline) {
                  if (block.kind == DayTimelineKind.visit) {
                    arrive = block.startMinutes;
                  }
                }
                return arrive;
              }(),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 2, 12, 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (spots.length <
                      TripWizardController.absoluteMaxSpotsPerDay) ...[
                    _AddNearestButton(
                      accent: accent,
                      nearest: wizard.nearestUnvisitedForDay(dayIndex),
                      km: _nearestKm(),
                      onPressed: () => _addNearest(context),
                    ),
                    const SizedBox(height: 6),
                  ],
                  OutlinedButton.icon(
                    onPressed: () => _openAddSpotSheet(context),
                    icon: Icon(Icons.add, color: accent, size: 18),
                    label: Text(
                      'Add spot',
                      style: TextStyle(
                        fontWeight: FontWeight.w700,
                        color: accent,
                      ),
                    ),
                    style: OutlinedButton.styleFrom(
                      side: BorderSide(color: accent.withValues(alpha: 0.45)),
                      padding: const EdgeInsets.symmetric(vertical: 10),
                    ),
                  ),
                  TextButton(
                    onPressed: () => wizard.endDayAt(dayIndex, spots.last),
                    child: Text(
                      'End day here',
                      style: TextStyle(
                        fontWeight: FontWeight.w700,
                        color: accent,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _chip(String label) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
    decoration: BoxDecoration(
      color: AppColors.insetSurface,
      borderRadius: BorderRadius.circular(8),
      border: Border.all(color: Colors.black.withValues(alpha: 0.05)),
    ),
    child: Text(
      label,
      style: const TextStyle(
        fontSize: 11.5,
        fontWeight: FontWeight.w700,
        color: AppColors.textDark,
      ),
    ),
  );

  String _dayClockLabel() {
    final start = wizard.dayStartMinutesFor(dayIndex);
    final end = _dayEndMinutes();
    if (end == null) return _fmtClock(start);
    return '${_fmtClock(start)} – ${_fmtClock(end)}';
  }

  int? _dayEndMinutes() {
    if (spots.isEmpty || startsSafe.length != spots.length) return null;
    return startsSafe.last + estimatedStayMinutes(spots.last);
  }

  List<int> get startsSafe => wizard.suggestedStartMinutesForDay(dayIndex);

  bool _dayRunsLate() {
    final end = _dayEndMinutes();
    return end != null && end > TripWizardController.dayEndMinutes;
  }

  Future<void> _pickDayStart(BuildContext context) async {
    final current = wizard.dayStartMinutesFor(dayIndex);
    final picked = await showTimePicker(
      context: context,
      initialTime: TimeOfDay(hour: current ~/ 60, minute: current % 60),
    );
    if (picked == null) return;
    wizard.setDayStartMinutes(dayIndex, picked.hour * 60 + picked.minute);
  }

  double? _nearestKm() {
    final next = wizard.nearestUnvisitedForDay(dayIndex);
    return next == null ? null : wizard.kmFromDayPosition(dayIndex, next);
  }

  void _addNearest(BuildContext context) {
    final err = wizard.addNearestSpotToDay(dayIndex);
    if (err != null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(err), backgroundColor: Colors.redAccent),
      );
    }
  }

  Future<void> _openAddSpotSheet(BuildContext context) async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      backgroundColor: AppColors.planPageBg,
      builder: (ctx) =>
          _AddSpotSheet(wizard: wizard, dayIndex: dayIndex, accent: accent),
    );
  }
}

/// "Add nearest spot" — one Nearest Neighbor step from the day's current
/// location.
class _AddNearestButton extends StatelessWidget {
  final Color accent;
  final TouristSpot? nearest;
  final double? km;
  final VoidCallback onPressed;

  const _AddNearestButton({
    required this.accent,
    required this.nearest,
    required this.km,
    required this.onPressed,
  });

  @override
  Widget build(BuildContext context) {
    final next = nearest;
    return FilledButton.icon(
      style: FilledButton.styleFrom(
        backgroundColor: accent,
        padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 12),
      ),
      onPressed: next == null ? null : onPressed,
      icon: const Icon(Icons.near_me, size: 18),
      label: Text(
        next == null
            ? 'No unvisited spots nearby'
            : 'Add nearest: ${next.name}'
                  '${km == null ? '' : ' (~${km!.toStringAsFixed(1)} km)'}',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(fontWeight: FontWeight.w800),
      ),
    );
  }
}

class _EmptyDay extends StatelessWidget {
  final Color accent;
  final VoidCallback onAdd;
  final TouristSpot? nearest;
  final VoidCallback onAddNearest;

  const _EmptyDay({
    required this.accent,
    required this.onAdd,
    required this.nearest,
    required this.onAddNearest,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 12),
      decoration: BoxDecoration(
        color: AppColors.insetSurface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: accent.withValues(alpha: 0.18)),
      ),
      child: Wrap(
        alignment: WrapAlignment.center,
        spacing: 8,
        runSpacing: 8,
        children: [
          FilledButton.icon(
            style: FilledButton.styleFrom(
              backgroundColor: accent,
              visualDensity: VisualDensity.compact,
            ),
            onPressed: nearest == null ? null : onAddNearest,
            icon: const Icon(Icons.near_me, size: 18),
            label: const Text('Add nearest'),
          ),
          OutlinedButton.icon(
            style: OutlinedButton.styleFrom(
              foregroundColor: accent,
              visualDensity: VisualDensity.compact,
            ),
            onPressed: onAdd,
            icon: const Icon(Icons.add, size: 18),
            label: const Text('Add spot'),
          ),
        ],
      ),
    );
  }
}

class _ItinerarySpotCard extends StatelessWidget {
  final int index;
  final int dayIndex;
  final TouristSpot spot;
  final Color accent;
  final TripWizardController wizard;
  final int? startMinutes;
  final int? endMinutes;
  final TouristLegEstimate? fromPrev;
  final Widget Function(BuildContext) onReorderHandle;

  const _ItinerarySpotCard({
    required this.index,
    required this.dayIndex,
    required this.spot,
    required this.accent,
    required this.wizard,
    required this.startMinutes,
    this.endMinutes,
    required this.fromPrev,
    required this.onReorderHandle,
  });

  @override
  Widget build(BuildContext context) {
    final stayMins = startMinutes != null && endMinutes != null
        ? (endMinutes! - startMinutes!).clamp(0, 24 * 60)
        : estimatedStayMinutes(spot);
    return Column(
      children: [
        Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: () {
              Navigator.of(context).push(
                MaterialPageRoute(builder: (_) => SpotDetailScreen(spot: spot)),
              );
            },
            child: Padding(
              padding: const EdgeInsets.fromLTRB(8, 8, 8, 10),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    width: 36,
                    child: Column(
                      children: [
                        Container(
                          width: 2,
                          height: 10,
                          color: accent.withValues(alpha: 0.35),
                        ),
                        Container(
                          width: 14,
                          height: 14,
                          decoration: BoxDecoration(
                            color: accent,
                            shape: BoxShape.circle,
                            border: Border.all(color: Colors.white, width: 2),
                          ),
                        ),
                        Container(
                          width: 2,
                          height: 42,
                          color: accent.withValues(alpha: 0.35),
                        ),
                      ],
                    ),
                  ),
                  onReorderHandle(context),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(10),
                    child: SizedBox(
                      width: 56,
                      height: 56,
                      child: buildTouristSpotProfileImage(
                        spot,
                        fallback: Container(
                          color: accent.withValues(alpha: 0.15),
                          alignment: Alignment.center,
                          child: Icon(Icons.place, color: accent),
                        ),
                        memCacheWidth: 112,
                        memCacheHeight: 112,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            if (startMinutes != null)
                              GestureDetector(
                                onTap: () => _editTime(context),
                                child: Container(
                                  margin: const EdgeInsets.only(right: 8),
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 8,
                                    vertical: 3,
                                  ),
                                  decoration: BoxDecoration(
                                    color: accent.withValues(alpha: 0.12),
                                    borderRadius: BorderRadius.circular(8),
                                  ),
                                  child: Text(
                                    _fmtClock(startMinutes!),
                                    style: TextStyle(
                                      fontWeight: FontWeight.w900,
                                      fontSize: 12,
                                      color: accent,
                                    ),
                                  ),
                                ),
                              ),
                            Expanded(
                              child: Text(
                                spot.name,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontWeight: FontWeight.w800,
                                  fontSize: 14.5,
                                  color: AppColors.textDark,
                                ),
                              ),
                            ),
                          ],
                        ),
                        if (spot.location.trim().isNotEmpty) ...[
                          const SizedBox(height: 2),
                          Text(
                            spot.location,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 12.5,
                              color: AppColors.textGrey,
                            ),
                          ),
                        ],
                        if (startMinutes != null) ...[
                          const SizedBox(height: 4),
                          Text(
                            endMinutes != null
                                ? 'Arrive ${_fmtClock(startMinutes!)} · Stay ${formatHoursMinutes(stayMins)} · Depart ${_fmtClock(endMinutes!)}'
                                : 'Arrive ${_fmtClock(startMinutes!)} · Stay ~${formatHoursMinutes(stayMins)}',
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w700,
                              color: accent.withValues(alpha: 0.95),
                            ),
                          ),
                        ],
                        const SizedBox(height: 4),
                        Wrap(
                          spacing: 8,
                          runSpacing: 4,
                          children: [
                            _meta(
                              Icons.star_rounded,
                              spot.rating.toStringAsFixed(1),
                            ),
                            _meta(
                              Icons.schedule,
                              '~${formatHoursMinutes(stayMins)}',
                            ),
                            if (spot.visitors > 0)
                              _meta(
                                Icons.groups_rounded,
                                '${spot.visitors} visits',
                              ),
                            if (fromPrev != null)
                              _meta(Icons.straighten, fromPrev!.distanceLabel),
                            _meta(
                              Icons.directions_transit_filled_outlined,
                              transportModeLabel(wizard.transportMode),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  PopupMenuButton<String>(
                    tooltip: 'Options',
                    onSelected: (v) => _onMenu(context, v),
                    itemBuilder: (_) => [
                      const PopupMenuItem(
                        value: 'last',
                        child: Text('Make last spot (end day here)'),
                      ),
                      const PopupMenuItem(
                        value: 'move',
                        child: Text('Move to another day'),
                      ),
                      const PopupMenuItem(
                        value: 'edit',
                        child: Text('View / edit details'),
                      ),
                      const PopupMenuItem(
                        value: 'remove',
                        child: Text('Remove'),
                      ),
                    ],
                    icon: const Icon(Icons.more_vert, size: 20),
                  ),
                ],
              ),
            ),
          ),
        ),
        const Divider(height: 1, indent: 56),
      ],
    );
  }

  Widget _meta(IconData icon, String text) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Icon(icon, size: 13, color: AppColors.textGrey),
      const SizedBox(width: 3),
      Text(
        text,
        style: const TextStyle(
          fontSize: 11.5,
          fontWeight: FontWeight.w600,
          color: AppColors.textGrey,
        ),
      ),
    ],
  );

  Future<void> _editTime(BuildContext context) async {
    final base = startMinutes ?? wizard.dayStartMinutesFor(dayIndex);
    final picked = await showTimePicker(
      context: context,
      initialTime: TimeOfDay(hour: base ~/ 60, minute: base % 60),
    );
    if (picked == null) return;
    wizard.setSpotStartOverride(
      dayIndex,
      spot,
      picked.hour * 60 + picked.minute,
    );
  }

  Future<void> _onMenu(BuildContext context, String value) async {
    switch (value) {
      case 'last':
        wizard.endDayAt(dayIndex, spot);
      case 'move':
        await _moveDay(context);
      case 'edit':
        if (!context.mounted) return;
        await Navigator.of(
          context,
        ).push(MaterialPageRoute(builder: (_) => SpotDetailScreen(spot: spot)));
      case 'remove':
        final ok = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('Remove spot?'),
            content: Text(spot.name),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Cancel'),
              ),
              FilledButton(
                style: FilledButton.styleFrom(backgroundColor: accent),
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('Remove'),
              ),
            ],
          ),
        );
        if (ok == true) {
          wizard.removeSpotFromDay(spot, dayIndex);
        }
    }
  }

  Future<void> _moveDay(BuildContext context) async {
    final days = wizard.tripDays;
    final picked = await showModalBottomSheet<int>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  'Move to day',
                  style: TextStyle(fontWeight: FontWeight.w800, fontSize: 17),
                ),
              ),
            ),
            for (var d = 0; d < days; d++)
              ListTile(
                enabled: d != dayIndex,
                title: Text('Day ${d + 1}'),
                trailing: d == dayIndex
                    ? const Text(
                        'Current',
                        style: TextStyle(color: AppColors.textGrey),
                      )
                    : Icon(Icons.arrow_forward, color: accent),
                onTap: d == dayIndex ? null : () => Navigator.pop(ctx, d),
              ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
    if (picked == null) return;
    final err = wizard.moveSpotToDay(spot, picked);
    if (err != null && context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(err), backgroundColor: Colors.redAccent),
      );
    }
  }
}

class _AddSpotSheet extends StatefulWidget {
  final TripWizardController wizard;
  final int dayIndex;
  final Color accent;

  const _AddSpotSheet({
    required this.wizard,
    required this.dayIndex,
    required this.accent,
  });

  @override
  State<_AddSpotSheet> createState() => _AddSpotSheetState();
}

class _AddSpotSheetState extends State<_AddSpotSheet> {
  final _search = TextEditingController();
  final _selected = <String>{};

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  /// Along-route spots not yet on the itinerary (primary add list).
  List<RouteSpotSuggestion> get _alongRoute {
    final q = _search.text.trim().toLowerCase();
    var list = widget.wizard.unassignedAlongRouteSuggestions;
    if (q.isNotEmpty) {
      list = [
        for (final r in list)
          if (r.spot.name.toLowerCase().contains(q) ||
              r.spot.location.toLowerCase().contains(q) ||
              (r.municipality?.name.toLowerCase().contains(q) ?? false))
            r,
      ];
    }
    return list;
  }

  void _openMap() {
    final s = widget.wizard.start;
    final e = widget.wizard.end;
    if (s == null || e == null) return;
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => TripPlanRouteMapPage(
          start: s,
          end: e,
          spots: [
            for (final day in widget.wizard.spotsByDay) ...day,
          ],
          spotDays: widget.wizard.spotsByDay,
          discoverableSpots: [
            for (final r in widget.wizard.routeSuggestions) r.spot,
          ],
          distanceFromRouteKm: {
            for (final r in widget.wizard.routeSuggestions)
              r.spot.name: r.distanceFromRouteKm,
          },
          onAddDiscoverableSpot: (spot) {
            widget.wizard.addSpotsInRouteOrder(
              [spot],
              preferredDay: widget.dayIndex,
            );
          },
          lockedDayIndexes: widget.wizard.orderLockedDays,
          lockedEndSpotNames: widget.wizard.lockedEndSpotNames,
          onOrderSaved: widget.wizard.applyRoadVisitOrder,
          transportMode: widget.wizard.transportMode,
          direction: widget.wizard.selectedRouteDirection,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final list = _alongRoute;
    final h = MediaQuery.sizeOf(context).height * 0.72;
    return SizedBox(
      height: h,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        'Spots along your route · Day ${widget.dayIndex + 1}',
                        style: const TextStyle(
                          fontWeight: FontWeight.w800,
                          fontSize: 16,
                        ),
                      ),
                    ),
                    IconButton(
                      tooltip: 'View on map',
                      onPressed: _openMap,
                      icon: Icon(Icons.map_outlined, color: widget.accent),
                    ),
                  ],
                ),
                Text(
                  'Within ~${TripWizardController.maxDistanceFromRouteKm.toStringAsFixed(0)} km of the road',
                  style: TextStyle(
                    fontSize: 12,
                    color: AppColors.textGrey.withValues(alpha: 0.95),
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: _search,
                  onChanged: (_) => setState(() {}),
                  decoration: InputDecoration(
                    hintText: 'Search spots along route...',
                    prefixIcon: const Icon(Icons.search),
                    filled: true,
                    fillColor: Colors.white,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                    isDense: true,
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child: list.isEmpty
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Text(
                        widget.wizard.routeSuggestions.isEmpty
                            ? 'No tourist spots found along this road route yet.'
                            : 'No more unused spots along this route.',
                        textAlign: TextAlign.center,
                      ),
                    ),
                  )
                : ListView.builder(
                    padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
                    itemCount: list.length,
                    itemBuilder: (context, i) {
                      final row = list[i];
                      final s = row.spot;
                      final checked = _selected.contains(s.name);
                      final muni = row.municipality?.name ?? s.location;
                      return Material(
                        color: checked
                            ? widget.accent.withValues(alpha: 0.08)
                            : Colors.transparent,
                        child: InkWell(
                          onTap: () {
                            setState(() {
                              if (checked) {
                                _selected.remove(s.name);
                              } else {
                                _selected.add(s.name);
                              }
                            });
                          },
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 4,
                              vertical: 6,
                            ),
                            child: Row(
                              children: [
                                Checkbox(
                                  value: checked,
                                  activeColor: widget.accent,
                                  onChanged: (v) {
                                    setState(() {
                                      if (v == true) {
                                        _selected.add(s.name);
                                      } else {
                                        _selected.remove(s.name);
                                      }
                                    });
                                  },
                                ),
                                ClipRRect(
                                  borderRadius: BorderRadius.circular(8),
                                  child: SizedBox(
                                    width: 48,
                                    height: 48,
                                    child: buildTouristSpotProfileImage(
                                      s,
                                      fallback: Container(
                                        color: widget.accent
                                            .withValues(alpha: 0.12),
                                        child: Icon(
                                          Icons.place,
                                          color: widget.accent,
                                        ),
                                      ),
                                      memCacheWidth: 96,
                                      memCacheHeight: 96,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        s.displayName,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(
                                          fontWeight: FontWeight.w700,
                                        ),
                                      ),
                                      Text(
                                        '$muni · ★ ${s.rating.toStringAsFixed(1)} · '
                                        '~${row.distanceFromRouteKm.toStringAsFixed(1)} km from route',
                                        maxLines: 2,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(
                                          fontSize: 12,
                                          color: AppColors.textGrey,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                TextButton(
                                  onPressed: () {
                                    final n =
                                        widget.wizard.addSpotsInRouteOrder(
                                      [s],
                                      preferredDay: widget.dayIndex,
                                    );
                                    if (!context.mounted) return;
                                    if (n == 0) {
                                      ScaffoldMessenger.of(context)
                                          .showSnackBar(
                                        const SnackBar(
                                          content: Text(
                                            'Already on itinerary or day is full.',
                                          ),
                                          backgroundColor: Colors.redAccent,
                                        ),
                                      );
                                    }
                                    setState(() {});
                                  },
                                  child: const Text('Add'),
                                ),
                              ],
                            ),
                          ),
                        ),
                      );
                    },
                  ),
          ),
          SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
              child: Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      onPressed: () => Navigator.pop(context),
                      child: const Text('Cancel'),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    flex: 2,
                    child: FilledButton(
                      style: FilledButton.styleFrom(
                        backgroundColor: widget.accent,
                      ),
                      onPressed: _selected.isEmpty
                          ? null
                          : () {
                              final spots = [
                                for (final r in list)
                                  if (_selected.contains(r.spot.name)) r.spot,
                              ];
                              widget.wizard.addSpotsInRouteOrder(
                                spots,
                                preferredDay: widget.dayIndex,
                              );
                              Navigator.pop(context);
                            },
                      child: Text(
                        _selected.isEmpty
                            ? 'Add to Day ${widget.dayIndex + 1}'
                            : 'Add ${_selected.length} to Day ${widget.dayIndex + 1}',
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _TripSummaryCard extends StatelessWidget {
  final TripWizardController wizard;
  final Color accent;

  const _TripSummaryCard({required this.wizard, required this.accent});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: accent.withValues(alpha: 0.22)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Summary',
            style: TextStyle(
              fontWeight: FontWeight.w800,
              fontSize: 15,
              color: accent,
            ),
          ),
          const SizedBox(height: 8),
          _row('Days', '${wizard.tripDays}'),
          _row('Spots', '${wizard.assignedSpotCount}'),
          _row(
            'Distance',
            wizard.totalAssignedDistanceKm > 0
                ? '~${wizard.totalAssignedDistanceKm.toStringAsFixed(1)} km'
                : '-',
          ),
          _row(
            'Travel',
            wizard.totalAssignedTravelMinutes > 0
                ? formatHoursMinutes(wizard.totalAssignedTravelMinutes)
                : '-',
          ),
          _row('Transport', formatFarePhp(wizard.totalAssignedTransportPhp)),
          _row('Entrances', formatFarePhp(wizard.entranceFeesTotal)),
          _row('Food', formatFarePhp(wizard.foodEstimatePhp)),
          if (wizard.needsAccommodation)
            _row('Accommodation', formatFarePhp(wizard.accommodationEstimatePhp)),
          const Divider(height: 16),
          _row(
            'Estimated cost',
            formatFarePhp(wizard.estimatedTotalPhp),
            bold: true,
          ),
          _row('Budget', formatFarePhp(wizard.budgetPhp.round())),
          _row(
            wizard.overBudget ? 'Over budget' : 'Within budget',
            wizard.overBudget
                ? formatFarePhp(wizard.estimatedTotalPhp - wizard.budgetPhp.round())
                : formatFarePhp(wizard.budgetPhp.round() - wizard.estimatedTotalPhp),
          ),
        ],
      ),
    );
  }

  Widget _row(String label, String value, {bool bold = false}) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(
        children: [
          Expanded(
            child: Text(
              label,
              style: TextStyle(
                fontSize: 13.5,
                fontWeight: bold ? FontWeight.w800 : FontWeight.w500,
                color: AppColors.textDark,
              ),
            ),
          ),
          Text(
            value,
            style: TextStyle(
              fontSize: 13.5,
              fontWeight: bold ? FontWeight.w900 : FontWeight.w700,
              color: bold ? accent : AppColors.textDark,
            ),
          ),
        ],
      ),
    );
  }
}

String _fmtDate(DateTime d) {
  const m = [
    'Jan',
    'Feb',
    'Mar',
    'Apr',
    'May',
    'Jun',
    'Jul',
    'Aug',
    'Sep',
    'Oct',
    'Nov',
    'Dec',
  ];
  return '${m[d.month - 1]} ${d.day}, ${d.year}';
}

String _fmtClock(int minutes) {
  final h24 = (minutes ~/ 60) % 24;
  final m = minutes % 60;
  final period = h24 >= 12 ? 'PM' : 'AM';
  final h12 = h24 == 0 ? 12 : (h24 > 12 ? h24 - 12 : h24);
  final mm = m.toString().padLeft(2, '0');
  return '$h12:$mm $period';
}
