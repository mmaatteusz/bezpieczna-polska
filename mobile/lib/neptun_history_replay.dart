import 'dart:math' as math;

import 'package:maplibre_gl/maplibre_gl.dart';

class NeptunHistoryObservation {
  final LatLng point;
  final DateTime observedAt;
  final num precisionKm;

  const NeptunHistoryObservation(this.point, this.observedAt, this.precisionKm);

  static List<NeptunHistoryObservation> fromTrack(Map<String, dynamic> track) =>
      [
        for (final observation in (track['observations'] as List).cast<Map>())
          if (observation['latitude'] case final num latitude)
            NeptunHistoryObservation(
              LatLng(
                latitude.toDouble(),
                (observation['longitude'] as num).toDouble(),
              ),
              DateTime.parse(observation['observedAt'] as String),
              observation['precisionKm'] as num,
            ),
      ];

  double? directionFrom(NeptunHistoryObservation previous) {
    if (!observedAt.isAfter(previous.observedAt) || point == previous.point) {
      return null;
    }
    const radians = math.pi / 180;
    final start = previous.point.latitude * radians;
    final end = point.latitude * radians;
    final delta = (point.longitude - previous.point.longitude) * radians;
    final y = math.sin(delta) * math.cos(end);
    final x =
        math.cos(start) * math.sin(end) -
        math.sin(start) * math.cos(end) * math.cos(delta);
    if (x.abs() + y.abs() < 1e-12) return null;
    return (math.atan2(y, x) / radians) % 360;
  }
}
