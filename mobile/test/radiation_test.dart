import 'dart:convert';
import 'package:bezpieczna_polska/paa_hourly.dart';

import 'package:flutter/material.dart';
import 'package:bezpieczna_polska/dose_sheet.dart';

import 'package:bezpieczna_polska/dose_history.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:bezpieczna_polska/radiation.dart';
import 'package:bezpieczna_polska/model.dart';

Map<String, dynamic> radiation(DateTime now) => {
  'schemaVersion': 1,
  'regionId': '04',
  'communicationState': 'NO_ACTIVE_MESSAGE_IN_WINDOW',
  'measurementState': 'NOT_CONFIGURED',
  'messages': [],
  'measurements': [],
  'sourceHealth': [
    {
      'id': 'PAA',
      'state': 'HEALTHY',
      'lastSuccess': now.toIso8601String(),
      'maxAgeSeconds': 900,
    },
  ],
  'measuredValuesAffectHazard': false,
};
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final now = DateTime.utc(2026, 9, 21, 12);
  test(
    'PAA replaces midnight data at 09:24 CET without changing warnings',
    () async {
      final at = DateTime.utc(2026, 12, 30, 8, 24);
      final midnight = DateTime.utc(2026, 12, 30).toIso8601String();
      final source = {
        ...radiation(at),
        'measurementState': 'STALE',
        'measurements': [
          {
            'stationId': 'rad',
            'name': 'Radawiec Duży',
            'latitude': 51.2,
            'longitude': 22.4,
            'measuredAt': midnight,
            'sourceUpdatedAt': midnight,
            'unit': 'µSv/h',
            'value': 0.087,
            'freshness': 'STALE',
          },
        ],
      };
      var calls = 0;
      final client = MockClient((request) async {
        calls++;
        expect(request.url.host, 'monitoring.paa.gov.pl');
        expect(
          request.url.queryParameters['viewparams'],
          contains(calls == 1 ? 'T08:00' : 'T07:00'),
        );
        return http.Response.bytes(
          utf8.encode(
            jsonEncode({
              'type': 'FeatureCollection',
              'features': [
                if (calls == 2)
                  {
                    'geometry': {
                      'type': 'Point',
                      'coordinates': [22.4, 51.2],
                    },
                    'properties': {
                      'stacja': 'Radawiec Duży',
                      'tip_date': '2026-12-30 07:00',
                      'tip_value': '0.089 µSv/h',
                    },
                  },
              ],
            }),
          ),
          200,
        );
      });
      final updated = await refreshPaaHours(client, source, at);
      final p = (updated['measurements'] as List).single as Map;
      expect(p['value'], 0.089);
      expect(
        RadiationData.parse(updated).stationBand(p, at, true),
        DoseBand.green,
      );
      expect(updated['messages'], source['messages']);
      expect(updated['measuredValuesAffectHazard'], isFalse);
      expect(await refreshPaaHours(client, updated, at), same(updated));
      expect(calls, 2);
      expect(
        paaHour(
          DateTime.utc(2026, 12, 30, 0, 3).subtract(const Duration(hours: 1)),
        ).queryParameters['viewparams'],
        contains('2026-12-29T23:00'),
      );
    },
  );
  test('24h history merges cached samples and authoritative corrections', () {
    final now = DateTime.utc(2026, 12, 30, 12);
    final end = now.millisecondsSinceEpoch;
    final p = {
      'stationId': 'a',
      'latitude': 52.0,
      'longitude': 18.0,
      'unit': 'nSv/h',
      'value': 300,
      'measuredAt': now.toIso8601String(),
    };
    final before = {
      ...p,
      'measuredAt': now.subtract(const Duration(hours: 1)).toIso8601String(),
      'value': 100,
    };
    final cached = mergeDoseCache([before], null, now);
    final data = readDoseCache(mergeDoseCache([p], cached, now));
    final samples = doseHistory(
      {
        ...p,
        'history': [
          [end - 86400001, 0.2],
          [end - 86400000, 0.09],
          [end - 3600000, 0.11],
          [end + 1, 0.35],
        ],
      },
      now,
      data[stationKey(p)],
    );
    expect(samples.map((e) => e.$2), [0.09, 0.11, 0.3]);
    expect(doseHistory(before, now.add(const Duration(hours: 24))), isEmpty);
  });
  testWidgets('PAA shows verification only for a fresh high reading', (
    tester,
  ) async {
    final t = now.millisecondsSinceEpoch;
    final p = {
      'name': 'Test',
      'value': 301,
      'unit': 'nSv/h',
      'measuredAt': now.toIso8601String(),
    };
    Future<void> show(DoseBand band, List<DoseSample> samples) =>
        tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: DoseSheet(point: p, band: band, samples: samples, now: now),
            ),
          ),
        );
    await show(DoseBand.orange, [(t - 3600000, 0.2), (t, 0.301)]);
    expect(find.textContaining('Wzrost względem'), findsOneWidget);
    expect(find.textContaining('Powyżej 0,3'), findsOneWidget);
    expect(find.text('0,301 µSv/h'), findsOneWidget);
    await show(DoseBand.orange, [(t, 0.301)]);
    expect(find.textContaining('Trend pojawi'), findsOneWidget);
    await show(DoseBand.stale, []);
    expect(find.textContaining('Powyżej 0,3'), findsNothing);
    expect(find.textContaining('Brak pomiarów'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
  test('PAA dose bands respect verification threshold in both units', () {
    final bands = DoseBand.values.where((b) => b != DoseBand.stale).toList();
    const limits = [0, 100, 200, 300, 500, 2000];
    expect(bands.length, limits.length);
    expect(DoseBand.forReading(0.084, 'µSv/h'), DoseBand.green);
    for (var i = 0; i < limits.length; i++) {
      final n = limits[i];
      if (n == 300) {
        expect(DoseBand.forReading(300, 'nSv/h'), DoseBand.yellow);
        expect(DoseBand.forReading(0.300, 'µSv/h').verify, isFalse);
        expect(DoseBand.forReading(0.30001, 'µSv/h'), DoseBand.orange);
        expect(DoseBand.forReading(301, 'nSv/h').verify, isTrue);
        continue;
      }
      expect(DoseBand.forReading(n, 'nSv/h'), bands[i]);
      expect(DoseBand.forReading(n / 1000, 'µSv/h'), bands[i]);
      if (i > 0) {
        expect(DoseBand.forReading(n - 1, 'nSv/h'), bands[i - 1]);
      }
    }
    expect(DoseBand.forReading(1000, 'µSv/h'), DoseBand.purple);
  });
  test('PAA no-message differs from unavailable and never confirms safety', () {
    final data = RadiationData.parse(radiation(now));
    expect(data.communicationText(now, true), contains('w pobranym zakresie'));
    expect(data.communicationText(now, false), contains('STALE'));
    expect(
      data.communicationText(now.add(const Duration(minutes: 15)), true),
      contains('STALE'),
    );
    expect(
      data.measurementText(now, true),
      contains('nie jest obecnie dostępne'),
    );
    final warning = RadiationData.parse({
      ...radiation(now),
      'communicationState': 'ACTIVE',
    });
    expect(warning.communicationText(now, true), contains('Aktywny komunikat'));
    expect(warning.communicationText(now, false), contains('STALE'));
  });
  test('Measurements validate units/value/geometry and offline freshness', () {
    final p = {
      'stationId': 'TEST',
      'name': 'Test',
      'latitude': 53.12,
      'longitude': 18.01,
      'measuredAt': now.toIso8601String(),
      'sourceUpdatedAt': now.toIso8601String(),
      'value': 100.0,
      'unit': 'nSv/h',
      'freshness': 'FRESH',
    };
    Map<String, dynamic> payload(
      Map<String, dynamic> point, {
      int maxAgeSeconds = 10800,
    }) => {
      ...radiation(now),
      'measurementState': 'FRESH',
      'measurements': [point],
      'sourceHealth': [
        {
          'id': 'PAA_MEASUREMENTS',
          'state': 'HEALTHY',
          'lastSuccess': now.toIso8601String(),
          'maxAgeSeconds': maxAgeSeconds,
        },
      ],
    };
    final data = RadiationData.parse(payload(p));
    expect(data.stationBand(p, now, true), DoseBand.lightGreen);
    expect(data.stationBand(p, now, false), DoseBand.stale);
    expect(
      data.stationBand({...p, 'freshness': 'STALE'}, now, true),
      DoseBand.stale,
    );
    expect(
      data.stationBand(p, now.add(const Duration(hours: 3)), true),
      DoseBand.stale,
    );
    expect(data.measurementText(now, true), 'Dane pomiarowe aktualne');
    expect(data.measurementText(now, false), contains('STALE'));
    expect(
      data.measurementText(now.add(const Duration(hours: 2)), true),
      'Dane pomiarowe aktualne',
    );
    expect(
      data.measurementText(now.add(const Duration(hours: 4)), true),
      contains('STALE'),
    );
    final strict = RadiationData.parse(payload(p, maxAgeSeconds: 3600));
    expect(
      strict.measurementText(now.add(const Duration(hours: 2)), true),
      contains('STALE'),
    );
    for (final bad in [
      {'unit': null},
      {'value': -1},
      {'value': double.nan},
      {'latitude': 90},
      {'longitude': 2.35},
    ]) {
      expect(
        () => RadiationData.parse(payload({...p, ...bad})),
        throwsFormatException,
      );
    }
  });
  test(
    'Snapshot cache preserves PAA after HTTP error and repository restart',
    () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final status = {
        'hazardLevel': 'UNKNOWN',
        'displayText': 'Brak danych',
        'validUntil': now.add(const Duration(minutes: 1)).toIso8601String(),
      };
      final payload = {
        'schemaVersion': 1,
        'regionId': '04',
        'serverTime': now.toIso8601String(),
        'sources': [],
        'events': [],
        'status': status,
        'nationalStatus': status,
        'radiation': radiation(now),
      };
      var fail = false;
      final repo = DataRepository(
        prefs,
        buildApi: 'https://example.org',
        client: MockClient(
          (_) async => fail
              ? http.Response('', 503)
              : http.Response(jsonEncode(payload), 200),
        ),
      );
      await repo.refresh('04');
      fail = true;
      await expectLater(repo.refresh('04'), throwsA(isA<ApiFailure>()));
      final restarted = DataRepository(prefs, buildApi: 'https://example.org');
      final cached = restarted.cached('04')!;
      expect(
        RadiationData.parse(
          cached.data['radiation'],
        ).communicationText(now, false),
        contains('STALE'),
      );
      expect(restarted.cached('02'), isNull);
    },
  );
}
