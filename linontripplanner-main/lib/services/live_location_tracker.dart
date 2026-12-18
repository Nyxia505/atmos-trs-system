import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:geolocator/geolocator.dart';

/// Shared GPS stream for tourist maps. Retain/release so only one
/// [getPositionStream] runs while any map screen is open.
///
/// Uses device GPS (high accuracy). Never substitutes municipality centers
/// or IP geolocation. Last-known is provisional only until a fresh fix.
class LiveLocationTracker extends ChangeNotifier {
  LiveLocationTracker._();
  static final LiveLocationTracker instance = LiveLocationTracker._();

  int _retainCount = 0;
  StreamSubscription<Position>? _subscription;
  Timer? _throttle;

  Position? _position;
  bool _provisional = false;
  String? _error;
  bool _starting = false;
  bool _permissionDeniedForever = false;
  bool _serviceDisabled = false;

  /// Soft ceiling for accepting stream updates (meters). First fresh fix may
  /// exceed this briefly so the puck can appear outdoors / cold-start.
  static const double maxAccuracyMeters = 80;

  /// Never keep a reading worse than this, even as first fix.
  static const double absoluteMaxAccuracyMeters = 250;

  /// Ignore tiny GPS jitter under this move (meters).
  static const double minMoveMeters = 2.0;

  /// Last-known older than this is ignored entirely.
  static const Duration maxLastKnownAge = Duration(seconds: 45);

  /// Fresh fixes older than this are treated as stale.
  static const Duration maxFixAge = Duration(minutes: 2);

  Position? get position => _position;
  double? get latitude => _position?.latitude;
  double? get longitude => _position?.longitude;
  double? get accuracyMeters {
    final a = _position?.accuracy;
    if (a == null || a.isNaN || a < 0) return null;
    return a;
  }

  double? get headingDegrees {
    final h = _position?.heading;
    if (h == null || h.isNaN || h < 0) return null;
    return h;
  }

  /// True when the shown fix is last-known / low-confidence and awaiting GPS.
  bool get isProvisional => _provisional;

  /// True when we have a fresh, non-provisional fix suitable as route origin.
  bool get hasReliableFix =>
      _position != null && !_provisional && !_isStale(_position!);

  String? get error => _error;
  bool get starting => _starting;
  bool get hasFix => _position != null;
  bool get permissionDeniedForever => _permissionDeniedForever;
  bool get serviceDisabled => _serviceDisabled;
  bool get isListening => _subscription != null;
  bool get acquiring => _starting || (_subscription != null && !hasReliableFix);

  void retain() {
    _retainCount++;
    if (_retainCount == 1) {
      unawaited(_start(clearStale: true));
    }
  }

  void release() {
    if (_retainCount <= 0) return;
    _retainCount--;
    if (_retainCount == 0) {
      _stop(clearPosition: true);
    }
  }

  /// Force a fresh high-accuracy reading and restart the stream.
  ///
  /// [clearPosition] drops the painted fix (first open / hard reset). My
  /// Location taps keep the last puck while a new reading arrives.
  Future<void> retry({bool clearPosition = false}) =>
      _start(clearStale: clearPosition, forceRestart: true);

  Future<bool> openAppSettings() => Geolocator.openAppSettings();

  Future<bool> openLocationSettings() => Geolocator.openLocationSettings();

  Future<void> _start({
    bool clearStale = false,
    bool forceRestart = false,
  }) async {
    if (_starting) return;
    if (_subscription != null && !forceRestart) return;

    _starting = true;
    _error = null;
    _permissionDeniedForever = false;
    _serviceDisabled = false;
    if (forceRestart || _subscription != null) {
      await _subscription?.cancel();
      _subscription = null;
    }
    if (clearStale) {
      // Drop cached/provisional so we do not paint a stale city as "you".
      _position = null;
      _provisional = false;
    }
    notifyListeners();

    try {
      final enabled = await Geolocator.isLocationServiceEnabled();
      if (!enabled) {
        _serviceDisabled = true;
        _error = 'Turn on location services to show your live position.';
        _starting = false;
        notifyListeners();
        return;
      }

      var permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied) {
        permission = await Geolocator.requestPermission();
      }
      if (permission == LocationPermission.denied) {
        _error = 'Location permission is required to show where you are.';
        _starting = false;
        notifyListeners();
        return;
      }
      if (permission == LocationPermission.deniedForever) {
        _permissionDeniedForever = true;
        _error =
            'Location permission is blocked. Open settings to allow location access.';
        _starting = false;
        notifyListeners();
        return;
      }

      // Optional brief preview only — never treated as reliable / route origin.
      try {
        final last = await Geolocator.getLastKnownPosition();
        if (last != null &&
            _isValidCoords(last) &&
            last.accuracy <= absoluteMaxAccuracyMeters &&
            !_isOlderThan(last, maxLastKnownAge)) {
          _accept(last, force: true, provisional: true);
        }
      } catch (_) {}

      // Fresh high-accuracy fix (not cache).
      try {
        final first = await Geolocator.getCurrentPosition(
          locationSettings: _settings(forceHigh: true, fresh: true),
        );
        _accept(first, force: true, provisional: false);
      } catch (e) {
        if (kDebugMode) debugPrint('LiveLocationTracker current: $e');
        if (_position == null) {
          _error =
              'Waiting for a GPS fix. Move outdoors or check location settings.';
        }
      }

      await _subscription?.cancel();
      _subscription = Geolocator.getPositionStream(
        locationSettings: _settings(),
      ).listen(
        (pos) => _accept(pos, force: _position == null),
        onError: (Object e) {
          _error = 'Could not keep updating your location.';
          if (kDebugMode) debugPrint('LiveLocationTracker stream: $e');
          notifyListeners();
        },
        cancelOnError: false,
      );
    } catch (e) {
      _error = 'Location is unavailable right now.';
      if (kDebugMode) debugPrint('LiveLocationTracker start: $e');
    } finally {
      _starting = false;
      notifyListeners();
    }
  }

  LocationSettings _settings({bool forceHigh = false, bool fresh = false}) {
    final accuracy = LocationAccuracy.bestForNavigation;
    // Web: enableHighAccuracy + maximumAge 0 so the browser won't reuse a
    // stale cached position as the "current" fix.
    if (kIsWeb) {
      return WebSettings(
        accuracy: LocationAccuracy.high,
        distanceFilter: 3,
        maximumAge: Duration.zero,
        // Timeout only for one-shot getCurrentPosition — not the watch stream.
        timeLimit: fresh ? const Duration(seconds: 20) : null,
      );
    }
    if (defaultTargetPlatform == TargetPlatform.android) {
      return AndroidSettings(
        accuracy: accuracy,
        distanceFilter: 3,
        intervalDuration: const Duration(seconds: 1),
        // Fused provider; bestForNavigation requests high-accuracy GPS.
        forceLocationManager: false,
        useMSLAltitude: false,
      );
    }
    if (defaultTargetPlatform == TargetPlatform.iOS ||
        defaultTargetPlatform == TargetPlatform.macOS) {
      return AppleSettings(
        accuracy: accuracy,
        distanceFilter: 3,
        activityType: ActivityType.otherNavigation,
        pauseLocationUpdatesAutomatically: false,
        showBackgroundLocationIndicator: false,
      );
    }
    return LocationSettings(
      accuracy: forceHigh ? LocationAccuracy.high : accuracy,
      distanceFilter: 3,
      timeLimit: fresh ? const Duration(seconds: 20) : null,
    );
  }

  void _accept(
    Position pos, {
    bool force = false,
    bool provisional = false,
  }) {
    if (!_isValidCoords(pos)) return;
    if (pos.accuracy > absoluteMaxAccuracyMeters) return;
    if (_isOlderThan(pos, maxFixAge) && !provisional) return;

    final prev = _position;
    final isFirst = prev == null;

    // Prefer fresher / more accurate readings over a provisional last-known.
    if (!force && !isFirst && !provisional) {
      if (pos.accuracy > maxAccuracyMeters) {
        // Keep last good fix; ignore noisy reading.
        return;
      }
      if (!_provisional &&
          prev.accuracy > 0 &&
          pos.accuracy > prev.accuracy * 1.8 &&
          pos.accuracy > 40) {
        // Significantly worse than current reliable reading.
        return;
      }
    }

    if (prev != null && !force && !provisional && !_provisional) {
      final moved = Geolocator.distanceBetween(
        prev.latitude,
        prev.longitude,
        pos.latitude,
        pos.longitude,
      );
      if (moved < minMoveMeters &&
          (pos.heading.isNaN ||
              prev.heading.isNaN ||
              (pos.heading - prev.heading).abs() < 8) &&
          pos.accuracy >= prev.accuracy) {
        return;
      }
    }

    // Never let a provisional reading replace a reliable fresh fix.
    if (provisional && prev != null && !_provisional) return;

    _position = pos;
    _provisional = provisional;
    if (!provisional) _error = null;

    if (force || isFirst || provisional) {
      _throttle?.cancel();
      _throttle = null;
      notifyListeners();
      return;
    }
    if (_throttle?.isActive ?? false) return;
    _throttle = Timer(const Duration(milliseconds: 200), () {
      _throttle = null;
      notifyListeners();
    });
  }

  static bool _isValidCoords(Position pos) {
    if (pos.latitude.isNaN || pos.longitude.isNaN) return false;
    if (pos.latitude.abs() > 90 || pos.longitude.abs() > 180) return false;
    // Reject null-island / uninitialized.
    if (pos.latitude.abs() < 1e-5 && pos.longitude.abs() < 1e-5) return false;
    return true;
  }

  static bool _isStale(Position pos) => _isOlderThan(pos, maxFixAge);

  static bool _isOlderThan(Position pos, Duration maxAge) {
    try {
      final ts = pos.timestamp;
      final age = DateTime.now().difference(ts);
      return age > maxAge;
    } catch (_) {
      return false;
    }
  }

  void _stop({bool clearPosition = false}) {
    unawaited(_subscription?.cancel());
    _subscription = null;
    _throttle?.cancel();
    _throttle = null;
    _starting = false;
    if (clearPosition) {
      _position = null;
      _provisional = false;
    }
  }

  /// Test-only: inject a synthetic GPS fix without Geolocator.
  @visibleForTesting
  void debugInjectFix({
    required double latitude,
    required double longitude,
    double accuracy = 10,
    bool provisional = false,
  }) {
    _position = Position(
      latitude: latitude,
      longitude: longitude,
      timestamp: DateTime.now(),
      accuracy: accuracy,
      altitude: 0,
      altitudeAccuracy: 0,
      heading: 0,
      headingAccuracy: 0,
      speed: 0,
      speedAccuracy: 0,
    );
    _provisional = provisional;
    _error = null;
    _serviceDisabled = false;
    _permissionDeniedForever = false;
    notifyListeners();
  }

  /// Test-only: clear injected / live position.
  @visibleForTesting
  void debugClearFix() {
    _position = null;
    _provisional = false;
    _error = null;
    notifyListeners();
  }

  /// Meters from [lat]/[lng] to the closest point on [polyline] (lat/lng pairs).
  static double metersToPolyline(
    double lat,
    double lng,
    List<({double lat, double lng})> polyline,
  ) {
    if (polyline.isEmpty) return double.infinity;
    var best = double.infinity;
    for (var i = 0; i < polyline.length; i++) {
      final p = polyline[i];
      final d = Geolocator.distanceBetween(lat, lng, p.lat, p.lng);
      if (d < best) best = d;
    }
    for (var i = 0; i < polyline.length - 1; i++) {
      final a = polyline[i];
      final b = polyline[i + 1];
      final midLat = (a.lat + b.lat) / 2;
      final midLng = (a.lng + b.lng) / 2;
      final d = Geolocator.distanceBetween(lat, lng, midLat, midLng);
      if (d < best) best = d;
    }
    return best;
  }

  static double bearingDegrees(
    double fromLat,
    double fromLng,
    double toLat,
    double toLng,
  ) {
    final lat1 = fromLat * math.pi / 180;
    final lat2 = toLat * math.pi / 180;
    final dLng = (toLng - fromLng) * math.pi / 180;
    final y = math.sin(dLng) * math.cos(lat2);
    final x = math.cos(lat1) * math.sin(lat2) -
        math.sin(lat1) * math.cos(lat2) * math.cos(dLng);
    return (math.atan2(y, x) * 180 / math.pi + 360) % 360;
  }
}
