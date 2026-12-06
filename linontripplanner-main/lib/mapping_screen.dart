import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart' as ll;

import 'data.dart';
import 'municipality_coordinates.dart' show misamisOccidentalCenter;
import 'services/bus_location_store.dart';
import 'services/live_location_tracker.dart';
import 'services/tourism_session.dart';
import 'spot_detail_screen.dart';
import 'widgets/bus_terminal_map_markers.dart';
import 'widgets/google_map_pin_icons.dart';
import 'widgets/live_location_map_overlay.dart';
import 'widgets/osm_map_glyph.dart';
import 'widgets/osm_map_tiles.dart';

class MappingScreen extends StatefulWidget {
  const MappingScreen({super.key});

  @override
  State<MappingScreen> createState() => _MappingScreenState();
}

class _MappingScreenState extends State<MappingScreen> {
  final MapController _controller = MapController();
  final LiveLocationTracker _live = LiveLocationTracker.instance;
  List<Marker> _markers = const [];
  bool _loadingMarkers = true;
  bool _followUser = true;
  bool _didCenterOnUser = false;

  static final ll.LatLng _center = ll.LatLng(
    misamisOccidentalCenter.latitude,
    misamisOccidentalCenter.longitude,
  );

  @override
  void initState() {
    super.initState();
    tourismCatalogRevision.addListener(_onCatalogRevision);
    BusLocationStore.instance.revision.addListener(_onCatalogRevision);
    BusLocationStore.instance.ensureListening();
    _live.retain();
    _live.addListener(_onLiveChanged);
    _loadMarkers();
  }

  @override
  void dispose() {
    tourismCatalogRevision.removeListener(_onCatalogRevision);
    BusLocationStore.instance.revision.removeListener(_onCatalogRevision);
    _live.removeListener(_onLiveChanged);
    _live.release();
    super.dispose();
  }

  void _onCatalogRevision() {
    if (mounted) _loadMarkers();
  }

  void _onLiveChanged() {
    if (!mounted) return;
    final lat = _live.latitude;
    final lng = _live.longitude;
    if (lat != null && lng != null) {
      try {
        // Follow only after My Location; first reliable fix centers once.
        if (_followUser && (_live.hasReliableFix || !_live.isProvisional)) {
          final zoom = _controller.camera.zoom;
          _controller.move(ll.LatLng(lat, lng), zoom < 14 ? 15.5 : zoom);
          _didCenterOnUser = true;
        } else if (!_didCenterOnUser && _live.hasReliableFix) {
          _controller.move(ll.LatLng(lat, lng), 15.5);
          _didCenterOnUser = true;
        }
      } catch (_) {
        // Map controller not ready.
      }
    }
    setState(() {});
  }

  void _goToMyLocation() {
    setState(() => _followUser = true);
    _live.retry();
    final lat = _live.latitude;
    final lng = _live.longitude;
    if (lat == null || lng == null) return;
    _controller.move(ll.LatLng(lat, lng), 16);
  }

  Future<void> _loadMarkers() async {
    setState(() => _loadingMarkers = true);
    await bootstrapAppFirestoreOnce();
    await BusLocationStore.instance.ensureLoaded();
    if (!mounted) return;

    final markers = <Marker>[
      ...buildOsmBusTerminalMarkers(sortedMunicipalities),
    ];

    for (final s in allSpots) {
      final lat = s.latitude;
      final lng = s.longitude;
      if (lat == null || lng == null) continue;
      final spot = s;
      markers.add(
        Marker(
          point: ll.LatLng(lat, lng),
          width: 40,
          height: 40,
          child: GestureDetector(
            onTap: () {
              Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => SpotDetailScreen(spot: spot)),
              );
            },
            child: Tooltip(
              message: spot.location.isEmpty
                  ? spot.name
                  : '${spot.name}\n${spot.location}',
              child: OsmMapGlyph(
                icon: Icons.location_on,
                color: GoogleMapPinIcons.touristSpotColor,
                size: 36,
              ),
            ),
          ),
        ),
      );
    }

    if (!mounted) return;
    setState(() {
      _markers = markers;
      _loadingMarkers = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final liveMarker = liveLocationMarkerFromTracker(_live);
    final allMarkers = <Marker>[
      ..._markers,
      ?liveMarker,
    ];

    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        backgroundColor: Colors.white,
        elevation: 0,
        title: const Text(
          'Map & Routes',
          style: TextStyle(
            color: AppColors.textDark,
            fontWeight: FontWeight.bold,
            fontSize: 18,
          ),
        ),
      ),
      body: Stack(
        children: [
          FlutterMap(
            mapController: _controller,
            options: MapOptions(
              initialCenter: _center,
              initialZoom: 10.5,
              minZoom: 8.5,
              maxZoom: 18,
              backgroundColor: const Color(0xFFE8EEF2),
              onMapEvent: (event) {
                if (!_followUser) return;
                if (event is MapEventMove &&
                    (event.source == MapEventSource.onDrag ||
                        event.source == MapEventSource.onMultiFinger ||
                        event.source == MapEventSource.dragStart ||
                        event.source ==
                            MapEventSource.multiFingerGestureStart)) {
                  setState(() => _followUser = false);
                }
              },
            ),
            children: [
              osmBasemapTileLayer(),
              MarkerLayer(markers: allMarkers),
              osmMapAttribution(),
            ],
          ),
          Positioned(
            top: 12,
            right: 12,
            child: buildBusTerminalMapLegend(),
          ),
          LiveLocationControls(
            tracker: _live,
            followUser: _followUser,
            onMyLocationPressed: _goToMyLocation,
          ),
          if (_loadingMarkers)
            const Center(
              child: CircularProgressIndicator(color: AppColors.primary),
            ),
          if (!_loadingMarkers && _markers.isEmpty)
            Align(
              alignment: Alignment.bottomCenter,
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Container(
                  constraints: const BoxConstraints(maxWidth: 720),
                  padding:
                      const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(12),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(alpha: 0.08),
                        blurRadius: 10,
                        offset: const Offset(0, 3),
                      ),
                    ],
                  ),
                  child: const Text(
                    'No mapped spots yet.',
                    style: TextStyle(
                      color: AppColors.textGrey,
                      fontSize: 13,
                      height: 1.3,
                    ),
                    textAlign: TextAlign.center,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
