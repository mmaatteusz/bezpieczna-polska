import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:bezpieczna_polska/main.dart';
import 'package:bezpieczna_polska/imgw_warning_areas.dart';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:bezpieczna_polska/model.dart';
import 'package:bezpieczna_polska/screens/dashboard_screen.dart';

import 'start_alert_regression_test.dart' show warning;

Snapshot snapshot(DateTime now, {String state = 'HEALTHY', int age = 0}) =>
    Snapshot.parse(
      jsonEncode({
        'schemaVersion': 1,
        'regionId': '04',
        'serverTime': now.toIso8601String(),
        'status': {
          'hazardLevel': 'NO_ACTIVE_WARNINGS',
          'displayText': 'Brak ostrzeżeń',
          'validUntil': now.add(const Duration(minutes: 1)).toIso8601String(),
        },
        'nationalStatus': {
          'hazardLevel': 'NO_ACTIVE_WARNINGS',
          'displayText': 'Brak ostrzeżeń',
          'validUntil': now.add(const Duration(minutes: 1)).toIso8601String(),
        },
        'sources': [
          {
            'id': 'RSO',
            'name': 'RSO',
            'url': 'https://example.org',
            'sourceClass': 'STATUS',
            'state': state,
            'maxAgeSeconds': 60,
            'lastSuccess': now
                .subtract(Duration(seconds: age))
                .toIso8601String(),
          },
        ],
        'events': [],
      }),
    );

AroundResult around(
  DateTime now, {
  bool offline = false,
  List<SafetyEvent> events = const [],
  List<SafetyEvent> nearby = const [],
}) => AroundResult.parse({
  'schemaVersion': 1,
  'serverTime': now.toIso8601String(),
  if (offline) 'offlineSnapshotTimestamp': now.toIso8601String(),
  'query': {
    'latitude': 53.1,
    'longitude': 18.0,
    'radiusKm': 20,
    'regionId': '04',
  },
  'nearbyEvents': [
    for (final event in nearby)
      {'relevance': 'NEARBY', 'distanceMeters': 7000, 'event': event.data},
  ],
  'regionalEvents': events
      .map((e) => {'relevance': 'REGION_RELEVANT', 'event': e.data})
      .toList(),
  'nearestShelters': {'items': []},
  'coverage': {
    'spatial': 'PARTIAL_GEOMETRY_ONLY',
    'regional': 'EXPLICIT_NATIONAL_OR_PROVINCE_SCOPE_ONLY',
    'statement': 'Ograniczony zakres',
  },
});

void main() {
  test('successful snapshot cannot mask broken or aged warning sources', () {
    final now = DateTime.now();
    expect(dashboardSourcesFresh(snapshot(now), '04', now), isTrue);
    expect(
      dashboardSourcesFresh(snapshot(now, state: 'BROKEN'), '04', now),
      isFalse,
    );
    expect(dashboardSourcesFresh(snapshot(now, age: 61), '04', now), isFalse);
    final empty = snapshot(now)..data['sources'] = [];
    expect(dashboardSourcesFresh(empty, '04', now), isFalse);
  });
  test('offline and expired locality data cannot acquire fresh status', () {
    final now = DateTime.now();
    expect(dashboardAroundFresh(around(now), now), isTrue);
    expect(dashboardAroundFresh(around(now, offline: true), now), isFalse);
    expect(
      dashboardAroundFresh(
        around(now.subtract(const Duration(minutes: 2))),
        now,
      ),
      isFalse,
    );
  });
  testWidgets('Start shows progress until the situation check finishes', (
    tester,
  ) async {
    final now = DateTime.now();
    final saved = snapshot(now.subtract(const Duration(hours: 1)));
    Future<void> show({
      required bool loading,
      required bool online,
      AroundResult? localityAround,
    }) => tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: DashboardScreen(
            snapshot: saved,
            events: const [],
            localityAround: localityAround,
            offlinePackage: null,
            online: online,
            loading: loading,
            backgroundSync: true,
            region: '04',
            localityLabel: 'Bydgoszcz',
            error: null,
            onRefresh: () async {},
            onChooseLocality: () {},
            onOpenAlerts: () {},
            onOpenSecurityLevels: () {},
            onOpenEvent: (_) {},
          ),
        ),
      ),
    );

    await show(loading: true, online: false);
    expect(find.text('SPRAWDZAMY SYTUACJĘ'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.text('BRAK ŚWIEŻEJ OCENY'), findsNothing);

    await show(loading: false, online: false);
    expect(find.text('BRAK ŚWIEŻEJ OCENY'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);

    await show(loading: true, online: true, localityAround: around(now));
    expect(find.text('SPRAWDZAMY SYTUACJĘ'), findsOneWidget);
    expect(find.text('BRAK KOMUNIKATÓW W DOSTĘPNYCH DANYCH'), findsNothing);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
  });
  testWidgets('a fresh local read cannot conceal missing warning data', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 1800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final now = DateTime.now();
    Future<void> show(Snapshot data, {List<SafetyEvent> events = const []}) =>
        tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: DashboardScreen(
                snapshot: data,
                events: events,
                localityAround: around(now, events: events),
                offlinePackage: null,
                online: true,
                loading: false,
                backgroundSync: false,
                region: '04',
                localityLabel: 'Bydgoszcz',
                error: null,
                onRefresh: () async {},
                onChooseLocality: () {},
                onOpenAlerts: () {},
                onOpenSecurityLevels: () {},
                onOpenEvent: (_) {},
              ),
            ),
          ),
        );
    final empty = find.text('BRAK KOMUNIKATÓW W DOSTĘPNYCH DANYCH');
    final broken = snapshot(now, state: 'BROKEN');
    for (final data in [
      broken,
      snapshot(now, age: 61),
      snapshot(now)..data['sources'] = [],
      snapshot(now.subtract(const Duration(minutes: 2))),
    ]) {
      await show(data);
      expect(empty, findsNothing);
      expect(find.text('BRAK ŚWIEŻEJ OCENY'), findsOneWidget);
      expect(find.text('Ograniczone dane źródeł'), findsOneWidget);
      expect(find.textContaining('Brak istotnych aktywnych'), findsNothing);
    }

    await tester.tap(find.text('Sytuacja w kraju'));
    await tester.pumpAndSettle();
    expect(find.text('BRAK AKTYWNYCH OSTRZEŻEŃ'), findsNothing);
    expect(find.text('BRAK ŚWIEŻEJ OCENY'), findsNWidgets(2));

    final critical = warning(
      id: 'local',
      validTo: now.add(const Duration(hours: 1)).toIso8601String(),
    )..data['severity'] = 'CRITICAL';
    await show(broken, events: [critical]);
    expect(find.text('POWAŻNE ZAGROŻENIE'), findsOneWidget);
    expect(find.text(critical.title), findsOneWidget);
    expect(find.text('Ograniczone dane źródeł'), findsOneWidget);

    final healthy = snapshot(now);
    // A failed regional feed outside our scope affects only the country.
    (healthy.data['sources'] as List).add({
      ...broken.data['sources'].first as Map,
      'regionId': '14',
    });
    await show(healthy);
    expect(empty, findsOneWidget);
    expect(find.text('BRAK AKTYWNYCH OSTRZEŻEŃ'), findsNothing);
    expect(find.text('BRAK ŚWIEŻEJ OCENY'), findsOneWidget);
    await show(snapshot(now));
    expect(find.text('BRAK AKTYWNYCH OSTRZEŻEŃ'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
  testWidgets('periodic Start refresh fetches locality again', (tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    SharedPreferences.setMockInitialValues({});
    var localRequests = 0;
    final repo = DataRepository(
      await SharedPreferences.getInstance(),
      buildApi: 'https://test.example',
      client: MockClient((request) async {
        final now = DateTime.now();
        if (request.url.path.endsWith('/v1/around')) {
          localRequests++;
          return http.Response(
            jsonEncode(around(now).data),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }
        if (request.url.path.endsWith('/v1/snapshot')) {
          return http.Response(
            jsonEncode(snapshot(now).data),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }
        return http.Response('{}', 503);
      }),
    );
    await repo.setPrimaryLocation(
      label: 'Bydgoszcz',
      latitude: 53.1,
      longitude: 18.0,
      regionId: '04',
    );
    await tester.pumpWidget(SafetyApp(repository: repo));
    await tester.pumpAndSettle();
    expect(localRequests, 1);
    await tester.pump(const Duration(minutes: 1));
    await tester.pumpAndSettle();
    expect(localRequests, 2);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets(
    'local warning overrides empty province status and caps list at three',
    (tester) async {
      tester.view.physicalSize = const Size(500, 2600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final now = DateTime.now();
      final local = List.generate(
        4,
        (i) => warning(
          id: 'local-$i',
          title: 'Lokalny komunikat $i',
          description: 'Treść $i',
          validTo: '2099-01-01T00:00:00Z',
        ),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: DashboardScreen(
              snapshot: snapshot(now),
              events: [
                warning(
                  id: 'unrelated',
                  title: 'Odległy komunikat',
                  validTo: '2099-01-01T00:00:00Z',
                ),
              ],
              localityAround: around(now, events: local),
              offlinePackage: null,
              online: true,
              loading: false,
              backgroundSync: false,
              region: '04',
              localityLabel: 'Bydgoszcz',
              error: null,
              onRefresh: () async {},
              onChooseLocality: () {},
              onOpenAlerts: () {},
              onOpenSecurityLevels: () {},
              onOpenEvent: (_) {},
            ),
          ),
        ),
      );
      expect(find.text('OSTRZEŻENIA'), findsOneWidget);
      expect(find.text('Odległy komunikat'), findsNothing);
      expect(find.textContaining('Lokalny komunikat'), findsNWidgets(3));
      expect(find.text('SPOKOJNIE'), findsNothing);
      expect(find.text('Polska'), findsNothing);
      expect(find.text('Sytuacja w kraju'), findsOneWidget);
      await tester.tap(find.text('Sytuacja w kraju'));
      await tester.pumpAndSettle();
      expect(find.text('Polska'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Start resolves county IMGW coverage and distinguishes upcoming warnings',
    (tester) async {
      tester.view.physicalSize = const Size(440, 1500);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final now = DateTime.now();
      final before = now.subtract(const Duration(hours: 1));
      final next = now.add(const Duration(hours: 1));
      final later = now.add(const Duration(hours: 2));
      SafetyEvent imgw(
        String title,
        String code,
        DateTime start,
        DateTime end,
      ) =>
          warning(
              id: code,
              title: title,
              sourceId: 'IMGW_METEO',
              sourceName: 'IMGW',
              validTo: end.toIso8601String(),
            )
            ..data.addAll({
              'areaPrecision': 'PROVINCE_SUBSET',
              'locationText': 'TERYT: $code',
              'lifecycle': start.isAfter(now) ? 'SCHEDULED' : 'ACTIVE',
              'validFrom': start.toIso8601String(),
            });
      final local = imgw('Marznące opady w mieście', '0461', before, next);
      final neighbouring = imgw(
        'Śnieg w powiecie bydgoskim',
        '0403',
        before,
        next,
      );
      final away = imgw('Wiatr poza promieniem', '0406', before, next);
      final expired = imgw('Zakończone opady', '0461', before, now);
      expired.data['id'] = 'expired-city';
      final scheduled = imgw('Zapowiedź opadów śniegu', '0414', next, later);
      final current = Snapshot.parse(
        jsonEncode({
          ...snapshot(now).data,
          'events': [
            local,
            neighbouring,
            away,
            expired,
            scheduled,
          ].map((event) => event.data).toList(),
        }),
      );
      String? opened;
      await tester.runAsync(() async {
        await ImgwWarningAreas.load;
      });
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: DashboardScreen(
              snapshot: current,
              events: current.alertEvents,
              localityAround: around(now),
              offlinePackage: null,
              online: true,
              loading: false,
              backgroundSync: false,
              region: '04',
              localityLabel: 'Bydgoszcz',
              localityCoordinates: (latitude: 53.1235, longitude: 18.0084),
              error: null,
              onRefresh: () async {},
              onChooseLocality: () {},
              onOpenAlerts: () {},
              onOpenSecurityLevels: () {},
              onOpenEvent: (event) => opened = event.id,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pumpAndSettle();
      expect(find.text('Aktywne komunikaty: 2'), findsOneWidget);
      expect(find.text(local.title), findsOneWidget);
      expect(find.text(neighbouring.title), findsOneWidget);
      expect(find.text(away.title), findsNothing);
      expect(find.text(expired.title), findsNothing);
      expect(find.text('Zapowiedziane w województwie'), findsOneWidget);
      expect(
        find.text(
          'Od ${stamp(scheduled.data['validFrom'])} do ${stamp(scheduled.data['validTo'])}',
        ),
        findsOneWidget,
      );
      await tester.tap(find.text(scheduled.title));
      expect(opened, scheduled.id);
    },
  );

  testWidgets('Only spatially matched RSO notices appear on Start', (
    tester,
  ) async {
    final now = DateTime.now();
    SafetyEvent notice(String id, String title) =>
        warning(id: id, title: title, validTo: '2099-01-01T00:00:00Z')
          ..data.addAll({
            'messageContext': 'UNKNOWN',
            'officialWarning': false,
            'verification': 'UNVERIFIED',
            'severity': 'NORMAL',
            'latitude': 53.094,
            'longitude': 17.909,
          });
    final matched = notice('noise', 'UWAGA HAŁAS');
    final regional = notice('anchor', 'Tylko znacznik wojewódzki');
    final training = notice('training', 'Trening syren');
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: DashboardScreen(
            snapshot: snapshot(now),
            events: const [],
            localityAround: around(
              now,
              events: [regional],
              nearby: [matched, training],
            ),
            offlinePackage: null,
            online: true,
            loading: false,
            backgroundSync: false,
            region: '04',
            localityLabel: 'Bydgoszcz',
            error: null,
            onRefresh: () async {},
            onChooseLocality: () {},
            onOpenAlerts: () {},
            onOpenSecurityLevels: () {},
            onOpenEvent: (_) {},
          ),
        ),
      ),
    );
    expect(find.text('KOMUNIKATY Z OKOLICY'), findsOneWidget);
    expect(find.text('Komunikaty RSO w promieniu 20 km: 1'), findsOneWidget);
    await tester.scrollUntilVisible(find.text('UWAGA HAŁAS'), 200);
    expect(find.text('Komunikat RSO · Niezweryfikowany'), findsOneWidget);
    expect(find.text('Tylko znacznik wojewódzki'), findsNothing);
    expect(find.text('Trening syren'), findsNothing);
    expect(find.text('OSTRZEŻENIA'), findsNothing);
  });
}
