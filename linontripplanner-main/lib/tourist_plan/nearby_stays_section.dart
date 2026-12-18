import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart' show LatLng;
import 'package:latlong2/latlong.dart' as ll;

import '../data.dart';
import '../road_route_service.dart';
import '../widgets/osm_map_tiles.dart';
import 'nearby_stay.dart';
import 'trip_wizard_controller.dart';

/// "Where to stay tonight?" shown only after a day's last tourist spot.
class NearbyStaysSection extends StatefulWidget {
  final TouristSpot lastSpot;
  final int? arriveMinutes;
  final Color accent;
  final TripWizardController wizard;
  final int dayIndex;

  const NearbyStaysSection({
    super.key,
    required this.lastSpot,
    required this.accent,
    required this.wizard,
    required this.dayIndex,
    this.arriveMinutes,
  });

  @override
  State<NearbyStaysSection> createState() => _NearbyStaysSectionState();
}

class _NearbyStaysSectionState extends State<NearbyStaysSection> {
  late Future<List<NearbyStay>> _future;

  static const int _previewLimit = 1;
  static const int _fullLimit = 6;

  @override
  void initState() {
    super.initState();
    _future = _load();
  }

  @override
  void didUpdateWidget(covariant NearbyStaysSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.lastSpot.name != widget.lastSpot.name) {
      _future = _load();
    }
  }

  Future<List<NearbyStay>> _load() {
    final day = widget.wizard.daySpotAssignments.length > widget.dayIndex
        ? widget.wizard.daySpotAssignments[widget.dayIndex]
        : const <TouristSpot>[];
    final exclude = <String>{
      for (final s in day)
        if (s.type != 'hotel') ...[s.name, s.displayName],
    };
    return NearbyStayFinder.instance.near(
      widget.lastSpot,
      limit: _fullLimit,
      excludeNames: exclude,
    );
  }

  @override
  Widget build(BuildContext context) {
    final wizard = widget.wizard;
    if (!wizard.showNearbyStays) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(12, 4, 12, 4),
        child: Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            onPressed: () => wizard.setShowNearbyStays(true),
            icon: Icon(Icons.hotel, size: 16, color: widget.accent),
            label: Text(
              'Show places to stay',
              style: TextStyle(
                fontWeight: FontWeight.w700,
                color: widget.accent,
              ),
            ),
          ),
        ),
      );
    }

    final late = (widget.arriveMinutes ?? 0) >= 16 * 60;
    final chosen = wizard.chosenStayByDay[widget.dayIndex];
    final suggested = wizard.suggestedStayByDay[widget.dayIndex];
    final pinned = chosen ?? suggested;
    return Container(
      margin: const EdgeInsets.fromLTRB(8, 8, 8, 4),
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 8),
      decoration: BoxDecoration(
        color: widget.accent.withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: widget.accent.withValues(alpha: 0.28)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  'Where to Stay Tonight?',
                  style: TextStyle(
                    fontWeight: FontWeight.w800,
                    fontSize: 15,
                    color: widget.accent,
                  ),
                ),
              ),
              TextButton(
                onPressed: () => wizard.setShowNearbyStays(false),
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  foregroundColor: AppColors.textGrey,
                ),
                child: const Text("Don't show"),
              ),
            ],
          ),
          Text(
            late
                ? 'Pick a place near ${widget.lastSpot.displayName}. You arrive later in the day.'
                : 'Pick a place near your last destination.',
            style: const TextStyle(
              fontSize: 12,
              color: AppColors.textGrey,
              height: 1.3,
            ),
          ),
          const SizedBox(height: 8),
          FutureBuilder<List<NearbyStay>>(
            future: _future,
            builder: (context, snap) {
              if (snap.connectionState != ConnectionState.done) {
                return const Padding(
                  padding: EdgeInsets.symmetric(vertical: 16),
                  child: Center(
                    child: SizedBox(
                      width: 22,
                      height: 22,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                  ),
                );
              }
              if (snap.hasError) {
                return const Text(
                  'Accommodations could not be loaded. Try again later.',
                  style: TextStyle(fontSize: 12.5, color: AppColors.textGrey),
                );
              }
              var stays = List<NearbyStay>.from(snap.data ?? const []);
              if (pinned != null && !stays.any((s) => s.id == pinned.id)) {
                stays = [pinned, ...stays];
              }
              if (stays.isEmpty) {
                return Text(
                  'No accommodations found near ${widget.lastSpot.displayName} yet.',
                  style: const TextStyle(
                    fontSize: 12.5,
                    color: AppColors.textGrey,
                    height: 1.3,
                  ),
                );
              }

              // Keep the user's pick (or suggested closest) at the top.
              if (pinned != null) {
                stays = [
                  pinned,
                  ...stays.where((s) => s.id != pinned.id),
                ];
              }

              final showAll = wizard.showAllNearbyStays;
              final visible = showAll
                  ? stays.take(_fullLimit).toList()
                  : stays.take(_previewLimit).toList();
              final fromOsm = visible.any((s) => s.source == 'openstreetmap');
              final canExpand = stays.length > _previewLimit;

              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (chosen != null && !showAll)
                    const Padding(
                      padding: EdgeInsets.only(bottom: 6),
                      child: Text(
                        'Your selected stay',
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w700,
                          color: AppColors.textDark,
                        ),
                      ),
                    )
                  else if (chosen == null && suggested != null && !showAll)
                    const Padding(
                      padding: EdgeInsets.only(bottom: 6),
                      child: Text(
                        'Closest to your last stop — tap Choose to keep it',
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w700,
                          color: AppColors.textDark,
                        ),
                      ),
                    ),
                  if (fromOsm)
                    const Padding(
                      padding: EdgeInsets.only(bottom: 6),
                      child: Text(
                        'Showing nearby lodging from OpenStreetMap. Rating and price unavailable unless listed.',
                        style: TextStyle(
                          fontSize: 11.5,
                          color: AppColors.textGrey,
                          height: 1.3,
                        ),
                      ),
                    ),
                  for (final stay in visible)
                    _StayCard(
                      stay: stay,
                      accent: widget.accent,
                      from: widget.lastSpot,
                      selected: chosen != null && stay.id == chosen.id,
                      overnightConfirmed: chosen != null &&
                          stay.id == chosen.id &&
                          wizard.overnightStartConfirmedFor(widget.dayIndex),
                      nextDayNumber: widget.dayIndex + 2,
                      onChoose: () =>
                          wizard.chooseStayForDay(widget.dayIndex, stay),
                      onClear: chosen != null && stay.id == chosen.id
                          ? () => wizard.clearChosenStayForDay(widget.dayIndex)
                          : null,
                      onConfirmOvernightStart: chosen != null &&
                              stay.id == chosen.id
                          ? (confirmed) => wizard.confirmOvernightAsNextDayStart(
                                widget.dayIndex,
                                confirmed: confirmed,
                              )
                          : null,
                    ),
                  if (canExpand)
                    Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton(
                        onPressed: () =>
                            wizard.setShowAllNearbyStays(!showAll),
                        child: Text(
                          showAll ? 'Show less' : 'Show more nearby',
                        ),
                      ),
                    ),
                ],
              );
            },
          ),
        ],
      ),
    );
  }
}

class _StayCard extends StatelessWidget {
  final NearbyStay stay;
  final Color accent;
  final TouristSpot from;
  final bool selected;
  final bool overnightConfirmed;
  final int nextDayNumber;
  final VoidCallback? onChoose;
  final VoidCallback? onClear;
  final ValueChanged<bool>? onConfirmOvernightStart;

  const _StayCard({
    required this.stay,
    required this.accent,
    required this.from,
    this.selected = false,
    this.overnightConfirmed = false,
    this.nextDayNumber = 2,
    this.onChoose,
    this.onClear,
    this.onConfirmOvernightStart,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: selected
              ? accent.withValues(alpha: 0.65)
              : Colors.black.withValues(alpha: 0.06),
          width: selected ? 1.5 : 1,
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.all(8),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(10),
              child: SizedBox(
                width: 72,
                height: 72,
                child: _image(),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          stay.name,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontWeight: FontWeight.w800,
                            fontSize: 13.5,
                            color: AppColors.textDark,
                          ),
                        ),
                      ),
                      if (selected)
                        Padding(
                          padding: const EdgeInsets.only(left: 4),
                          child: Icon(Icons.check_circle, size: 18, color: accent),
                        ),
                    ],
                  ),
                  const SizedBox(height: 2),
                  Text(
                    '${stay.typeLabel} · ${stay.distanceLabel}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: accent,
                    ),
                  ),
                  Text(
                    stay.location.isEmpty ? 'Address unavailable' : stay.location,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 12,
                      color: AppColors.textGrey,
                    ),
                  ),
                  if (stay.contact != null) ...[
                    const SizedBox(height: 2),
                    Text(
                      stay.contact!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 11.5,
                        color: AppColors.textGrey,
                      ),
                    ),
                  ],
                  const SizedBox(height: 2),
                  Text(
                    '${stay.rating == null ? 'Rating unavailable' : '★ ${stay.rating!.toStringAsFixed(1)}'}'
                    ' · ${stay.pricePerNightPhp == null ? 'Price unavailable' : '₱${stay.pricePerNightPhp}/night'}',
                    style: const TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                      color: AppColors.textDark,
                    ),
                  ),
                  Wrap(
                    children: [
                      if (selected)
                        TextButton(
                          onPressed: onClear,
                          child: const Text('Remove'),
                        )
                      else
                        TextButton(
                          onPressed: onChoose,
                          child: const Text('Choose'),
                        ),
                      if (selected && onConfirmOvernightStart != null)
                        TextButton(
                          onPressed: () => onConfirmOvernightStart!(
                            !overnightConfirmed,
                          ),
                          child: Text(
                            overnightConfirmed
                                ? 'Starting Day $nextDayNumber here ✓'
                                : 'Start Day $nextDayNumber from here',
                          ),
                        ),
                      TextButton(
                        onPressed: () => _details(context),
                        child: const Text('View details'),
                      ),
                      TextButton(
                        onPressed: stay.mapLatitude == null ||
                                stay.mapLongitude == null ||
                                from.latitude == null ||
                                from.longitude == null
                            ? null
                            : () {
                                Navigator.of(context).push(
                                  MaterialPageRoute<void>(
                                    builder: (_) => _StayNavigatePage(
                                      from: from,
                                      stay: stay,
                                      accent: accent,
                                    ),
                                  ),
                                );
                              },
                        child: const Text('Navigate'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _image() {
    final url = stay.imageUrl;
    if (url != null && url.startsWith('http')) {
      return Image.network(
        url,
        fit: BoxFit.cover,
        errorBuilder: (context, error, stackTrace) => _fallback(),
      );
    }
    if (url != null && url.isNotEmpty) {
      return Image.asset(
        url,
        fit: BoxFit.cover,
        errorBuilder: (context, error, stackTrace) => _fallback(),
      );
    }
    return _fallback();
  }

  Widget _fallback() {
    return ColoredBox(
      color: accent.withValues(alpha: 0.1),
      child: Icon(Icons.hotel, color: accent),
    );
  }

  void _details(BuildContext context) {
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                stay.name,
                style: const TextStyle(
                  fontWeight: FontWeight.w800,
                  fontSize: 18,
                ),
              ),
              const SizedBox(height: 6),
              Text('Type: ${stay.typeLabel}'),
              Text(
                stay.location.isEmpty
                    ? 'Address unavailable'
                    : stay.location,
              ),
              Text(stay.distanceLabel),
              Text(
                stay.rating == null
                    ? 'Rating unavailable'
                    : 'Rating: ${stay.rating!.toStringAsFixed(1)}',
              ),
              Text(
                stay.pricePerNightPhp == null
                    ? 'Price unavailable'
                    : 'From ₱${stay.pricePerNightPhp}/night',
              ),
              Text(
                stay.contact == null
                    ? 'Contact unavailable'
                    : 'Contact: ${stay.contact}',
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _StayNavigatePage extends StatefulWidget {
  final TouristSpot from;
  final NearbyStay stay;
  final Color accent;

  const _StayNavigatePage({
    required this.from,
    required this.stay,
    required this.accent,
  });

  @override
  State<_StayNavigatePage> createState() => _StayNavigatePageState();
}

class _StayNavigatePageState extends State<_StayNavigatePage> {
  List<ll.LatLng> _line = const [];
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final from = LatLng(widget.from.latitude!, widget.from.longitude!);
    final to = LatLng(widget.stay.mapLatitude!, widget.stay.mapLongitude!);
    try {
      final result = await getOrderedRoadRoute([
        (place: widget.from.location, point: from),
        (place: widget.stay.location, point: to),
      ]);
      final poly = result.polyline;
      if (!mounted) return;
      setState(() {
        _loading = false;
        if (poly != null && poly.length >= 2) {
          _line = [for (final p in poly) ll.LatLng(p.latitude, p.longitude)];
        } else {
          _error = result.errorMessage ??
              'Road route unavailable. The distance above is the road estimate.';
        }
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'Could not load the road route.';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final origin = ll.LatLng(widget.from.latitude!, widget.from.longitude!);
    final dest = ll.LatLng(widget.stay.mapLatitude!, widget.stay.mapLongitude!);
    return Scaffold(
      appBar: AppBar(
        backgroundColor: widget.accent,
        foregroundColor: Colors.white,
        title: const Text('Navigate to stay'),
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
            child: Text(
              '${widget.from.displayName} → ${widget.stay.name}\n${widget.stay.distanceLabel}',
              style: const TextStyle(fontWeight: FontWeight.w700, height: 1.3),
            ),
          ),
          if (widget.stay.distanceFromTownCenter)
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 16),
              child: Text(
                'Exact stay pin unavailable. The map uses the town center.',
                style: TextStyle(fontSize: 12, color: AppColors.textGrey),
              ),
            ),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Text(
                _error!,
                style: const TextStyle(fontSize: 12, color: AppColors.textGrey),
              ),
            ),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              onPressed: () {
                final origin =
                    '${widget.from.latitude},${widget.from.longitude}';
                final dest =
                    '${widget.stay.mapLatitude},${widget.stay.mapLongitude}';
                launchUrl(
                  Uri.parse(
                    'https://www.google.com/maps/dir/?api=1&origin=$origin&destination=$dest&travelmode=driving',
                  ),
                  mode: LaunchMode.externalApplication,
                );
              },
              child: const Text('Open in Google Maps'),
            ),
          ),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : FlutterMap(
                    options: MapOptions(
                      initialCenter: origin,
                      initialZoom: 11,
                    ),
                    children: [
                      osmBasemapTileLayer(),
                      if (_line.length >= 2)
                        PolylineLayer(
                          polylines: [
                            Polyline(
                              points: _line,
                              color: const Color(0xFF1565C0),
                              strokeWidth: 4,
                              strokeCap: StrokeCap.round,
                              strokeJoin: StrokeJoin.round,
                            ),
                          ],
                        ),
                      MarkerLayer(
                        markers: [
                          Marker(
                            point: origin,
                            width: 40,
                            height: 40,
                            child: const Icon(
                              Icons.place,
                              color: Color(0xFF1565C0),
                              size: 36,
                            ),
                          ),
                          Marker(
                            point: dest,
                            width: 40,
                            height: 40,
                            child: Icon(
                              Icons.hotel,
                              color: widget.accent,
                              size: 32,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
          ),
        ],
      ),
    );
  }
}
