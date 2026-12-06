import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart' as ll;

import '../services/live_location_tracker.dart';

/// Blue GPS puck with optional heading chevron (distinct from tourist pins).
class LiveLocationMarker extends StatelessWidget {
  final double? headingDegrees;
  final double size;
  final bool provisional;

  const LiveLocationMarker({
    super.key,
    this.headingDegrees,
    this.size = 52,
    this.provisional = false,
  });

  @override
  Widget build(BuildContext context) {
    final heading = headingDegrees;
    final fill = provisional
        ? const Color(0xFF64B5F6)
        : const Color(0xFF1565C0);
    return SizedBox(
      width: size,
      height: size,
      child: Stack(
        alignment: Alignment.center,
        clipBehavior: Clip.none,
        children: [
          if (heading != null && !provisional)
            Transform.rotate(
              angle: heading * math.pi / 180,
              child: Align(
                alignment: const Alignment(0, -0.78),
                child: CustomPaint(
                  size: Size(size * 0.3, size * 0.36),
                  painter: _HeadingPainter(),
                ),
              ),
            ),
          Container(
            width: size * 0.48,
            height: size * 0.48,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: fill,
              border: Border.all(color: Colors.white, width: 3.5),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.35),
                  blurRadius: 6,
                  offset: const Offset(0, 2),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _HeadingPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final path = Path()
      ..moveTo(size.width / 2, 0)
      ..lineTo(size.width, size.height)
      ..lineTo(size.width / 2, size.height * 0.72)
      ..lineTo(0, size.height)
      ..close();
    canvas.drawPath(
      path,
      Paint()..color = const Color(0xFF0D47A1),
    );
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

Marker? liveLocationMarkerFromTracker(LiveLocationTracker tracker) {
  final lat = tracker.latitude;
  final lng = tracker.longitude;
  if (lat == null || lng == null) return null;
  return Marker(
    point: ll.LatLng(lat, lng),
    width: 56,
    height: 56,
    alignment: Alignment.center,
    child: LiveLocationMarker(
      headingDegrees: tracker.headingDegrees,
      provisional: tracker.isProvisional,
    ),
  );
}

/// Floating My Location control + permission / GPS error strip.
class LiveLocationControls extends StatelessWidget {
  final LiveLocationTracker tracker;
  final bool followUser;
  final VoidCallback onMyLocationPressed;
  final EdgeInsets margin;

  const LiveLocationControls({
    super.key,
    required this.tracker,
    required this.followUser,
    required this.onMyLocationPressed,
    this.margin = const EdgeInsets.only(right: 12, bottom: 16),
  });

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: tracker,
      builder: (context, _) {
        final acquiring = tracker.acquiring;
        return Stack(
          children: [
            if (acquiring && tracker.error == null)
              Positioned(
                left: 12,
                right: 72,
                bottom: margin.bottom,
                child: Material(
                  elevation: 2,
                  borderRadius: BorderRadius.circular(12),
                  color: Colors.white,
                  child: const Padding(
                    padding: EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                    child: Row(
                      children: [
                        SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2.2),
                        ),
                        SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            'Acquiring GPS location…',
                            style: TextStyle(
                              fontSize: 12.5,
                              height: 1.3,
                              color: Color(0xFF333333),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            if (tracker.error != null)
              Positioned(
                left: 12,
                right: 72,
                bottom: margin.bottom,
                child: Material(
                  elevation: 3,
                  borderRadius: BorderRadius.circular(12),
                  color: Colors.white,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          tracker.error!,
                          style: const TextStyle(
                            fontSize: 12.5,
                            height: 1.3,
                            color: Color(0xFF333333),
                          ),
                        ),
                        const SizedBox(height: 6),
                        Wrap(
                          spacing: 8,
                          children: [
                            TextButton(
                              onPressed: () =>
                                  tracker.retry(clearPosition: true),
                              child: const Text('Try again'),
                            ),
                            if (tracker.serviceDisabled)
                              TextButton(
                                onPressed: () =>
                                    tracker.openLocationSettings(),
                                child: const Text('Location settings'),
                              ),
                            if (tracker.permissionDeniedForever)
                              TextButton(
                                onPressed: () => tracker.openAppSettings(),
                                child: const Text('App settings'),
                              ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            Positioned(
              right: margin.right,
              bottom: margin.bottom,
              child: Material(
                elevation: 4,
                shape: const CircleBorder(),
                color: Colors.white,
                child: IconButton(
                  tooltip: 'My location',
                  onPressed: tracker.starting ? null : onMyLocationPressed,
                  icon: acquiring && tracker.error == null
                      ? const SizedBox(
                          width: 22,
                          height: 22,
                          child: CircularProgressIndicator(strokeWidth: 2.2),
                        )
                      : Icon(
                          followUser
                              ? Icons.my_location
                              : Icons.location_searching,
                          color: followUser
                              ? const Color(0xFF1565C0)
                              : const Color(0xFF546E7A),
                        ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}
