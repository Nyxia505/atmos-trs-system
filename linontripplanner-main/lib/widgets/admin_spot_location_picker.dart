import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:http/http.dart' as http;
import 'package:latlong2/latlong.dart';

import '../theme/tourism_app_theme.dart';
import '../utils/spot_coordinates.dart';
import 'osm_map_tiles.dart';

Future<LatLng?> showAdminSpotLocationPicker(
  BuildContext context, {
  double? latitude,
  double? longitude,
  String? municipalityName,
}) async {
  if (!context.mounted) return null;
  final size = MediaQuery.sizeOf(context);
  return showDialog<LatLng>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: SizedBox(
        width: size.width < 720 ? size.width : 720,
        height: size.height * 0.9,
        child: AdminSpotLocationPickerPage(
          latitude: latitude,
          longitude: longitude,
          municipalityName: municipalityName,
        ),
      ),
    ),
  );
}

class AdminSpotLocationPickerPage extends StatefulWidget {
  const AdminSpotLocationPickerPage({
    super.key,
    this.latitude,
    this.longitude,
    this.municipalityName,
  });

  final double? latitude;
  final double? longitude;
  final String? municipalityName;

  @override
  State<AdminSpotLocationPickerPage> createState() =>
      _AdminSpotLocationPickerPageState();
}

class _AdminSpotLocationPickerPageState
    extends State<AdminSpotLocationPickerPage> {
  final MapController _controller = MapController();
  late LatLng _center;
  late double _zoom;
  LatLng? _pin;
  bool _ready = false;

  @override
  void initState() {
    super.initState();
    _center = initialSpotPickerCenter(
      latitude: widget.latitude,
      longitude: widget.longitude,
      municipalityName: widget.municipalityName,
    );
    _zoom = initialSpotPickerZoom(
      latitude: widget.latitude,
      longitude: widget.longitude,
      municipalityName: widget.municipalityName,
    );
    if (isValidSpotCoordinate(widget.latitude, widget.longitude)) {
      _pin = LatLng(widget.latitude!, widget.longitude!);
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _placePin(LatLng point) {
    if (!isValidSpotCoordinate(point.latitude, point.longitude)) return;
    setState(() => _pin = point);
  }

  void _dragPin(DragUpdateDetails details) {
    final pin = _pin;
    if (!_ready || pin == null) return;
    try {
      final screen = _controller.camera.latLngToScreenPoint(pin);
      final next = _controller.camera.pointToLatLng(
        math.Point<double>(
          screen.x + details.delta.dx,
          screen.y + details.delta.dy,
        ),
      );
      _placePin(next);
    } catch (_) {}
  }

  void _zoomBy(double delta) {
    if (!_ready) return;
    try {
      final camera = _controller.camera;
      _controller.move(camera.center, camera.zoom + delta);
    } catch (_) {}
  }

  void _confirm() {
    final pin = _pin;
    if (pin == null ||
        !isValidSpotCoordinate(pin.latitude, pin.longitude)) {
      return;
    }
    Navigator.pop(context, pin);
  }

  @override
  Widget build(BuildContext context) {
    final pin = _pin;
    final canConfirm =
        pin != null && isValidSpotCoordinate(pin.latitude, pin.longitude);
    return Scaffold(
      backgroundColor: OptacaAdminTheme.background,
      appBar: AppBar(
        backgroundColor: OptacaAdminTheme.primary,
        foregroundColor: Colors.white,
        title: const Text('Set location on map'),
      ),
      body: Column(
        children: [
          Expanded(
            child: Stack(
              children: [
                FlutterMap(
                  mapController: _controller,
                  options: MapOptions(
                    initialCenter: _center,
                    initialZoom: _zoom,
                    minZoom: 7,
                    maxZoom: 18,
                    backgroundColor: const Color(0xFFE8EEF2),
                    onMapReady: () => _ready = true,
                    onTap: (tap, point) => _placePin(point),
                    interactionOptions: const InteractionOptions(
                      flags: InteractiveFlag.drag |
                          InteractiveFlag.flingAnimation |
                          InteractiveFlag.pinchMove |
                          InteractiveFlag.pinchZoom |
                          InteractiveFlag.doubleTapZoom |
                          InteractiveFlag.scrollWheelZoom,
                    ),
                  ),
                  children: [
                    osmBasemapTileLayer(),
                    if (pin != null)
                      MarkerLayer(
                        markers: [
                          Marker(
                            point: pin,
                            width: 44,
                            height: 52,
                            alignment: Alignment.topCenter,
                            child: GestureDetector(
                              behavior: HitTestBehavior.opaque,
                              onPanUpdate: _dragPin,
                              child: const Icon(
                                Icons.location_on,
                                color: OptacaAdminTheme.primary,
                                size: 44,
                                shadows: [
                                  Shadow(blurRadius: 4, color: Colors.black38),
                                ],
                              ),
                            ),
                          ),
                        ],
                      ),
                    osmMapAttribution(),
                  ],
                ),
                Positioned(
                  right: 12,
                  bottom: 16,
                  child: Column(
                    children: [
                      _ZoomButton(
                        icon: Icons.add,
                        tooltip: 'Zoom in',
                        onPressed: () => _zoomBy(1),
                      ),
                      const SizedBox(height: 8),
                      _ZoomButton(
                        icon: Icons.remove,
                        tooltip: 'Zoom out',
                        onPressed: () => _zoomBy(-1),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          Material(
            color: Colors.white,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    pin == null
                        ? 'Tap the map to place the pin, then drag to adjust.'
                        : 'Latitude: ${pin.latitude.toStringAsFixed(4)}\n'
                            'Longitude: ${pin.longitude.toStringAsFixed(4)}',
                    style: const TextStyle(
                      fontSize: 13,
                      height: 1.35,
                      color: OptacaAdminTheme.text,
                    ),
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton(
                          onPressed: () => Navigator.pop(context),
                          child: const Text('Cancel'),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: FilledButton(
                          onPressed: canConfirm ? _confirm : null,
                          style: FilledButton.styleFrom(
                            backgroundColor: OptacaAdminTheme.primary,
                            foregroundColor: Colors.white,
                            disabledBackgroundColor: OptacaAdminTheme.primary
                                .withValues(alpha: 0.4),
                          ),
                          child: const Text('Confirm Location'),
                        ),
                      ),
                    ],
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

class _ZoomButton extends StatelessWidget {
  const _ZoomButton({
    required this.icon,
    required this.tooltip,
    required this.onPressed,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.white,
      elevation: 2,
      borderRadius: BorderRadius.circular(8),
      child: IconButton(
        tooltip: tooltip,
        onPressed: onPressed,
        icon: Icon(icon, color: OptacaAdminTheme.text),
      ),
    );
  }
}

class AdminSpotLocationPreview extends StatelessWidget {
  const AdminSpotLocationPreview({
    super.key,
    required this.latitude,
    required this.longitude,
  });

  final double latitude;
  final double longitude;

  @override
  Widget build(BuildContext context) {
    final point = LatLng(latitude, longitude);
    return RepaintBoundary(
      child: ClipRRect(
        borderRadius: BorderRadius.circular(12),
        child: SizedBox(
          height: 140,
          child: IgnorePointer(
            child: FlutterMap(
              options: MapOptions(
                initialCenter: point,
                initialZoom: 14,
                minZoom: 7,
                maxZoom: 18,
                backgroundColor: const Color(0xFFE8EEF2),
                interactionOptions: const InteractionOptions(
                  flags: InteractiveFlag.none,
                ),
              ),
              children: [
                osmBasemapTileLayer(),
                MarkerLayer(
                  markers: [
                    Marker(
                      point: point,
                      width: 36,
                      height: 44,
                      alignment: Alignment.topCenter,
                      child: const Icon(
                        Icons.location_on,
                        color: OptacaAdminTheme.primary,
                        size: 36,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Map pin used inside the add-spot form. Tap or search to place the pin.
class AdminInlineSpotMap extends StatefulWidget {
  const AdminInlineSpotMap({
    super.key,
    required this.latitude,
    required this.longitude,
    required this.onChanged,
    this.municipalityName,
  });

  final double? latitude;
  final double? longitude;
  final ValueChanged<LatLng> onChanged;
  final String? municipalityName;

  @override
  State<AdminInlineSpotMap> createState() => _AdminInlineSpotMapState();
}

class _AdminInlineSpotMapState extends State<AdminInlineSpotMap> {
  final MapController _controller = MapController();
  final _search = TextEditingController();
  bool _searching = false;
  String? _searchNote;

  @override
  void dispose() {
    _controller.dispose();
    _search.dispose();
    super.dispose();
  }

  LatLng get _center {
    if (isValidSpotCoordinate(widget.latitude, widget.longitude)) {
      return LatLng(widget.latitude!, widget.longitude!);
    }
    return initialSpotPickerCenter(municipalityName: widget.municipalityName);
  }

  @override
  void didUpdateWidget(covariant AdminInlineSpotMap oldWidget) {
    super.didUpdateWidget(oldWidget);
    final municipalityChanged =
        oldWidget.municipalityName != widget.municipalityName;
    if (municipalityChanged &&
        !isValidSpotCoordinate(widget.latitude, widget.longitude)) {
      final center = initialSpotPickerCenter(
        municipalityName: widget.municipalityName,
      );
      try {
        _controller.move(center, 12);
      } catch (_) {}
    }
  }

  Future<void> _searchPlace() async {
    final query = _search.text.trim();
    if (query.isEmpty || _searching) return;
    setState(() {
      _searching = true;
      _searchNote = null;
    });
    try {
      final uri = Uri.https('nominatim.openstreetmap.org', '/search', {
        'q': '$query, Misamis Occidental, Philippines',
        'format': 'jsonv2',
        'limit': '1',
      });
      final response = await http.get(
        uri,
        headers: const {
          'User-Agent': 'AtmosTRS-OPTACA/1.0 (tourist spot pin)',
          'Accept': 'application/json',
        },
      );
      if (!mounted) return;
      if (response.statusCode != 200) {
        setState(() => _searchNote = 'Search failed. Try again.');
        return;
      }
      final decoded = jsonDecode(response.body);
      if (decoded is! List || decoded.isEmpty) {
        setState(() => _searchNote = 'No matching place found.');
        return;
      }
      final first = decoded.first;
      if (first is! Map) {
        setState(() => _searchNote = 'No matching place found.');
        return;
      }
      final lat = double.tryParse('${first['lat']}');
      final lng = double.tryParse('${first['lon']}');
      if (!isValidSpotCoordinate(lat, lng)) {
        setState(() => _searchNote = 'No matching place found.');
        return;
      }
      final point = LatLng(lat!, lng!);
      widget.onChanged(point);
      try {
        _controller.move(point, 15);
      } catch (_) {}
      setState(() => _searchNote = null);
    } catch (_) {
      if (mounted) setState(() => _searchNote = 'Search failed. Try again.');
    } finally {
      if (mounted) setState(() => _searching = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final pin = isValidSpotCoordinate(widget.latitude, widget.longitude)
        ? LatLng(widget.latitude!, widget.longitude!)
        : null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TextField(
          controller: _search,
          textInputAction: TextInputAction.search,
          onSubmitted: (_) => _searchPlace(),
          decoration: InputDecoration(
            hintText: 'Search tourist spot or location...',
            prefixIcon: _searching
                ? const Padding(
                    padding: EdgeInsets.all(12),
                    child: SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                  )
                : const Icon(Icons.search, color: OptacaAdminTheme.primary),
            filled: true,
            fillColor: Colors.white,
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(16),
              borderSide: const BorderSide(color: Color(0xFFE5E7EB)),
            ),
            enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(16),
              borderSide: const BorderSide(color: Color(0xFFE5E7EB)),
            ),
          ),
        ),
        if (_searchNote != null) ...[
          const SizedBox(height: 6),
          Text(
            _searchNote!,
            style: const TextStyle(fontSize: 12, color: OptacaAdminTheme.textMuted),
          ),
        ],
        const SizedBox(height: 10),
        ClipRRect(
          borderRadius: BorderRadius.circular(16),
          child: SizedBox(
            height: 220,
            child: FlutterMap(
              mapController: _controller,
              options: MapOptions(
                initialCenter: _center,
                initialZoom: pin == null ? 10 : 15,
                minZoom: 7,
                maxZoom: 18,
                backgroundColor: const Color(0xFFE8EEF2),
                onTap: (_, point) => widget.onChanged(point),
              ),
              children: [
                osmBasemapTileLayer(),
                if (pin != null)
                  MarkerLayer(
                    markers: [
                      Marker(
                        point: pin,
                        width: 44,
                        height: 52,
                        alignment: Alignment.topCenter,
                        child: const Icon(
                          Icons.location_on,
                          color: OptacaAdminTheme.primary,
                          size: 44,
                        ),
                      ),
                    ],
                  ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}
