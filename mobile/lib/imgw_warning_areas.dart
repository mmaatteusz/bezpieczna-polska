import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/services.dart';

class ImgwWarningAreas {
  ImgwWarningAreas._(this._areas);

  static final Future<ImgwWarningAreas> load = rootBundle.loadStructuredData(
    'assets/poland_warning_boundaries.geojson',
    _decode,
  );

  final Map<String, Path> _areas;

  static Future<ImgwWarningAreas> _decode(String source) async {
    final features = (jsonDecode(source) as Map)['features'] as List;
    final areas = <String, Path>{};
    for (final feature in features) {
      final code = feature['properties']['teryt'] as String;
      if (code.length != 2 && code.length != 4) continue;
      final path = Path()..fillType = PathFillType.evenOdd;
      for (final polygon in feature['geometry']['coordinates'] as List) {
        for (final ring in polygon as List) {
          path.addPolygon([
            for (final point in ring as List)
              Offset(
                (point[0] as num).toDouble(),
                (point[1] as num).toDouble(),
              ),
          ], true);
        }
      }
      areas[code] = path;
    }
    return ImgwWarningAreas._(areas);
  }

  String? containingLocation({
    required double latitude,
    required double longitude,
    required Iterable<String> codes,
  }) {
    final point = Offset(longitude, latitude);
    // The overview polygons have simplified boundaries. Only assign the
    // location if a small buffer also fits entirely inside the same area.
    final buffer = Path()..addOval(_localBounds(point, 0.5));
    final candidates = codes.toSet().toList()
      ..sort((a, b) => b.length.compareTo(a.length));
    for (final code in candidates) {
      final area = _areas[code];
      if (area != null &&
          area.contains(point) &&
          Path.combine(
            PathOperation.difference,
            buffer,
            area,
          ).getBounds().isEmpty) {
        return code;
      }
    }
    return null;
  }

  static Rect _localBounds(Offset center, double radiusKm) {
    // Approximate a local circle in WGS84 degrees on the overview boundaries.
    const kmPerDegree = 111.2;
    return Rect.fromCenter(
      center: center,
      width: 2 * radiusKm / (kmPerDegree * math.cos(center.dy * math.pi / 180)),
      height: 2 * radiusKm / kmPerDegree,
    );
  }

  Set<String> withinRadius({
    required double latitude,
    required double longitude,
    required double radiusKm,
    required Iterable<String> codes,
  }) {
    final center = Offset(longitude, latitude);
    final bounds = _localBounds(center, radiusKm);
    final circle = Path()..addOval(bounds);
    return {
      for (final code in codes.toSet())
        if (_areas[code] case final area?)
          if (area.getBounds().overlaps(bounds) &&
              (area.contains(center) ||
                  !Path.combine(
                    PathOperation.intersect,
                    area,
                    circle,
                  ).getBounds().isEmpty))
            code,
    };
  }
}
