import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image/image.dart' as img;

const String _kLogoAsset = 'assets/images/final logo.png';

/// Cached logo bytes with white/near-white pixels made transparent.
Uint8List? _cachedLogoNoWhite;

/// True once [loadLogoWithoutWhiteBackground] finished (success or failure).
bool _logoLoadAttempted = false;

bool _isLogoBackgroundPixel(int r, int g, int b) {
  if (r >= 235 && g >= 235 && b >= 235) return true;
  final maxC = r > g ? (r > b ? r : b) : (g > b ? g : b);
  final minC = r < g ? (r < b ? r : b) : (g < b ? g : b);
  final avg = (r + g + b) / 3;
  return avg >= 228 && (maxC - minC) <= 18;
}

/// Sync access to the processed logo when already cached (avoids FutureBuilder flash).
Uint8List? get cachedLogoWithoutWhite => _cachedLogoNoWhite;

/// Loads logo from assets and sets alpha to 0 for white/near-white pixels.
/// Result is cached so subsequent calls return the same bytes.
Future<Uint8List?> loadLogoWithoutWhiteBackground() async {
  if (_cachedLogoNoWhite != null) return _cachedLogoNoWhite;
  if (_logoLoadAttempted) return _cachedLogoNoWhite;
  try {
    final data = await rootBundle.load(_kLogoAsset);
    final bytes = data.buffer.asUint8List();
    final decoded = img.decodeImage(bytes);
    if (decoded == null) {
      _logoLoadAttempted = true;
      return null;
    }
    // PNG is RGB-only; convert so alpha changes are preserved in output PNG.
    final image = decoded.numChannels == 4
        ? decoded
        : decoded.convert(numChannels: 4);
    for (int y = 0; y < image.height; y++) {
      for (int x = 0; x < image.width; x++) {
        final p = image.getPixel(x, y);
        final r = p.r.toInt(), g = p.g.toInt(), b = p.b.toInt();
        if (_isLogoBackgroundPixel(r, g, b)) {
          image.setPixelRgba(x, y, r, g, b, 0);
        }
      }
    }
    final out = img.encodePng(image);
    _cachedLogoNoWhite = Uint8List.fromList(out);
    return _cachedLogoNoWhite;
  } catch (_) {
    return null;
  } finally {
    _logoLoadAttempted = true;
  }
}

Future<Uint8List?>? _logoFuture;

/// One-time future for loading logo without white background (for use in FutureBuilder).
Future<Uint8List?> get logoWithoutWhiteFuture =>
    _logoFuture ??= loadLogoWithoutWhiteBackground();

/// Kick off / await logo processing during splash or web startup so login paints clean.
Future<void> preloadAtmosBrandLogo() async {
  await logoWithoutWhiteFuture;
}

/// Logo image with white background removed. Uses cached load; fallback to asset if load fails.
class TransparentLogo extends StatelessWidget {
  const TransparentLogo({
    super.key,
    this.width,
    this.height,
    this.fit = BoxFit.contain,
    this.alignment = Alignment.center,
    this.errorIcon,
    this.errorIconSize = 28.0,
    this.errorIconColor,
  });

  final double? width;
  final double? height;
  final BoxFit fit;
  final Alignment alignment;
  final IconData? errorIcon;
  final double errorIconSize;
  final Color? errorIconColor;

  @override
  Widget build(BuildContext context) {
    // Always square so a wide parent cannot stretch the mark into a strip.
    final side = width ?? height ?? 40.0;
    final boxSide = width != null && height != null
        ? (width! < height! ? width! : height!)
        : side;
    // Prefer contain — cover was stretching the landscape asset horizontally.
    final effectiveFit = fit == BoxFit.cover ? BoxFit.contain : fit;

    final cached = _cachedLogoNoWhite;
    if (cached != null && cached.isNotEmpty) {
      return SizedBox(
        width: boxSide,
        height: boxSide,
        child: _memoryLogo(cached, boxSide, effectiveFit),
      );
    }

    // Avoid white-bg → transparent swap flash: reserve space until processed bytes
    // are ready (startup/splash should have preloaded them).
    return SizedBox(
      width: boxSide,
      height: boxSide,
      child: FutureBuilder<Uint8List?>(
        future: logoWithoutWhiteFuture,
        builder: (context, snapshot) {
          final bytes = snapshot.data;
          if (bytes != null && bytes.isNotEmpty) {
            return _memoryLogo(bytes, boxSide, effectiveFit);
          }
          if (snapshot.connectionState != ConnectionState.done) {
            return const SizedBox.shrink();
          }
          return _fallback(context, boxSide);
        },
      ),
    );
  }

  Widget _memoryLogo(Uint8List bytes, double boxSide, BoxFit effectiveFit) {
    return Image.memory(
      bytes,
      width: boxSide,
      height: boxSide,
      fit: effectiveFit,
      alignment: alignment,
      filterQuality: FilterQuality.high,
      isAntiAlias: true,
      gaplessPlayback: true,
      errorBuilder: (context, _, __) => _fallback(context, boxSide),
    );
  }

  Widget _fallback(BuildContext context, double boxSide) {
    return Image.asset(
      _kLogoAsset,
      width: boxSide,
      height: boxSide,
      fit: BoxFit.contain,
      alignment: alignment,
      filterQuality: FilterQuality.high,
      isAntiAlias: true,
      errorBuilder: (_, __, ___) => Icon(
        errorIcon ?? Icons.public,
        size: errorIconSize,
        color: errorIconColor ?? Theme.of(context).colorScheme.primary,
      ),
    );
  }
}
