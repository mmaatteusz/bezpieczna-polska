import 'package:bezpieczna_polska/map_interaction.dart';
import 'package:bezpieczna_polska/neptun.dart';
import 'package:bezpieczna_polska/ukraine.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maplibre_gl/maplibre_gl.dart';

class _CompassMapPlatform extends MapLibrePlatform {
  late OnPlatformViewCreatedCallback create;
  final updates = <CameraUpdate>[];

  @override
  Widget buildView(
    Map<String, dynamic> creationParams,
    OnPlatformViewCreatedCallback onPlatformViewCreated,
    Set<Factory<OneSequenceGestureRecognizer>>? gestureRecognizers,
  ) {
    create = onPlatformViewCreated;
    return const SizedBox.expand();
  }

  @override
  Future<bool?> animateCamera(CameraUpdate update, {Duration? duration}) async {
    updates.add(update);
    return true;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => Future<void>.value();
}

void main() {
  for (final (label, map) in const [
    ('NEPTUN', NeptunMap(data: null)),
    ('Ukraina', UkraineMap(data: null, online: false)),
  ]) {
    testWidgets('$label exposes the compass without the passenger layer', (
      tester,
    ) async {
      final createInstance = MapLibrePlatform.createInstance;
      MapLibrePlatform.createInstance = _CompassMapPlatform.new;
      addTearDown(() => MapLibrePlatform.createInstance = createInstance);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: SingleChildScrollView(child: map)),
        ),
      );
      expect(find.byTooltip('Ustaw mapę na północ'), findsOneWidget);
      expect(find.text('Loty na żywo'), findsNothing);
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets('compass resets bearing while retaining the camera position', (
    tester,
  ) async {
    final platform = _CompassMapPlatform();
    final createInstance = MapLibrePlatform.createInstance;
    MapLibrePlatform.createInstance = () => platform;
    addTearDown(() => MapLibrePlatform.createInstance = createInstance);
    MapLibreMapController? controller;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Stack(
            children: [
              MapLibreMap(
                initialCameraPosition: const CameraPosition(
                  target: LatLng(53.1, 18),
                  bearing: 90,
                  zoom: 8,
                ),
                onMapCreated: (map) => controller = map,
              ),
              MapNorthButton(controller: () => controller),
            ],
          ),
        ),
      ),
    );
    platform.create(0);
    await tester.pumpAndSettle();
    expect(controller, isNotNull);

    await tester.tap(find.byTooltip('Ustaw mapę na północ'));
    await tester.pumpAndSettle();

    expect(
      platform.updates.single.toJson(),
      CameraUpdate.bearingTo(0).toJson(),
    );
    await tester.pumpWidget(const SizedBox());
  });
}
