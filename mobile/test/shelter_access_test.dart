import 'package:bezpieczna_polska/model.dart';
import 'package:bezpieczna_polska/offline_packages.dart';
import 'package:bezpieczna_polska/shelter_panel.dart';
import 'package:bezpieczna_polska/shelters.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'offline_packages_test.dart' show package, shelter;

class _PositionSource extends GeolocatorPlatform {
  bool enabled = true;

  @override
  Future<bool> isLocationServiceEnabled() async => enabled;
  @override
  Future<LocationPermission> checkPermission() async =>
      LocationPermission.whileInUse;
  @override
  Future<Position> getCurrentPosition({
    LocationSettings? locationSettings,
  }) async => Position(
    longitude: 18.01,
    latitude: 53.12,
    timestamp: DateTime.now(),
    accuracy: 3,
    altitude: 0,
    altitudeAccuracy: 0,
    heading: 0,
    headingAccuracy: 0,
    speed: 0,
    speedAccuracy: 0,
  );
}

Future<void> tapAndWait(WidgetTester tester, Finder target) async {
  await Scrollable.ensureVisible(tester.element(target), alignment: 0.5);
  await tester.pump();
  await tester.tap(target);
  // Offline packages are read from real files, outside the fake widget clock.
  for (var i = 0; i < 50; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump();
    if (find.byType(LinearProgressIndicator).evaluate().isEmpty &&
        find.byType(CircularProgressIndicator).evaluate().isEmpty) {
      await tester.pumpAndSettle();
      return;
    }
  }
  fail('Search did not finish');
}

void main() {
  test('area label keeps distinct places without repeating a city', () {
    expect(ShelterPoint.parse(shelter()).areaLabel, isEmpty);
    final data = shelter()
      ..['address'] = 'ul. Testowa 1'
      ..['county'] = ' BYDGOSZCZ ';
    expect(ShelterPoint.parse(data).areaLabel, 'Bydgoszcz');
    data['municipality'] = 'Osielsko';
    data['county'] = 'powiat bydgoski';
    expect(ShelterPoint.parse(data).areaLabel, 'Osielsko • powiat bydgoski');
    data['address'] = 'ul. Testowa 1, Osielsko';
    expect(ShelterPoint.parse(data).areaLabel, 'powiat bydgoski');
  });

  test(
    'geographical direction is relative to the query, with no direction at zero',
    () {
      NearestShelter at(int distance) => NearestShelter.parse({
        'point': shelter(),
        'distanceMeters': distance,
      });
      final result = at(100);
      expect(result.directionFrom(53.120, 18.011), 'północ');
      expect(result.directionFrom(53.121, 18.010), 'wschód');
      expect(result.directionFrom(53.122, 18.011), 'południe');
      expect(result.directionFrom(53.121, 18.012), 'zachód');
      expect(result.directionFrom(53.120, 18.012), 'północny zachód');
      expect(result.directionFrom(53.121, 18.011), isNull);
      expect(at(0).directionFrom(53.121001, 18.011), isNull);
    },
  );

  testWidgets(
    'explicit offline search, copied destination and online fallback are distinct',
    (tester) async {
      tester.view.physicalSize = const Size(360, 720);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final original = GeolocatorPlatform.instance;
      final gps = _PositionSource();
      GeolocatorPlatform.instance = gps;
      addTearDown(() => GeolocatorPlatform.instance = original);

      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      await tester.runAsync(() => OfflinePackageStore(prefs).commit(package()));
      final requests = <String>[];
      final links = <Uri>[];
      final repo = DataRepository(
        prefs,
        buildApi: 'https://test.example',
        client: MockClient((req) async {
          requests.add(req.url.path);
          return http.Response('{}', 503);
        }),
      );
      String? copied;
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') copied = call.arguments['text'];
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: MediaQuery(
              data: const MediaQueryData(textScaler: TextScaler.linear(2)),
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(16),
                child: ShelterPanel(
                  repository: repo,
                  region: '04',
                  initial: null,
                  online: true,
                  openLink: (url) async => links.add(Uri.parse(url)),
                ),
              ),
            ),
          ),
        ),
      );
      final offline = find.text('Szukaj tylko w pakiecie offline');
      final near = find.text('Znajdź najbliższe schronienie');
      await tapAndWait(tester, offline);
      await tester.enterText(find.byType(TextField), 'Bydgoszcz');
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pumpAndSettle();
      await tapAndWait(tester, find.text('Szukaj punktów'));
      expect(find.text('Wyszukiwanie: Bydgoszcz'), findsOneWidget);
      expect(find.text('Współrzędne i trasa'), findsOneWidget);
      await tapAndWait(tester, near);
      expect(
        find.textContaining('w linii prostej · północny wschód'),
        findsOneWidget,
      );
      expect(find.textContaining('Tylko punkty z pakietu'), findsOneWidget);
      expect(find.text('Dostępność nieustalona'), findsWidgets);
      expect(find.text('Bydgoszcz • Bydgoszcz'), findsNothing);
      expect(find.text('53.121000, 18.011000'), findsOneWidget);
      await tapAndWait(tester, find.byTooltip('Kopiuj współrzędne punktu'));
      expect(copied, '53.121000, 18.011000');
      expect(links, isEmpty);
      expect(requests, isEmpty);
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      await tapAndWait(tester, find.text('Pieszo'));
      await tapAndWait(tester, find.text('Autem'));
      expect(links.map((uri) => uri.queryParameters['travelmode']), [
        'walking',
        'driving',
      ]);
      for (final link in links) {
        expect(link.queryParameters['destination'], '53.121,18.011');
        expect(link.queryParameters, isNot(contains('origin')));
      }

      gps.enabled = false;
      await tapAndWait(tester, near);
      expect(find.textContaining('Włącz lokalizację'), findsOneWidget);
      expect(find.textContaining('w linii prostej ·'), findsNothing);
      expect(requests, isEmpty);
      gps.enabled = true;
      await tapAndWait(tester, offline);
      await tapAndWait(tester, near);
      expect(requests, ['/v1/shelters/nearest']);
      expect(find.textContaining('Tylko punkty z pakietu'), findsOneWidget);
      expect(find.textContaining('Współrzędnych nie wysłano'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
}
