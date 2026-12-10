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

  Set<String> withinRadius({
    required double latitude,
    required double longitude,
    required double radiusKm,
    required Iterable<String> codes,
  }) {
    // Approximate a local circle in WGS84 degrees on the overview boundaries.
    const kmPerDegree = 111.2;
    final center = Offset(longitude, latitude);
    final bounds = Rect.fromCenter(
      center: center,
      width: 2 * radiusKm / (kmPerDegree * math.cos(latitude * math.pi / 180)),
      height: 2 * radiusKm / kmPerDegree,
    );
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
