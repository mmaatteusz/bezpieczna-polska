import 'dart:io';
import 'dart:convert';
import 'dart:math' show Point;
import 'dart:ui' as ui;

import 'package:bezpieczna_polska/model.dart';
import 'package:bezpieczna_polska/neptun.dart';
import 'package:bezpieczna_polska/neptun_markers.dart'
    show neptunGroupType, neptunMarkerGroups;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

Map<String, dynamic> fixture(DateTime now) {
  final ended = now.subtract(const Duration(hours: 48));
  final started = ended.subtract(const Duration(hours: 2));
  return {
    'schemaVersion': 2,
    'mode': 'LIVE_AND_HISTORY',
    'serverTime': now.toIso8601String(),
    'safetyDelayHours': 24,
    'minimumPublishedPrecisionKm': 10,
    'coverage': 'CURATED_HISTORY',
    'sourceHealth': null,
    'live': {
      'state': 'LIVE',
      'sourceUrl': 'https://neptun.in.ua/',
      'sourceName': 'NEPTUN',
      'lastSuccessfulSyncAt': now.toIso8601String(),
      'sourceServerTime': now.toIso8601String(),
      'validUntil': now.add(const Duration(minutes: 2)).toIso8601String(),
      'attribution': 'Dane live: NEPTUN — neptun.in.ua',
      'disclaimer': 'coarse live only',
      'threats': [
        {
          'id': 'trk-live-1',
          'type': 'fpv',
          'title': 'FPV / dron',
          'region': 'Obwód testowy',
          'confidenceLevel': 'high',
          'sourceCount': 3,
          'count': 1,
          'updatedAt': now.toIso8601String(),
          'status': 'active',
          'advisory': false,
          'areaOnly': false,
          'latitude': 49.1,
          'longitude': 31.2,
          'precisionKm': 10,
          'sourceUrl': 'https://neptun.in.ua/',
        },
      ],
      'map': {
        'type': 'FeatureCollection',
        'features': [
          {
            'type': 'Feature',
            'id': 'NEPTUN-LIVE-trk-live-1',
            'geometry': {
              'type': 'Point',
              'coordinates': [31.2, 49.1],
            },
            'properties': {
              'threatId': 'trk-live-1',
              'type': 'fpv',
              'live': true,
              'coarse': true,
            },
          },
        ],
      },
    },
    'disclaimer': 'history only',
    'tracks': [
      {
        'id': 'NEPTUN-fixture',
        'title': 'Historyczny ślad testowy',
        'description': 'Syntetyczny fixture.',
        'objectType': 'AIR_OBJECT',
        'lifecycle': 'ENDED',
        'verification': 'PROBABLE',
        'startedAt': started.toIso8601String(),
        'endedAt': ended.toIso8601String(),
        'directionText': 'zachód → wschód',
        'revision': 1,
        'reviewed': true,
        'observations': [
          {
            'id': 'obs-1',
            'observedAt': started
                .add(const Duration(minutes: 15))
                .toIso8601String(),
            'latitude': 52.1,
            'longitude': 21.0,
            'precisionKm': 20,
            'locationText': 'obszar A',
            'verification': 'PROBABLE',
            'source': {
              'id': 'OSINT-A',
              'name': 'Źródło testowe A',
              'url': 'https://example.com/a',
              'tier': 3,
              'origin': 'OSINT',
            },
            'note': null,
            'correction': null,
          },
          {
            'id': 'obs-2',
            'observedAt': ended
                .subtract(const Duration(minutes: 10))
                .toIso8601String(),
            'latitude': 52.5,
            'longitude': 21.4,
            'precisionKm': 25,
            'locationText': 'obszar B',
            'verification': 'PROBABLE',
            'source': {
              'id': 'OSINT-B',
              'name': 'Źródło testowe B',
              'url': 'https://example.com/b',
              'tier': 3,
              'origin': 'OSINT',
            },
            'note': null,
            'correction': null,
          },
        ],
      },
    ],
    'map': {
      'type': 'FeatureCollection',
      'features': [
        {
          'type': 'Feature',
          'id': 'NEPTUN-fixture',
          'geometry': {
            'type': 'LineString',
            'coordinates': [
              [21.0, 52.1],
              [21.4, 52.5],
            ],
          },
          'properties': {
            'trackId': 'NEPTUN-fixture',
            'title': 'Historyczny ślad testowy',
            'objectType': 'AIR_OBJECT',
            'verification': 'PROBABLE',
            'endedAt': ended.toIso8601String(),
            'directionText': 'zachód → wschód',
            'observationCount': 2,
            'historicalOnly': true,
          },
        },
      ],
    },
  };
}

http.Response jsonResponse(Object value, int status) => http.Response.bytes(
  utf8.encode(jsonEncode(value)),
  status,
  headers: const {'content-type': 'application/json; charset=utf-8'},
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('NEPTUN keeps geographic labels readable above warning fills', () {
    expect(
      neptunBasemapLabelAnchor([
        'background',
        'water',
        'road_name',
        'place_city',
      ]),
      'road_name',
    );
    expect(neptunBasemapLabelAnchor(['background', 'water']), isNull);
    final source = File('lib/neptun.dart').readAsStringSync();
    expect(source, contains('styles/dark'));
    expect(source, contains('NEPTUN_MAP_STYLE_URL'));
    expect(source, contains('styleString: neptunBasemapStyle'));
    expect(source, isNot(contains("id == 'place_state'")));
    expect(source, isNot(contains("['get', 'name:pl']")));
    expect(source, contains('fillOpacity: 0.32'));
    expect(source, contains('warningLegend'));
    expect(source, contains('Brak koloru nie oznacza braku zagrożenia.'));
    expect(
      source,
      contains("belowLayerId: _basemapLabelAnchor ?? 'neptun-history-lines'"),
    );
  });
  test('NEPTUN symbols retain readable pixels at phone densities', () async {
    for (final type in [
      'uav',
      'fpv',
      'recon',
      'missile',
      'ballistic',
      'kab',
      'mig31k',
      'unknown',
    ]) {
      for (final ratio in [1.0, 2.0, 3.0, 3.5]) {
        final codec = await ui.instantiateImageCodec(
          await neptunIconPng(type, pixelRatio: ratio),
        );
        final frame = await codec.getNextFrame();
        expect(frame.image.width, (40 * ratio).ceil());
        expect(frame.image.height, (40 * ratio).ceil());
        final pixels = (await frame.image.toByteData(
          format: ui.ImageByteFormat.rawRgba,
        ))!;
        var white = 0;
        for (var i = 0; i < pixels.lengthInBytes; i += 4) {
          if (pixels.getUint8(i) > 230 &&
              pixels.getUint8(i + 1) > 230 &&
              pixels.getUint8(i + 2) > 230 &&
              pixels.getUint8(i + 3) > 230) {
            white++;
          }
        }
        expect(white, greaterThan(20 * ratio * ratio), reason: type);
        frame.image.dispose();
        codec.dispose();
      }
    }
  });
  test(
    'status entry point wording advertises live data without precise-motion claims',
    () {
      final source = File('lib/screens/more_screen.dart').readAsStringSync();
      expect(source, contains("title: 'NEPTUN'"));
      expect(source, contains('Bieżące zgrubne zagrożenia i historia'));
      expect(source, isNot(contains('kursu')));
      expect(source, isNot(contains('prędkości')));
      expect(source, isNot(contains('predykcji ruchu')));
    },
  );
  TestWidgetsFlutterBinding.ensureInitialized();
  final now = DateTime.utc(2026, 9, 22, 12);

  test('NEPTUN map markers keep stable positions across status refreshes', () {
    final initial = NeptunData.parse(fixture(now));
    final refreshed = NeptunData.parse(
      fixture(now.add(const Duration(seconds: 5))),
    );
    final markers = neptunLiveMarkerFeatures(initial);
    expect(neptunLiveMarkerFeatures(refreshed), markers);
    expect(markers.single['geometry']['coordinates'], [31.2, 49.1]);
    expect(markers.single['properties']['pulse'], isTrue);

    for (final override in [
      {'status': 'stale'},
      {'advisory': true},
    ]) {
      final input = fixture(now);
      (input['live']['threats'][0] as Map).addAll(override);
      final feature = neptunLiveMarkerFeatures(NeptunData.parse(input)).single;
      expect(feature['geometry'], markers.single['geometry']);
      expect(feature['properties']['pulse'], isFalse);
    }
  });

  test('NEPTUN shows one category only for uniform groups', () {
    expect(neptunGroupType(['uav', 'uav']), 'uav');
    expect(neptunGroupType(['fpv', 'uav']), 'mixed');
    expect(neptunGroupType(['uav', 'fpv']), 'mixed');
  });

  test('NEPTUN keeps close icons grouped and separates visible badges', () {
    const positions = [Point(0, 0), Point(0, 0), Point(23, 0), Point(45, 0)];
    const grouped = [
      [0, 1, 2],
      [3],
    ];
    expect(neptunMarkerGroups(positions, 1), grouped);
    expect(
      neptunMarkerGroups(const [Point(0, 0), Point(0, 0), Point(40, 0)], 1),
      [
        [0, 1, 2],
      ],
    );
    expect(neptunMarkerGroups([for (final p in positions) p * 3], 3), grouped);
    expect(neptunMarkerGroups([for (final p in positions) p * 2], 1), [
      [0, 1],
      [2],
      [3],
    ]);
  });

  test('B keeps adjacent rows distinct and merges intersecting badges', () {
    for (final scale in [1.0, 2.0, 3.5]) {
      List<List<int>> groups(int x, int y) => neptunMarkerGroups([
        for (final p in [
          const Point(0, 0),
          const Point(0, 0),
          Point(x, y),
          Point(x, y),
        ])
          Point<double>(p.x * scale, p.y * scale),
      ], scale);
      expect(groups(48, 0), [
        [0, 1, 2, 3],
      ]);
      expect(groups(54, 0), [
        [0, 1],
        [2, 3],
      ]);
      expect(groups(0, 38), [
        [0, 1],
        [2, 3],
      ]);
    }
  });

  test('B reserves a separate numeric column for larger groups', () async {
    for (final count in [2, 12, 123]) {
      final codec = await ui.instantiateImageCodec(
        await neptunIconPng('mixed', count: count, pixelRatio: 2),
      );
      final frame = await codec.getNextFrame();
      expect(frame.image.width, 96 + 16 * (count.toString().length - 1));
      expect(frame.image.height, 64);
      frame.image.dispose();
      codec.dispose();
    }
  });

  test('NEPTUN pulse expands and fades within a fixed ring', () {
    final start = neptunMarkerPulse(Duration.zero);
    final peak = neptunMarkerPulse(const Duration(milliseconds: 320));
    final fading = neptunMarkerPulse(const Duration(milliseconds: 1800));
    final next = neptunMarkerPulse(const Duration(milliseconds: 2800));
    expect(start.opacity, 0);
    expect(peak.opacity, greaterThan(0.35));
    expect(fading.radius, greaterThan(peak.radius));
    expect(fading.radius, lessThan(25));
    expect(fading.opacity, lessThan(peak.opacity));
    expect(next, start);
  });

  test(
    'NEPTUN parser accepts live coarse threats and historical coarse tracks',
    () {
      final data = NeptunData.parse(fixture(now));
      expect(data.liveThreats.length, 1);
      expect(data.liveThreats.first['precisionKm'], 10);
      expect(data.liveThreats.first['type'], 'fpv');
      expect(data.isFreshLive(now), isTrue);
      expect(data.tracks.length, 1);
      expect(data.tracks.first['lifecycle'], 'ENDED');

      final stale = fixture(now);
      stale['live']['validUntil'] = now
          .subtract(const Duration(seconds: 1))
          .toIso8601String();
      expect(NeptunData.parse(stale).isFreshLive(now), isFalse);

      final operationalLeak = fixture(now);
      operationalLeak['live']['threats'][0]['presumptiveCourse'] = true;
      expect(() => NeptunData.parse(operationalLeak), throwsFormatException);

      final iconMismatch = fixture(now);
      iconMismatch['live']['map']['features'][0]['properties']['type'] = 'uav';
      expect(() => NeptunData.parse(iconMismatch), throwsFormatException);

      final active = fixture(now);
      active['tracks'][0]['lifecycle'] = 'ACTIVE';
      expect(() => NeptunData.parse(active), throwsFormatException);

      final exact = fixture(now);
      exact['tracks'][0]['observations'][0]['precisionKm'] = 1;
      expect(() => NeptunData.parse(exact), throwsFormatException);

      final recent = fixture(now);
      recent['tracks'][0]['endedAt'] = now
          .subtract(const Duration(hours: 2))
          .toIso8601String();
      expect(() => NeptunData.parse(recent), throwsFormatException);
    },
  );

  test('NEPTUN map forwards feature taps to the map tap handler', () {
    final source = File('lib/neptun.dart').readAsStringSync();
    expect(source, contains('featureTapsTriggersMapClick: true'));
  });

  test('NEPTUN map tap resolves the live threat behind a threat symbol', () {
    final data = NeptunData.parse(fixture(now));
    final feature = (data.live['map']['features'] as List).first;
    final threat = neptunThreatForFeature(data, feature);

    expect(threat, isNotNull);
    expect(threat!['id'], 'trk-live-1');
    expect(threat['title'], 'FPV / dron');
    expect(neptunTypeLabel(threat['type'] as String), 'FPV / dron');
    expect(neptunMapIconId('fpv'), 'neptun-icon-fpv');
    expect(neptunMapIconId('missile'), 'neptun-icon-missile');
    expect(neptunMapIconId('unknown'), 'neptun-icon-unknown');
    expect(neptunMapIconId('future-type'), 'neptun-icon-unknown');
    expect(
      neptunThreatForFeature(data, {
        'properties': {'threatId': 'missing'},
      }),
      isNull,
    );
    expect(neptunThreatForFeature(data, const <String, dynamic>{}), isNull);
  });

  test(
    'NEPTUN persistence is throttled independently from refresh interval',
    () {
      final first = NeptunData.parse(fixture(now));
      final fiveSecondsLater = NeptunData.parse(
        fixture(now.add(const Duration(seconds: 5))),
      );
      final thirtySecondsLater = NeptunData.parse(
        fixture(now.add(const Duration(seconds: 30))),
      );
      expect(shouldPersistNeptunCache(null, first), isTrue);
      expect(shouldPersistNeptunCache(first, fiveSecondsLater), isFalse);
      expect(shouldPersistNeptunCache(first, thirtySecondsLater), isTrue);

      final changedState = fixture(now.add(const Duration(seconds: 5)));
      changedState['live']['state'] = 'STALE';
      expect(
        shouldPersistNeptunCache(first, NeptunData.parse(changedState)),
        isTrue,
      );
    },
  );

  test(
    'NEPTUN last-known-good survives failure and clear removes it',
    () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final repository = DataRepository(
        prefs,
        client: MockClient((r) async {
          expect(r.url.path, '/v1/neptun');
          return jsonResponse(fixture(now), 200);
        }),
        buildApi: 'https://example.test',
      );
      await repository.refreshNeptun();
      expect(repository.cachedNeptun()?.tracks.length, 1);

      final restarted = DataRepository(
        prefs,
        client: MockClient((_) async => jsonResponse({}, 503)),
        buildApi: 'https://example.test',
      );
      await expectLater(restarted.refreshNeptun(), throwsA(isA<ApiFailure>()));
      expect(restarted.cachedNeptun()?.tracks.length, 1);
      await restarted.clearData();
      expect(restarted.cachedNeptun(), isNull);
    },
  );

  test('NEPTUN uncertainty outline uses reported geographic kilometers', () {
    final ring = neptunPrecisionRing({
      'latitude': 50.0,
      'longitude': 20.0,
      'precisionKm': 20.0,
    });
    final features = ring['features'] as List;
    expect(features, hasLength(1));
    final points = features.single['geometry']['coordinates'] as List;
    expect(points, hasLength(97));
    expect(points.first, points.last);
    expect(points.first[0], closeTo(20, 0.00001));
    expect(points.first[1], closeTo(50.17986, 0.0001));
    expect(neptunPrecisionRing({'precisionKm': 20})['features'], isEmpty);
    expect(
      neptunPrecisionRing({
        'latitude': 50,
        'longitude': 20,
        'precisionKm': 2,
      })['features'],
      isEmpty,
    );
  });

  testWidgets('NEPTUN polls every minute only while foregrounded', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    var requests = 0;
    final repository = DataRepository(
      prefs,
      client: MockClient((_) async {
        requests++;
        return jsonResponse(fixture(DateTime.now().toUtc()), 200);
      }),
      buildApi: 'https://example.test',
    );
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpWidget(
      MaterialApp(
        home: NeptunScreen(
          repository: repository,
          openSource: (_) {},
          showMap: false,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(requests, 1);
    await tester.pump(const Duration(seconds: 50));
    expect(requests, 1);
    await tester.pump(const Duration(seconds: 10));
    await tester.pumpAndSettle();
    expect(requests, 2);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump(const Duration(seconds: 120));
    expect(requests, 2);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(requests, 3);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('NEPTUN screen shows live threats, attribution and history', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final repository = DataRepository(
      prefs,
      client: MockClient(
        (_) async => jsonResponse(fixture(DateTime.now().toUtc()), 200),
      ),
      buildApi: 'https://example.test',
    );
    await tester.pumpWidget(
      MaterialApp(
        home: NeptunScreen(
          repository: repository,
          openSource: (_) {},
          showMap: false,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('NEPTUN'), findsOneWidget);
    expect(find.textContaining('LIVE • 1 aktywnych wpisów'), findsOneWidget);
    expect(find.text('FPV / dron'), findsOneWidget);
    expect(find.textContaining('Dane live: NEPTUN'), findsOneWidget);
    expect(find.text('Historyczny ślad testowy'), findsOneWidget);
    expect(find.text('Timeline i źródła'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });
}
