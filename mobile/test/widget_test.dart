import 'dart:async';
import 'dart:io';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:maplibre_gl/maplibre_gl.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:bezpieczna_polska/main.dart';
import 'package:bezpieczna_polska/model.dart';
import 'package:bezpieczna_polska/screens/dashboard_screen.dart';
import 'package:bezpieczna_polska/shelter_map.dart';

import 'model_test.dart' show data, response;
import 'official_map_warnings_test.dart' show notice, reply;
import 'start_alert_regression_test.dart' show warning;

// Only the native surface is substituted. Data parsing/cache have independent tests.
class TestMapPlatform extends MapLibrePlatform {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
  @override
  Widget buildView(
    Map<String, dynamic> creationParams,
    OnPlatformViewCreatedCallback onPlatformViewCreated,
    Set<Factory<OneSequenceGestureRecognizer>>? gestureRecognizers,
  ) => const SizedBox(key: ValueKey('native-map-surface'));
}

void main() {
  test(
    'national scope does not silently seed Kujawsko for locality selection',
    () {
      expect(localityRegionSeed('PL'), isNull);
      expect(localityRegionSeed('14'), '14');
    },
  );
  setUp(() {
    final original = MapLibrePlatform.createInstance;
    MapLibrePlatform.createInstance = () => TestMapPlatform();
    addTearDown(() => MapLibrePlatform.createInstance = original);
  });
  setUpAll(() async {
    for (final f in {
      'Roboto': 'Roboto-Regular.ttf',
      'MaterialIcons': 'MaterialIcons-Regular.otf',
    }.entries) {
      final loader = FontLoader(f.key);
      loader.addFont(
        Future.value(
          ByteData.sublistView(File('test/fonts/${f.value}').readAsBytesSync()),
        ),
      );
      await loader.load();
    }
  });
  testWidgets('startup preloads warnings before national data', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final local = Completer<http.Response>();
    final national = Completer<http.Response>();
    final nearby = Completer<http.Response>();
    final requests = <String>[];
    final repo = DataRepository(
      prefs,
      buildApi: 'https://test.example',
      client: MockClient((request) async {
        final path = request.url.path;
        if (request.url.host == 'komunikaty.tvp.pl') {
          requests.add('RSO');
          return reply(notice);
        }
        if (path == '/v1/snapshot') {
          final scope = request.url.queryParameters['regionId'];
          requests.add('$path:$scope');
          return scope == 'PL' ? national.future : local.future;
        }
        requests.add(path);
        if (path == '/v1/around') return nearby.future;
        return http.Response('{}', 503);
      }),
    );
    await repo.setPrimaryLocation(
      label: 'Bydgoszcz',
      latitude: 53.1,
      longitude: 18,
      regionId: '04',
    );
    await prefs.setString(repo.cacheKey('04'), jsonEncode(data()));

    await tester.pumpWidget(SafetyApp(repository: repo));
    await tester.pump();
    expect(
      requests,
      containsAll([
        '/v1/snapshot:04',
        '/v1/snapshot:PL',
        '/v1/around',
        '/v1/neptun',
        'RSO',
      ]),
    );
    DashboardScreen start() => tester.widget(find.byType(DashboardScreen));
    expect(start().snapshot?.data['serverTime'], data()['serverTime']);
    expect(start().online, isFalse);
    expect(national.isCompleted, isFalse);
    expect(
      repo.officialMapWarnings.cached().single.events.single.id,
      'RSO-123',
    );

    final loadedAt = DateTime.now().toUtc().toIso8601String();
    local.complete(response({...data(), 'serverTime': loadedAt}));
    await tester.pumpAndSettle();
    expect(start().snapshot?.data['serverTime'], loadedAt);
    expect(start().online, isTrue);
    expect(nearby.isCompleted, isFalse);

    await tester.tap(find.text('Mapa').last);
    await tester.pump();
    national.complete(
      response({...data(region: 'PL'), 'serverTime': loadedAt}),
    );
    nearby.complete(http.Response('{}', 503));
    await tester.pumpAndSettle();
    final map = tester.widget<ShelterMap>(find.byType(ShelterMap));
    expect(map.snapshot?.region, 'PL');
    expect(map.snapshot?.data['serverTime'], loadedAt);
    expect(requests.where((path) => path == '/v1/snapshot:PL'), hasLength(1));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets(
    'Alerts selects and remembers an area independently of the Home region',
    (tester) async {
      tester.view.physicalSize = const Size(390, 1050);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final liveNotice = warning(
        id: 'outside-region',
        title: 'Komunikat z Mazowsza',
        validTo: '2099-12-01T18:00:00Z',
        regions: ['14'],
      );
      liveNotice.data.addAll({
        'messageContext': 'UNKNOWN',
        'verification': 'UNVERIFIED',
        'officialWarning': false,
        'severity': 'INFORMATIONAL',
      });
      final exercise = warning(
        id: 'exercise',
        title: 'Ćwiczenia syren w Mazowieckiem',
        validTo: '2099-12-01T18:00:00Z',
        regions: ['14'],
      );
      exercise.data['messageContext'] = 'UNKNOWN';
      final nationalWarning = warning(
        id: 'nationwide',
        title: 'Komunikat ogólnopolski',
        validTo: '2099-12-01T18:00:00Z',
        regions: ['PL'],
      );
      final multiRegion = warning(
        id: 'across-regions',
        title: 'Komunikat dla Mazowsza i Pomorza',
        validTo: '2099-12-01T18:00:00Z',
        regions: ['14', '22'],
      );
      final repo = DataRepository(
        prefs,
        buildApi: 'https://test.example',
        client: MockClient((request) async {
          if (request.url.host != 'test.example' ||
              request.url.path != '/v1/snapshot') {
            return http.Response('{}', 503);
          }
          final requestedRegion = request.url.queryParameters['regionId']!;
          return response({
            ...data(region: requestedRegion),
            if (requestedRegion == 'PL')
              'events': [
                liveNotice.data,
                exercise.data,
                nationalWarning.data,
                multiRegion.data,
              ],
          });
        }),
      );
      await repo.setPrimaryLocation(
        label: 'Bydgoszcz',
        latitude: 53.1,
        longitude: 18,
        regionId: '04',
      );
      await tester.pumpWidget(SafetyApp(repository: repo));
      await tester.pumpAndSettle();
      expect(
        tester.widget<DashboardScreen>(find.byType(DashboardScreen)).region,
        '04',
      );

      await tester.tap(find.text('Alerty').last);
      await tester.pumpAndSettle();
      expect(find.text('Wybierz województwo'), findsOneWidget);
      expect(find.text('Komunikat z Mazowsza'), findsNothing);
      final mazowieckie = find.byKey(const ValueKey('alerts-pick-14'));
      await tester.ensureVisible(mazowieckie);
      await tester.tap(mazowieckie);
      await tester.pumpAndSettle();
      expect(find.text('Aktywne'), findsOneWidget);
      expect(
        find.text('Aktualność części źródeł niepotwierdzona'),
        findsOneWidget,
      );
      expect(find.text('Komunikat z Mazowsza'), findsOneWidget);
      expect(find.text('Ćwiczenia syren w Mazowieckiem'), findsNothing);
      expect(find.text('Komunikat ogólnopolski'), findsOneWidget);
      expect(find.text('Komunikat dla Mazowsza i Pomorza'), findsOneWidget);
      expect(repo.alertsRegion, '14');
      expect(repo.region, '04');

      await tester.tap(find.byKey(const ValueKey('alerts-change-region')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('alerts-pick-04')));
      await tester.pumpAndSettle();
      expect(find.text('Komunikat ogólnopolski'), findsOneWidget);
      expect(find.text('Komunikat z Mazowsza'), findsNothing);
      expect(find.text('Komunikat dla Mazowsza i Pomorza'), findsNothing);
      expect(repo.alertsRegion, '04');

      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(SafetyApp(repository: repo));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Alerty').last);
      await tester.pumpAndSettle();
      expect(find.text('Wybierz województwo'), findsNothing);
      expect(
        find.widgetWithText(OutlinedButton, 'Kujawsko-pomorskie'),
        findsOneWidget,
      );
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets('five-tab phone layout, focused home, map and deliberate SOS', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    SharedPreferences.setMockInitialValues({});
    final r = DataRepository(await SharedPreferences.getInstance());
    await tester.pumpWidget(SafetyApp(repository: r));
    await tester.pumpAndSettle();

    expect(find.text('Sytuacja teraz'), findsOneWidget);
    expect(find.text('Polska'), findsNothing);
    expect(find.text('Twoja okolica'), findsOneWidget);
    expect(find.text('Ustaw lokalizację'), findsOneWidget);
    expect(find.text('Bezpieczna Polska'), findsOneWidget);
    expect(find.text('Istotne zagrożenia'), findsNothing);
    expect(find.text('Źródła i aktualność'), findsNothing);
    expect(find.text('Diagnostyka źródeł'), findsNothing);
    expect(find.byType(NavigationDestination), findsNWidgets(5));

    expect(find.text('Otwórz mapę'), findsOneWidget);
    expect(find.text('Wszystkie alerty'), findsOneWidget);
    await tester.tap(find.text('Schronienia'));
    await tester.pumpAndSettle();
    expect(find.text('Punkty schronienia PSP'), findsOneWidget);
    expect(find.text('Znajdź najbliższe schronienie'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('Twoja okolica'), findsOneWidget);

    await tester.scrollUntilVisible(
      find.text('Sytuacja w kraju'),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(find.text('Sytuacja w kraju'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Polska'));
    await tester.tap(find.text('Polska'));
    await tester.pumpAndSettle();
    expect(find.text('Alerty'), findsWidgets);
    expect(find.widgetWithText(OutlinedButton, 'Cała Polska'), findsOneWidget);
    expect(find.text('Wybierz województwo'), findsNothing);
    await tester.tap(find.text('Start').last);
    await tester.pumpAndSettle();

    await tester.tap(find.text('Alerty').last);
    await tester.pumpAndSettle();
    expect(find.text('Wybierz województwo'), findsOneWidget);
    await tester.tap(find.text('Kujawsko-pomorskie'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Start').last);
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Polska'));
    await tester.tap(find.text('Polska'));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(OutlinedButton, 'Cała Polska'), findsOneWidget);
    expect(r.alertsRegion, '04');
    await tester.tap(find.text('Start').last);
    await tester.pumpAndSettle();

    await tester.ensureVisible(find.text('Otwórz mapę'));
    await tester.tap(find.text('Otwórz mapę'));
    await tester.pumpAndSettle();
    expect(find.byType(MapLibreMap), findsOneWidget);
    expect(find.byKey(const ValueKey('native-map-surface')), findsOneWidget);
    final layerBar = find.byKey(const ValueKey('map-layer-bar'));
    expect(layerBar, findsOneWidget);
    final layerChips = find.descendant(
      of: layerBar,
      matching: find.byType(FilterChip),
    );
    expect(layerChips, findsNWidgets(4));
    expect(
      tester.getTopLeft(layerBar).dy,
      lessThan(tester.getTopLeft(find.byType(MapLibreMap)).dy),
    );
    final imgwChip = find.descendant(
      of: layerBar,
      matching: find.widgetWithText(FilterChip, 'IMGW'),
    );
    await tester.tap(imgwChip);
    await tester.pumpAndSettle();
    expect(tester.widget<FilterChip>(imgwChip).selected, isFalse);
    final alertsChip = find.descendant(
      of: layerBar,
      matching: find.widgetWithText(FilterChip, 'Alerty'),
    );
    expect(tester.widget<FilterChip>(alertsChip).selected, isTrue);
    await tester.tap(imgwChip);
    await tester.pumpAndSettle();
    expect(tester.widget<FilterChip>(imgwChip).selected, isTrue);
    expect(find.byTooltip('Opcje mapy'), findsOneWidget);
    expect(find.byTooltip('Wróć do wybranej miejscowości'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('map-legend')),
      findsNothing,
      reason:
          'Legenda ma się pojawiać tylko wtedy, gdy bieżący kadr faktycznie zawiera oznaczenia.',
    );

    await tester.tap(find.byTooltip('Opcje mapy'));
    await tester.pumpAndSettle();
    expect(find.text('Mapy zewnętrzne'), findsOneWidget);
    expect(find.text('Monitoring GNSS / GPS RTGMS'), findsOneWidget);
    expect(find.textContaining('zewnętrzną mapę'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    await tester.tap(find.text('Więcej').last);
    await tester.pumpAndSettle();
    expect(find.text('Stopnie alarmowe'), findsOneWidget);
    expect(find.text('Schronienia'), findsOneWidget);
    expect(find.text('NEPTUN'), findsOneWidget);
    expect(find.text('Obserwowane miejsca'), findsOneWidget);
    expect(
      find.byType(MapLibreMap, skipOffstage: false),
      findsOneWidget,
      reason: 'Visited tabs must stay mounted instead of being torn down.',
    );

    await tester.tap(find.widgetWithText(NavigationDestination, 'Energia'));
    await tester.pumpAndSettle();
    expect(find.text('Bilans mocy Polski'), findsOneWidget);
    expect(find.text('Dane PSE są chwilowo niedostępne.'), findsOneWidget);

    for (final label in ['Start', 'Alerty', 'Mapa', 'Więcej']) {
      await tester.tap(find.text(label).last);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    }

    await tester.tap(find.text('Schronienia'));
    await tester.pumpAndSettle();
    expect(
      find.text('Brak zweryfikowanego pakietu schronienia'),
      findsOneWidget,
    );
    await tester.pageBack();
    await tester.pumpAndSettle();

    await tester.tap(find.text('112 • Numer alarmowy'));
    await tester.pumpAndSettle();
    expect(find.text('Otworzyć telefon z numerem 112?'), findsOneWidget);
    await tester.tap(find.text('Anuluj'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'configured locality card scrolls to warnings instead of reopening picker',
    (tester) async {
      tester.view.physicalSize = const Size(390, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      SharedPreferences.setMockInitialValues({
        'region': '04',
        'primary_location_label': 'Bydgoszcz',
        'primary_location_latitude': 53.1235,
        'primary_location_longitude': 18.0084,
      });
      final r = DataRepository(await SharedPreferences.getInstance());
      await tester.pumpWidget(SafetyApp(repository: r));
      await tester.pumpAndSettle();

      expect(find.text('Ustaw lokalizację'), findsNothing);
      final warnings = find.text('Istotne zagrożenia');
      final before = tester.getTopLeft(warnings).dy;

      await tester.tap(find.text('Twoja okolica'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      expect(find.text('Wybierz swoją okolicę'), findsNothing);
      expect(tester.getTopLeft(warnings).dy, lessThan(before));
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'Start shortcuts stay reachable at 200 percent on a narrow phone',
    (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      SharedPreferences.setMockInitialValues({
        'region': '04',
        'primary_location_label': 'Aleksandrów Kujawski',
        'primary_location_latitude': 52.87,
        'primary_location_longitude': 18.7,
      });
      final repo = DataRepository(await SharedPreferences.getInstance());
      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(textScaler: TextScaler.linear(2)),
            child: Home(repository: repo, onTheme: () {}),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Twoja okolica'));
      await tester.pumpAndSettle();
      expect(find.text('Istotne zagrożenia').hitTestable(), findsOneWidget);
      for (final label in ['Otwórz mapę', 'Schronienia', 'Wszystkie alerty']) {
        final action = find.text(label);
        await tester.scrollUntilVisible(
          action,
          150,
          scrollable: find.byType(Scrollable).first,
        );
        expect(action.hitTestable(), findsOneWidget);
      }
      await tester.tap(find.text('Schronienia'));
      await tester.pumpAndSettle();
      expect(find.text('Punkty schronienia PSP'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets('200 percent font on phone does not overflow status', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    SharedPreferences.setMockInitialValues({});
    final r = DataRepository(await SharedPreferences.getInstance());
    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(textScaler: TextScaler.linear(2)),
          child: Home(repository: r, onTheme: () {}),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'normal settings hide server input; Developer Settings contain the override',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final r = DataRepository(
        await SharedPreferences.getInstance(),
        developerSettingsEnabled: true,
      );
      await tester.pumpWidget(SafetyApp(repository: r));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Ustawienia'));
      await tester.pumpAndSettle();
      expect(find.byType(TextField), findsNothing);
      expect(find.text('Diagnostyka źródeł'), findsOneWidget);
      await tester.tap(find.text('Developer Settings'));
      await tester.pumpAndSettle();
      expect(find.text('Backend URL (HTTPS)'), findsOneWidget);
      await tester.tap(find.text('Anuluj'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'fresh installation connects automatically using build configuration',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      var requests = 0;
      final now = DateTime.now().toUtc();
      final status = {
        'displayText': 'Brak wystarczających aktualnych danych',
        'hazardLevel': 'UNKNOWN',
        'validUntil': now.add(const Duration(minutes: 1)).toIso8601String(),
      };
      final r = DataRepository(
        await SharedPreferences.getInstance(),
        buildApi: 'https://build.example',
        developerSettingsEnabled: false,
        client: MockClient((request) async {
          requests++;
          expect(request.url.host, 'build.example');
          return http.Response(
            jsonEncode({
              'schemaVersion': 1,
              'regionId': request.url.queryParameters['regionId'] ?? 'PL',
              'serverTime': now.toIso8601String(),
              'status': status,
              'nationalStatus': status,
              'events': [],
              'sources': [],
            }),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }),
      );
      await tester.pumpWidget(SafetyApp(repository: r));
      await tester.pumpAndSettle();
      expect(requests, greaterThanOrEqualTo(2));
      expect(find.text('Ustaw lokalizację'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('Sytuacja w kraju'),
        300,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(find.text('Sytuacja w kraju'));
      await tester.pumpAndSettle();
      expect(
        find.text('Brak wystarczających aktualnych danych'),
        findsOneWidget,
      );
      await tester.tap(find.byTooltip('Ustawienia'));
      await tester.pumpAndSettle();
      expect(find.text('Developer Settings'), findsNothing);
      expect(find.byType(TextField), findsNothing);
      await tester.pumpWidget(const SizedBox());
    },
  );
}
