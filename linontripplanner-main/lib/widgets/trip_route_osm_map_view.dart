import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart' show LatLng;
import 'package:latlong2/latlong.dart' as ll;

import '../data.dart';
import '../municipality_coordinates.dart'
    show getMunicipalityCoordinates, misamisOccidentalCenter;
import '../services/live_location_tracker.dart';
import '../spot_detail_screen.dart';
import 'live_location_map_overlay.dart';
import 'osm_map_glyph.dart';
import 'osm_map_tiles.dart';
import 'trip_route_style.dart';

ll.LatLng _toOsm(LatLng p) => ll.LatLng(p.latitude, p.longitude);

/// Bus stop or terminal shown on the trip map. [kind] is `stop` or `terminal`.
class TripBusMarker {
  final LatLng point;
  final String kind;
  final String label;
  final String name;
  final String municipality;
  final String routeTypeLabel;
  final double? distanceKmFromRoute;
  final String? nearSpotName;
  final bool isRecommendedDropOff;
  final String dropOffNote;

  const TripBusMarker({
    required this.point,
    required this.kind,
    required this.label,
    this.name = '',
    this.municipality = '',
    this.routeTypeLabel = '',
    this.distanceKmFromRoute,
    this.nearSpotName,
    this.isRecommendedDropOff = false,
    this.dropOffNote = '',
  });

  String get displayName =>
      name.trim().isNotEmpty ? name.trim() : label.trim();
}

/// OpenStreetMap trip route (web fallback — no Google Maps API key / billing).
class TripRouteOsmMapView extends StatefulWidget {
  final Municipality start;
  final Municipality end;
  final List<TouristSpot> spots;
  final double budget;
  final Set<String> exactBudgetSpotNames;
  final bool compact;
  final List<LatLng> routeLinePoints;
  /// True when line follows roads (Directions API); thicker solid blue like Google Maps.
  final bool roadFollowing;
  final LatLng? startPinPoint;
  final String startPinTitle;
  final String startPinDetail;
  final LatLng? endPinPoint;
  final String endPinTitle;
  final String endPinDetail;
  final List<TripBusMarker> busMarkers;
  final bool showTouristSpots;
  final bool showBusStops;
  final bool showBusTerminals;
  final Set<String> itinerarySpotNames;
  final Map<String, double> distanceFromRouteKm;
  final void Function(TouristSpot spot)? onAddSpot;

  /// When true (default for non-compact maps), show live GPS + My Location.
  final bool enableLiveLocation;

  /// Called when the live GPS fix updates (for navigation / off-route).
  final ValueChanged<LatLng>? onLiveLocationChanged;

  const TripRouteOsmMapView({
    super.key,
    required this.start,
    required this.end,
    required this.spots,
    required this.budget,
    required this.exactBudgetSpotNames,
    required this.compact,
    required this.routeLinePoints,
    this.roadFollowing = false,
    this.startPinPoint,
    this.startPinTitle = 'Starting Point',
    this.startPinDetail = '',
    this.endPinPoint,
    this.endPinTitle = 'End Point',
    this.endPinDetail = '',
    this.busMarkers = const [],
    this.showTouristSpots = true,
    this.showBusStops = true,
    this.showBusTerminals = true,
    this.itinerarySpotNames = const {},
    this.distanceFromRouteKm = const {},
    this.onAddSpot,
    this.enableLiveLocation = true,
    this.onLiveLocationChanged,
  });

  @override
  State<TripRouteOsmMapView> createState() => TripRouteOsmMapViewState();
}

class TripRouteOsmMapViewState extends State<TripRouteOsmMapView> {
  final MapController _controller = MapController();
  final LiveLocationTracker _live = LiveLocationTracker.instance;

  /// Follow GPS only after the user taps My Location (keeps route fit intact).
  bool _followUser = false;
  LatLng? _lastNotifiedLive;

  @override
  void initState() {
    super.initState();
    if (_shouldTrack) {
      _live.retain();
      _live.addListener(_onLiveChanged);
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) fitRouteBounds();
    });
  }

  bool get _shouldTrack => widget.enableLiveLocation && !widget.compact;

  @override
  void didUpdateWidget(covariant TripRouteOsmMapView oldWidget) {
    super.didUpdateWidget(oldWidget);
    final was = oldWidget.enableLiveLocation && !oldWidget.compact;
    final now = _shouldTrack;
    if (was == now) return;
    if (now) {
      _live.retain();
      _live.addListener(_onLiveChanged);
    } else {
      _live.removeListener(_onLiveChanged);
      _live.release();
    }
  }

  @override
  void dispose() {
    if (_shouldTrack) {
      _live.removeListener(_onLiveChanged);
      _live.release();
    }
    super.dispose();
  }

  void _onLiveChanged() {
    if (!mounted) return;
    final lat = _live.latitude;
    final lng = _live.longitude;
    if (lat != null && lng != null) {
      // Route origin / Navigate uses only fresh reliable GPS — not last-known.
      if (_live.hasReliableFix) {
        final point = LatLng(lat, lng);
        final prev = _lastNotifiedLive;
        if (prev == null ||
            (prev.latitude - point.latitude).abs() > 1e-6 ||
            (prev.longitude - point.longitude).abs() > 1e-6) {
          _lastNotifiedLive = point;
          widget.onLiveLocationChanged?.call(point);
        }
      }
      try {
        if (_followUser && (_live.hasReliableFix || !_live.isProvisional)) {
          final zoom = _controller.camera.zoom;
          _controller.move(ll.LatLng(lat, lng), zoom < 14 ? 15.5 : zoom);
        }
      } catch (_) {
        // Map not ready yet.
      }
    }
    setState(() {});
  }

  void goToMyLocation() {
    setState(() => _followUser = true);
    // Refresh GPS without blanking the puck; recenter on latest valid fix.
    unawaited(_live.retry());
    final lat = _live.latitude;
    final lng = _live.longitude;
    if (lat == null || lng == null) return;
    try {
      _controller.move(ll.LatLng(lat, lng), 16);
    } catch (_) {}
  }

  LatLng? get _startPosition =>
      widget.startPinPoint ?? getMunicipalityCoordinates(widget.start);

  LatLng? get _endPosition => widget.endPinPoint;

  List<Marker> _buildMarkers() {
    final markers = <Marker>[];
    // Live GPS is drawn in its own top MarkerLayer so it stays visible.

    final start = _startPosition;
    final end = _endPosition;

    if (start != null) {
      final detail = widget.startPinDetail.trim().isEmpty
          ? (widget.start.shortName.isNotEmpty
              ? widget.start.shortName
              : widget.start.name)
          : widget.startPinDetail.trim();
      markers.add(
        _namedEndpointMarker(
          _toOsm(start),
          color: const Color(0xFF1565C0),
          title: widget.startPinTitle,
          detail: detail,
        ),
      );
    }
    if (end != null) {
      final detail = widget.endPinDetail.trim().isEmpty
          ? (widget.end.shortName.isNotEmpty
              ? widget.end.shortName
              : widget.end.name)
          : widget.endPinDetail.trim();
      markers.add(
        _namedEndpointMarker(
          _toOsm(end),
          color: const Color(0xFFE53935),
          title: widget.endPinTitle,
          detail: detail,
        ),
      );
    }

    for (final bus in widget.busMarkers) {
      final isStop = bus.kind == 'stop';
      if (isStop && !widget.showBusStops) continue;
      if (!isStop && !widget.showBusTerminals) continue;
      if (start != null && _same(bus.point, start)) continue;
      if (end != null && _same(bus.point, end)) continue;
      markers.add(
        _busMarker(
          _toOsm(bus.point),
          color: bus.isRecommendedDropOff
              ? const Color(0xFF2E7D32)
              : (isStop ? const Color(0xFF7B1FA2) : const Color(0xFF1565C0)),
          icon: isStop ? Icons.directions_bus : Icons.directions_bus_filled,
          title: isStop ? 'Bus stop' : 'Bus terminal',
          bus: bus,
        ),
      );
    }

    if (widget.showTouristSpots) {
      for (final spot in widget.spots) {
        if (spot.latitude == null || spot.longitude == null) continue;
        final pos = LatLng(spot.latitude!, spot.longitude!);
        if (start != null && _same(pos, start)) continue;
        if (end != null && _same(pos, end)) continue;
        final onItinerary = widget.itinerarySpotNames.contains(spot.name);
        final color = const Color(0xFFFF6B00);
        markers.add(
          _pinMarker(
            _toOsm(pos),
            color,
            spot.name,
            onTap: widget.compact
                ? null
                : () => _showSpotSheet(spot, onItinerary: onItinerary),
          ),
        );
      }
    }
    return markers;
  }

  void _showSpotSheet(TouristSpot spot, {required bool onItinerary}) {
    final dist = widget.distanceFromRouteKm[spot.name];
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (ctx) {
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  spot.displayName,
                  style: const TextStyle(
                    fontWeight: FontWeight.w800,
                    fontSize: 18,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  spot.location,
                  style: const TextStyle(color: AppColors.textGrey),
                ),
                const SizedBox(height: 8),
                Text(
                  '★ ${spot.rating.toStringAsFixed(1)}'
                  '${dist != null ? ' · ~${dist.toStringAsFixed(1)} km from route' : ''}'
                  '${onItinerary ? ' · On itinerary' : ''}',
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
                if (spot.description.trim().isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Text(
                    spot.description.trim(),
                    maxLines: 4,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(height: 1.35, fontSize: 13.5),
                  ),
                ],
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        onPressed: () {
                          Navigator.pop(ctx);
                          Navigator.push(
                            context,
                            MaterialPageRoute(
                              builder: (_) => SpotDetailScreen(spot: spot),
                            ),
                          );
                        },
                        child: const Text('Details'),
                      ),
                    ),
                    if (!onItinerary && widget.onAddSpot != null) ...[
                      const SizedBox(width: 8),
                      Expanded(
                        child: FilledButton(
                          style: FilledButton.styleFrom(
                            backgroundColor: const Color(0xFFFF6B00),
                          ),
                          onPressed: () {
                            widget.onAddSpot!(spot);
                            Navigator.pop(ctx);
                          },
                          child: const Text('Add Spot'),
                        ),
                      ),
                    ],
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  bool _same(LatLng a, LatLng b) {
    return (a.latitude - b.latitude).abs() < 1e-5 &&
        (a.longitude - b.longitude).abs() < 1e-5;
  }

  Marker _namedEndpointMarker(
    ll.LatLng point, {
    required Color color,
    required String title,
    required String detail,
  }) {
    final message = detail.isEmpty || detail == title ? title : '$title\n$detail';
    return Marker(
      point: point,
      width: 168,
      height: 96,
      alignment: Alignment.bottomCenter,
      child: Align(
        alignment: Alignment.bottomCenter,
        child: GestureDetector(
        onTap: widget.compact
            ? null
            : () {
                showDialog<void>(
                  context: context,
                  builder: (ctx) => AlertDialog(
                    title: Text(title),
                    content: Text(detail.isEmpty ? title : detail),
                    actions: [
                      TextButton(
                        onPressed: () => Navigator.pop(ctx),
                        child: const Text('Close'),
                      ),
                    ],
                  ),
                );
              },
        child: Tooltip(
          message: message,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                constraints: const BoxConstraints(maxWidth: 160),
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(color: color, width: 1.6),
                  boxShadow: const [
                    BoxShadow(blurRadius: 4, color: Colors.black26),
                  ],
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: color,
                        fontSize: 11,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    if (detail.isNotEmpty && detail != title)
                      Text(
                        detail,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Colors.black87,
                          fontSize: 10,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                  ],
                ),
              ),
              OsmMapGlyph(
                icon: Icons.location_on,
                color: color,
                size: 40,
              ),
            ],
          ),
        ),
        ),
      ),
    );
  }

  Marker _busMarker(
    ll.LatLng point, {
    required Color color,
    required IconData icon,
    required String title,
    required TripBusMarker bus,
  }) {
    final lines = <String>[
      bus.displayName,
      if (bus.municipality.trim().isNotEmpty) 'Municipality: ${bus.municipality}',
      'Location: ${bus.point.latitude.toStringAsFixed(5)}, '
          '${bus.point.longitude.toStringAsFixed(5)}',
      if (bus.routeTypeLabel.trim().isNotEmpty)
        'Transport: ${bus.routeTypeLabel}',
      if (bus.distanceKmFromRoute != null)
        'Distance to ${bus.nearSpotName ?? 'destination'}: '
            '${bus.distanceKmFromRoute!.toStringAsFixed(1)} km',
      if (bus.isRecommendedDropOff)
        'Recommended drop-off point'
      else if (bus.dropOffNote.trim().isNotEmpty)
        bus.dropOffNote.trim(),
    ];
    final detail = lines.join('\n');
    return Marker(
      point: point,
      width: 44,
      height: 44,
      child: GestureDetector(
        onTap: widget.compact
            ? null
            : () {
                showDialog<void>(
                  context: context,
                  builder: (ctx) => AlertDialog(
                    title: Text(title),
                    content: Text(detail),
                    actions: [
                      TextButton(
                        onPressed: () => Navigator.pop(ctx),
                        child: const Text('Close'),
                      ),
                    ],
                  ),
                );
              },
        child: Tooltip(
          message: '$title\n$detail',
          child: OsmMapGlyph(
            icon: icon,
            color: color,
            size: 36,
          ),
        ),
      ),
    );
  }

  Marker _pinMarker(
    ll.LatLng point,
    Color color,
    String label, {
    VoidCallback? onTap,
  }) {
    return Marker(
      point: point,
      width: 40,
      height: 40,
      child: GestureDetector(
        onTap: onTap,
        child: Tooltip(
          message: label,
          child: OsmMapGlyph(
            icon: Icons.location_on,
            color: color,
            size: 36,
          ),
        ),
      ),
    );
  }

  void fitRouteBounds({bool force = false}) {
    // Don't yank the camera away from the live GPS puck while following.
    if (!force &&
        _shouldTrack &&
        _followUser &&
        _live.latitude != null &&
        _live.longitude != null) {
      return;
    }
    final line = <LatLng>[
      ...widget.routeLinePoints,
      if (_startPosition != null) _startPosition!,
      if (_endPosition != null) _endPosition!,
      for (final spot in widget.spots)
        if (spot.latitude != null && spot.longitude != null)
          LatLng(spot.latitude!, spot.longitude!),
      for (final bus in widget.busMarkers) bus.point,
    ];
    if (line.length < 2) {
      if (line.length == 1) {
        _controller.move(_toOsm(line.first), 13);
      } else {
        _controller.move(_toOsm(misamisOccidentalCenter), 10.5);
      }
      return;
    }
    final osm = line.map(_toOsm).toList();
    _controller.fitCamera(
      CameraFit.bounds(
        bounds: LatLngBounds.fromPoints(osm),
        padding: EdgeInsets.all(widget.compact ? 24 : 48),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final routeOsm = widget.routeLinePoints.map(_toOsm).toList();
    final polylines = <Polyline>[];
    if (routeOsm.length >= 2) {
      final w = TripRouteStyle.routeWidth(
        compact: widget.compact,
        roadLine: widget.roadFollowing,
      ).toDouble();
      final casing = TripRouteStyle.routeCasingWidth(compact: widget.compact)
          .toDouble();
      // Outer casing + inner stroke so the blue route stays readable on yellow roads.
      polylines.add(
        Polyline(
          points: routeOsm,
          color: TripRouteStyle.routeBlueDark,
          strokeWidth: casing,
          strokeCap: StrokeCap.round,
          strokeJoin: StrokeJoin.round,
          borderStrokeWidth: 0,
        ),
      );
      polylines.add(
        Polyline(
          points: routeOsm,
          color: TripRouteStyle.routeBlue,
          strokeWidth: w,
          strokeCap: StrokeCap.round,
          strokeJoin: StrokeJoin.round,
          borderStrokeWidth: 0,
        ),
      );
    }

    final map = FlutterMap(
      mapController: _controller,
      options: MapOptions(
        initialCenter: _toOsm(misamisOccidentalCenter),
        initialZoom: 10.5,
        minZoom: 8,
        maxZoom: 18,
        backgroundColor: const Color(0xFFE8EEF2),
        onMapReady: fitRouteBounds,
        onMapEvent: (event) {
          if (!_shouldTrack || !_followUser) return;
          // User dragged / pinched — stop forcing camera follow.
          if (event is MapEventMove &&
              (event.source == MapEventSource.onDrag ||
                  event.source == MapEventSource.onMultiFinger ||
                  event.source == MapEventSource.dragStart ||
                  event.source == MapEventSource.multiFingerGestureStart)) {
            setState(() => _followUser = false);
          }
        },
        interactionOptions: InteractionOptions(
          flags: widget.compact
              ? InteractiveFlag.none
              : InteractiveFlag.all,
        ),
      ),
      children: [
        osmBasemapTileLayer(),
        if (polylines.isNotEmpty) PolylineLayer(polylines: polylines),
        MarkerLayer(markers: _buildMarkers()),
        if (_shouldTrack)
          ListenableBuilder(
            listenable: _live,
            builder: (context, _) {
              final live = liveLocationMarkerFromTracker(_live);
              if (live == null) return const SizedBox.shrink();
              return MarkerLayer(markers: [live]);
            },
          ),
        osmMapAttribution(),
      ],
    );

    if (widget.compact) {
      return SizedBox.expand(child: IgnorePointer(child: map));
    }
    if (!_shouldTrack) {
      return SizedBox.expand(child: map);
    }
    return SizedBox.expand(
      child: Stack(
        fit: StackFit.expand,
        children: [
          map,
          LiveLocationControls(
            tracker: _live,
            followUser: _followUser,
            onMyLocationPressed: goToMyLocation,
          ),
        ],
      ),
    );
  }
}
