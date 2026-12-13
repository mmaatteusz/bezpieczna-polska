import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:maplibre_gl/maplibre_gl.dart';

class MapNorthButton extends StatelessWidget {
  final MapLibreMapController? Function() controller;

  const MapNorthButton({super.key, required this.controller});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: scheme.surfaceContainerLowest,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(10),
        side: BorderSide(color: scheme.outlineVariant),
      ),
      clipBehavior: Clip.antiAlias,
      child: IconButton(
        tooltip: 'Ustaw mapę na północ',
        icon: const Icon(Icons.explore_outlined),
        onPressed: () async {
          await controller()?.animateCamera(CameraUpdate.bearingTo(0));
        },
      ),
    );
  }
}

/// Lets an embedded native map win the gesture arena against surrounding
/// scroll views. Without this, vertical and diagonal drags can feel sticky.
Set<Factory<OneSequenceGestureRecognizer>> mapGestureRecognizers() =>
    <Factory<OneSequenceGestureRecognizer>>{
      Factory<EagerGestureRecognizer>(EagerGestureRecognizer.new),
    };

String shelterNavigationUrl({
  required double latitude,
  required double longitude,
  bool walking = false,
}) {
  if (!latitude.isFinite ||
      !longitude.isFinite ||
      latitude < -90 ||
      latitude > 90 ||
      longitude < -180 ||
      longitude > 180) {
    throw ArgumentError('Niepoprawne współrzędne schronienia');
  }
  return Uri.https('www.google.com', '/maps/dir/', {
    'api': '1',
    'destination': '$latitude,$longitude',
    'travelmode': walking ? 'walking' : 'driving',
    'dir_action': 'navigate',
  }).toString();
}
