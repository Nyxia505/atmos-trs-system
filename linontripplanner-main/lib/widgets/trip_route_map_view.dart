import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart' show LatLng;

import '../data.dart';
import '../municipal_road_distances.dart'
    show
        RoadRouteDirection,
        municipalitiesOnRoadBetween,
        roadTableIndexFor;
import '../municipality_coordinates.dart' show getMunicipalityCoordinates;
import '../road_route_service.dart';
import '../services/live_location_tracker.dart';
import '../tourist_plan/tourist_travel_estimates.dart' show formatHoursMinutes;
import 'trip_route_osm_map_view.dart';

/// Status of an in-map road-route fetch (for parent screens / retry banners).
class TripRouteDirectionsStatus {
  const TripRouteDirectionsStatus({
    required this.loading,
    required this.failed,
    this.errorStatus,
    this.errorMessage,
    this.routeKm,
    this.routeMinutes,
  });

  final bool loading;
  final bool failed;
  final String? errorStatus;
  final String? errorMessage;
  final double? routeKm;
  final int? routeMinutes;
}

/// Trip route map (flutter_map) with start/end pins, spots, and road polyline.
class TripRouteMapView extends StatefulWidget {
  final Municipality start;
  final Municipality end;
  final List<TouristSpot> spots;
  final double budget;
  final Set<String> exactBudgetSpotNames;
  /// When true, map is non-interactive (for embedding in scroll views).
  final bool compact;

  /// Which way around the provincial loop to draw (null = shortest road).
  final RoadRouteDirection? direction;

  /// Visit order for the line currently on screen. When set, the polyline
  /// follows these stops only (one day, or the whole itinerary).
  final List<RoadStop>? visitStops;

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

  /// Names already on the itinerary (orange markers); others are discoverable.
  final Set<String> itinerarySpotNames;

  /// Spot name → distance from road polyline (km).
  final Map<String, double> distanceFromRouteKm;

  final void Function(TouristSpot spot)? onAddSpot;

  /// Lift loading / error overlays above a parent bottom sheet (logical px).
  final double overlayBottomInset;

  /// Notifies parents when the road polyline fetch starts / succeeds / fails.
  final ValueChanged<TripRouteDirectionsStatus>? onDirectionsStatus;

  /// Live GPS marker + My Location (off for compact embeds).
  final bool enableLiveLocation;

  const TripRouteMapView({
    super.key,
    required this.start,
    required this.end,
    required this.spots,
    this.budget = 0,
    this.exactBudgetSpotNames = const <String>{},
    this.compact = false,
    this.direction,
    this.visitStops,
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
    this.overlayBottomInset = 0,
    this.onDirectionsStatus,
    this.enableLiveLocation = true,
  });

  @override
  State<TripRouteMapView> createState() => TripRouteMapViewState();
}

class TripRouteMapViewState extends State<TripRouteMapView> {
  final GlobalKey<TripRouteOsmMapViewState> _osmMapKey =
      GlobalKey<TripRouteOsmMapViewState>();
  List<LatLng>? _roadRoutePoints;
  bool _loadingDirections = false;
  bool _directionsFailed = false;
  String? _directionsErrorStatus;
  String? _directionsErrorMessage;
  double? _routeKm;
  int? _routeMinutes;
  int _fetchGeneration = 0;

  /// When true, route starts from the live GPS fix and may re-route if off path.
  bool _navigateFromLive = false;
  /// User tapped Navigate before a reliable GPS fix arrived.
  bool _pendingNavigateFromLive = false;
  LatLng? _liveOrigin;
  DateTime? _lastLiveRecalcAt;

  @override
  void initState() {
    super.initState();
    // Parent screens listen with setState. Fetching here runs during the
    // first build, so wait until that frame finishes.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _fetchDirections();
    });
  }

  @override
  void didUpdateWidget(TripRouteMapView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.direction != widget.direction ||
        oldWidget.start.name != widget.start.name ||
        oldWidget.end.name != widget.end.name ||
        _stopKey(oldWidget.visitStops) != _stopKey(widget.visitStops) ||
        _pinKey(oldWidget.startPinPoint) != _pinKey(widget.startPinPoint) ||
        _pinKey(oldWidget.endPinPoint) != _pinKey(widget.endPinPoint) ||
        !_sameSpotNames(oldWidget.spots, widget.spots)) {
      _fetchDirections();
    }
  }

  String _stopKey(List<RoadStop>? stops) {
    if (stops == null) return '';
    return stops
        .map(
          (s) =>
              '${s.place}:${s.point.latitude.toStringAsFixed(5)},${s.point.longitude.toStringAsFixed(5)}',
        )
        .join('|');
  }

  String _pinKey(LatLng? p) => p == null
      ? ''
      : '${p.latitude.toStringAsFixed(5)},${p.longitude.toStringAsFixed(5)}';

  bool _sameSpotNames(List<TouristSpot> a, List<TouristSpot> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i].name != b[i].name) return false;
    }
    return true;
  }

  void _emitDirectionsStatus() {
    final callback = widget.onDirectionsStatus;
    if (callback == null) return;
    final status = TripRouteDirectionsStatus(
      loading: _loadingDirections,
      failed: _directionsFailed,
      errorStatus: _directionsErrorStatus,
      errorMessage: _directionsErrorMessage,
      routeKm: _routeKm,
      routeMinutes: _routeMinutes,
    );
    void emit() {
      if (!mounted) return;
      widget.onDirectionsStatus?.call(status);
    }

    final phase = WidgetsBinding.instance.schedulerPhase;
    if (phase == SchedulerPhase.idle ||
        phase == SchedulerPhase.postFrameCallbacks) {
      emit();
    } else {
      WidgetsBinding.instance.addPostFrameCallback((_) => emit());
    }
  }

  /// Public retry for parent screens (e.g. ATMOS spot directions sheet).
  void retryDirections() => _fetchDirections();

  Future<void> _fetchDirections() async {
    final generation = ++_fetchGeneration;
    final direction = widget.direction;
    final stops = _directionsStops;
    if (widget.visitStops == null && direction != null) {
      final towns = municipalitiesOnRoadBetween(
        widget.start,
        widget.end,
        direction: direction,
      );
      if (towns == null || towns.length < 2) {
        if (!mounted || generation != _fetchGeneration) return;
        setState(() {
          _loadingDirections = false;
          _roadRoutePoints = null;
          _routeKm = null;
          _routeMinutes = null;
          _directionsFailed = true;
          _directionsErrorStatus = 'NO_ROUTE';
          _directionsErrorMessage =
              'No ${direction.name} route from ${widget.start.name} to ${widget.end.name}.';
        });
        _emitDirectionsStatus();
        return;
      }
    }
    if (stops.length < 2) {
      if (!mounted || generation != _fetchGeneration) return;
      setState(() {
        _loadingDirections = false;
        _roadRoutePoints = null;
        _routeKm = null;
        _routeMinutes = null;
        _directionsFailed = false;
        _directionsErrorStatus = null;
        _directionsErrorMessage = null;
      });
      _emitDirectionsStatus();
      return;
    }
    setState(() {
      _loadingDirections = true;
      _roadRoutePoints = null;
      _directionsFailed = false;
      _directionsErrorStatus = null;
      _directionsErrorMessage = null;
    });
    _emitDirectionsStatus();
    final result = await getOrderedRoadRoute(
      stops,
      direction: widget.direction,
    );
    if (!mounted || generation != _fetchGeneration) return;
    final line = _polylineReachingPins(result.polyline, stops);
    setState(() {
      _loadingDirections = false;
      _roadRoutePoints = line;
      _routeKm = result.distanceMeters == null
          ? null
          : result.distanceMeters! / 1000;
      _routeMinutes = result.durationSeconds == null
          ? null
          : (result.durationSeconds! / 60).round();
      _directionsErrorStatus = result.errorStatus;
      _directionsErrorMessage = result.errorMessage;
      _directionsFailed = line == null || line.length < 2;
    });
    _emitDirectionsStatus();
    if (line != null && line.length >= 2 && !_navigateFromLive) {
      Future.delayed(const Duration(milliseconds: 200), () {
        if (mounted) fitRouteBounds();
      });
    }
  }

  /// Guarantee the drawn line starts/ends on the trip pins (El Triunfo, etc.).
  List<LatLng>? _polylineReachingPins(
    List<LatLng>? raw,
    List<RoadStop> stops,
  ) {
    if (raw == null || raw.length < 2) {
      if (stops.length < 2) return raw;
      return [for (final s in stops) s.point];
    }
    final line = List<LatLng>.from(raw);
    final start = stops.isEmpty ? widget.startPinPoint : stops.first.point;
    final end = stops.isEmpty ? widget.endPinPoint : stops.last.point;
    if (start != null && !_samePosition(line.first, start)) {
      line.insert(0, start);
    }
    if (end != null && !_samePosition(line.last, end)) {
      line.add(end);
    }
    return line;
  }

  List<RoadStop> get _directionsStops {
    var base = widget.visitStops != null && widget.visitStops!.isNotEmpty
        ? _orderedStops(widget.visitStops!)
        : _routeStops;
    // Always include explicit start/end pins so the blue line reaches them
    // (e.g. El Triunfo as End Point) even if a stop was filtered earlier.
    final pinStops = <RoadStop>[];
    final startPin = widget.startPinPoint;
    final endPin = widget.endPinPoint;
    if (startPin != null) {
      pinStops.add((place: widget.start.name, point: startPin));
    }
    pinStops.addAll(base);
    if (endPin != null) {
      pinStops.add((place: widget.end.name, point: endPin));
    }
    base = _orderedStops(pinStops);

    final origin = _liveOrigin;
    if (!_navigateFromLive || origin == null) return base;
    final live = (place: 'My location', point: origin);
    if (base.isEmpty) return [live];
    if (_samePosition(base.first.point, origin)) return base;
    return [live, ...base];
  }

  void _onLiveLocationChanged(LatLng point) {
    // Marker stream already filters to reliable GPS; keep origin for Navigate.
    _liveOrigin = point;
    if (_pendingNavigateFromLive && !_navigateFromLive) {
      _pendingNavigateFromLive = false;
      setState(() => _navigateFromLive = true);
      _fetchDirections();
      return;
    }
    if (!_navigateFromLive || widget.compact) return;
    final line = _roadRoutePoints;
    if (line == null || line.length < 2) {
      _fetchDirections();
      return;
    }
    final meters = LiveLocationTracker.metersToPolyline(
      point.latitude,
      point.longitude,
      [for (final p in line) (lat: p.latitude, lng: p.longitude)],
    );
    // Live puck tracks every fix; only re-route when far off the drawn road.
    if (meters <= 180) return;
    final now = DateTime.now();
    final last = _lastLiveRecalcAt;
    if (last != null && now.difference(last) < const Duration(seconds: 12)) {
      return;
    }
    _lastLiveRecalcAt = now;
    _fetchDirections();
  }

  void _toggleNavigateFromLive() {
    final tracker = LiveLocationTracker.instance;
    if (_navigateFromLive) {
      _pendingNavigateFromLive = false;
      setState(() => _navigateFromLive = false);
      _fetchDirections();
      return;
    }
    if (!tracker.hasReliableFix) {
      // Do not start Navigate from last-known / municipality — wait for GPS.
      _pendingNavigateFromLive = true;
      unawaited(tracker.retry());
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        const SnackBar(
          content: Text(
            'Waiting for a reliable GPS fix before navigating from your location.',
          ),
          duration: Duration(seconds: 3),
        ),
      );
      return;
    }
    _pendingNavigateFromLive = false;
    _liveOrigin = LatLng(tracker.latitude!, tracker.longitude!);
    setState(() => _navigateFromLive = true);
    _fetchDirections();
  }

  LatLng? get _startPosition => getMunicipalityCoordinates(widget.start);

  LatLng? get _endPosition => getMunicipalityCoordinates(widget.end);

  List<LatLng> get _spotPoints {
    final points = <LatLng>[];
    for (final s in widget.spots) {
      if (s.latitude != null && s.longitude != null) {
        points.add(LatLng(s.latitude!, s.longitude!));
      }
    }
    return points;
  }

  /// Polyline: itinerary spots connected on the main coastal/highland highway.
  /// Town centers are only inserted *between* the first and last spot so the
  /// line follows the road — never extended into empty corridor branches.
  /// Bus stops/terminals stay markers only.
  List<RoadStop> get _routeStops {
    final spotStops = _itinerarySpotStops;
    if (spotStops.length < 2) return const [];

    final direction = widget.direction;
    if (direction != null) {
      final onHighway = _highwayAnchoredStops(direction);
      if (onHighway.length >= 2) return onHighway;
    }
    // Spot→spot still uses road Directions (main roads), not a straight line.
    return _orderedStops(spotStops);
  }

  List<RoadStop> get _itinerarySpotStops {
    final raw = <RoadStop>[];
    for (final s in widget.spots) {
      if (s.latitude == null || s.longitude == null) continue;
      raw.add((place: s.location, point: LatLng(s.latitude!, s.longitude!)));
    }
    return raw;
  }

  /// Spots + highway town anchors only inside the span that contains spots.
  List<RoadStop> _highwayAnchoredStops(RoadRouteDirection direction) {
    final towns = municipalitiesOnRoadBetween(
      widget.start,
      widget.end,
      direction: direction,
    );
    if (towns == null || towns.length < 2) {
      return _orderedStops(_itinerarySpotStops);
    }

    final onPath = <int>{
      for (final m in towns)
        if (roadTableIndexFor(m.name) != null) roadTableIndexFor(m.name)!,
    };
    final spotsByTown = <int, List<LatLng>>{};
    for (final s in widget.spots) {
      final idx = roadTableIndexFor(s.location);
      if (idx == null || !onPath.contains(idx)) continue;
      if (s.latitude == null || s.longitude == null) continue;
      (spotsByTown[idx] ??= []).add(LatLng(s.latitude!, s.longitude!));
    }

    int? firstTownPos;
    int? lastTownPos;
    for (var i = 0; i < towns.length; i++) {
      final idx = roadTableIndexFor(towns[i].name);
      if (idx == null) continue;
      if (spotsByTown[idx]?.isNotEmpty ?? false) {
        firstTownPos ??= i;
        lastTownPos = i;
      }
    }
    if (firstTownPos == null || lastTownPos == null) {
      return _orderedStops(_itinerarySpotStops);
    }

    final raw = <RoadStop>[];
    for (var i = firstTownPos; i <= lastTownPos; i++) {
      final town = towns[i];
      final idx = roadTableIndexFor(town.name);
      final spotPts = idx == null ? null : spotsByTown[idx];
      if (spotPts != null && spotPts.isNotEmpty) {
        for (final point in spotPts) {
          raw.add((place: town.name, point: point));
        }
      } else {
        // Keep the line on the main highway between spots.
        final center = getMunicipalityCoordinates(town);
        if (center != null) {
          raw.add((place: town.name, point: center));
        }
      }
    }
    if (raw.length >= 2) return _orderedStops(raw);
    return _orderedStops(_itinerarySpotStops);
  }

  List<RoadStop> _orderedStops(List<RoadStop> raw) {
    final deduped = <RoadStop>[];
    for (final stop in raw) {
      if (deduped.isEmpty || !_samePosition(stop.point, deduped.last.point)) {
        deduped.add(stop);
      }
    }
    return deduped;
  }

  List<LatLng> get _fullRoutePoints {
    // Bounds / fallback only for itinerary spots — never start→end with no spots.
    final spots = _spotPoints;
    if (spots.length >= 2) return spots;
    return spots;
  }

  bool _samePosition(LatLng a, LatLng b) {
    return (a.latitude - b.latitude).abs() < 1e-5 &&
        (a.longitude - b.longitude).abs() < 1e-5;
  }

  void fitRouteBounds() {
    _osmMapKey.currentState?.fitRouteBounds();
  }

  Widget _buildMapWidget() {
    // Only the road geometry from the routing service is drawn.
    final line = _roadRoutePoints ?? const <LatLng>[];
    final map = TripRouteOsmMapView(
      key: _osmMapKey,
      start: widget.start,
      end: widget.end,
      spots: widget.spots,
      budget: widget.budget,
      exactBudgetSpotNames: widget.exactBudgetSpotNames,
      compact: widget.compact,
      routeLinePoints: line,
      roadFollowing: line.length >= 2,
      startPinPoint: widget.startPinPoint ??
          (widget.visitStops != null && widget.visitStops!.isNotEmpty
              ? widget.visitStops!.first.point
              : _startPosition),
      startPinTitle: widget.startPinTitle,
      startPinDetail: widget.startPinDetail,
      endPinPoint: widget.endPinPoint ??
          (widget.visitStops != null && widget.visitStops!.isNotEmpty
              ? widget.visitStops!.last.point
              : _endPosition),
      endPinTitle: widget.endPinTitle,
      endPinDetail: widget.endPinDetail,
      busMarkers: widget.busMarkers,
      showTouristSpots: widget.showTouristSpots,
      showBusStops: widget.showBusStops,
      showBusTerminals: widget.showBusTerminals,
      itinerarySpotNames: widget.itinerarySpotNames,
      distanceFromRouteKm: widget.distanceFromRouteKm,
      onAddSpot: widget.onAddSpot,
      enableLiveLocation: widget.enableLiveLocation && !widget.compact,
      onLiveLocationChanged: _onLiveLocationChanged,
    );
    return widget.compact ? IgnorePointer(child: map) : map;
  }

  @override
  Widget build(BuildContext context) {
    final points = _fullRoutePoints;
    final hasRoute = points.length >= 2;
    final hasStartEnd = _startPosition != null && _endPosition != null;

    return Stack(
      fit: StackFit.expand,
      children: [
        _buildMapWidget(),
        if (_loadingDirections)
          Positioned(
            top: widget.compact ? 8 : 16,
            left: 0,
            right: 0,
            child: Center(
              child: Card(
                child: Padding(
                  padding: EdgeInsets.symmetric(
                    horizontal: widget.compact ? 10 : 16,
                    vertical: widget.compact ? 6 : 10,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      SizedBox(
                        width: widget.compact ? 16 : 20,
                        height: widget.compact ? 16 : 20,
                        child: const CircularProgressIndicator(strokeWidth: 2),
                      ),
                      const SizedBox(width: 10),
                      Text(
                        widget.compact
                            ? 'Loading route...'
                            : 'Loading route along roads...',
                        style: TextStyle(fontSize: widget.compact ? 11 : 14),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        if (!widget.compact && !_loadingDirections && _routeKm != null)
          Positioned(
            left: 12,
            top: 12,
            child: Card(
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 8,
                ),
                child: Text(
                  '${_routeKm!.toStringAsFixed(1)} km by road'
                  '${_routeMinutes != null ? ' - ~${formatHoursMinutes(_routeMinutes!)} driving' : ''}'
                  '${_navigateFromLive ? ' · from your location' : ''}',
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ),
          ),
        if (!widget.compact &&
            widget.enableLiveLocation &&
            !_loadingDirections)
          Positioned(
            left: 12,
            bottom: 16 + widget.overlayBottomInset,
            child: Material(
              elevation: 3,
              borderRadius: BorderRadius.circular(24),
              color: _navigateFromLive
                  ? const Color(0xFF1565C0)
                  : Colors.white,
              child: InkWell(
                borderRadius: BorderRadius.circular(24),
                onTap: _toggleNavigateFromLive,
                child: Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.navigation,
                        size: 18,
                        color: _navigateFromLive
                            ? Colors.white
                            : const Color(0xFF1565C0),
                      ),
                      const SizedBox(width: 6),
                      Text(
                        _navigateFromLive ? 'Stop navigation' : 'Navigate',
                        style: TextStyle(
                          fontWeight: FontWeight.w700,
                          fontSize: 13,
                          color: _navigateFromLive
                              ? Colors.white
                              : const Color(0xFF1565C0),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        if (_directionsFailed && _roadRoutePoints == null)
          Positioned(
            left: 16,
            right: 16,
            bottom: 24 + widget.overlayBottomInset,
            child: GestureDetector(
              onTap: _fetchDirections,
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 14,
                ),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(12),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.1),
                      blurRadius: 10,
                      offset: const Offset(0, 3),
                    ),
                  ],
                ),
                child: Text(
                  _directionsErrorMessage != null &&
                          _directionsErrorMessage!.isNotEmpty
                      ? '${_directionsErrorMessage!} Tap to retry.'
                      : _directionsErrorStatus == 'REQUEST_DENIED'
                      ? 'Google Directions needs Billing enabled on the project. Tap to retry.'
                      : _directionsErrorStatus == 'NO_GOOGLE_MAPS'
                      ? 'Route service is still loading. Tap to retry.'
                      : _directionsErrorStatus == 'NO_ROUTE'
                      ? 'No valid road route was found. Tap to retry.'
                      : _directionsErrorStatus == 'OSRM_ERROR'
                      ? 'Road server timed out. Tap to retry.'
                      : 'Road route: ${_directionsErrorStatus ?? "tap to retry"}',
                  style: const TextStyle(
                    color: AppColors.textGrey,
                    fontSize: 13,
                    height: 1.4,
                  ),
                  textAlign: TextAlign.center,
                ),
              ),
            ),
          ),
        if (!hasRoute && !_directionsFailed && !widget.compact)
          Positioned(
            left: 16,
            right: 16,
            bottom: 24 + widget.overlayBottomInset,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(12),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.1),
                    blurRadius: 10,
                    offset: const Offset(0, 3),
                  ),
                ],
              ),
              child: Text(
                hasStartEnd
                    ? 'Start and end are pinned. Add spots with coordinates to see the route line.'
                    : points.isEmpty
                    ? 'Start and end municipalities are shown when coordinates are available.'
                    : 'Only one point on the map.',
                style: const TextStyle(
                  color: AppColors.textGrey,
                  fontSize: 13,
                  height: 1.4,
                ),
                textAlign: TextAlign.center,
              ),
            ),
          ),
      ],
    );
  }
}
