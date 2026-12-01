import 'dart:convert';
import 'dart:io';

import 'package:bezpieczna_polska/neptun_warnings.dart';
import 'package:bezpieczna_polska/ukraine.dart';
import 'package:flutter_test/flutter_test.dart';

import 'ukraine_test.dart' show ua;

void main() {
  final now = DateTime.utc(2026, 11, 29, 20);
  const geometry = {
    'type': 'Polygon',
    'coordinates': [
      [
        [22, 51],
        [23, 51],
        [23, 52],
        [22, 51],
      ],
    ],
  };
  const boundaries = {'06': geometry, '0601': geometry, '0602': geometry};
  const source = {
    'id': 'RCB',
    'tier': 1,
    'name': 'RCB',
    'url': 'https://www.gov.pl/web/rcb',
  };

  const meteo = {
    'id': 'IMGW_METEO',
    'tier': 1,
    'name': 'IMGW',
    'url': 'https://danepubliczne.imgw.pl/',
  };
  final hydro = {...meteo, 'id': 'IMGW_HYDRO'};

  Map<String, dynamic> event(String id) => {
    'id': id,
    'title': id,
    'description': 'Ostrzeżenie testowe',
    'regions': ['06'],
    'sources': [source],
    'revision': 1,
    'lifecycle': 'ACTIVE',
    'messageContext': 'ACTUAL',
    'verification': 'CONFIRMED',
    'officialWarning': true,
    'severity': 'NORMAL',
    'areaPrecision': 'PROVINCE_SUBSET',
    'locationText': 'TERYT: 0601',
    'validTo': now.add(const Duration(hours: 2)).toIso8601String(),
  };

  PolishWarningMapData pl(List<Map> events) => PolishWarningMapData.parse(
    jsonEncode({
      'schemaVersion': 1,
      'regionId': 'PL',
      'events': events,
      'sources': [
        {
          ...source,
          'state': 'HEALTHY',
          'complete': true,
          'maxAgeSeconds': 300,
          'lastSuccess': now.toIso8601String(),
        },
        {...meteo, 'state': 'UNAVAILABLE'},
      ],
    }),
  );

  test(
    'county alert paints only named counties and retains overlapping details',
    () {
      final warnings = NeptunWarnings(
        now: now,
        polishBoundaries: boundaries,
        polandOnline: true,
        poland: pl([
          event('first'),
          {...event('critical'), 'severity': 'CRITICAL'},
          {...event('unmapped'), 'locationText': 'TERYT: 0699'},
          {...event('unmapped-scope'), 'locationText': 'Obszar bez kodu TERYT'},
          {
            ...event('imgw-meteo'),
            'sources': [meteo],
          },
          {
            ...event('imgw-hydro'),
            'sources': [hydro],
            'locationText': 'TERYT: 0602',
          },
          {...event('exercise'), 'messageContext': 'EXERCISE'},
          {...event('expired'), 'validTo': now.toIso8601String()},
          {
            ...event('future'),
            'validFrom': now.add(const Duration(minutes: 1)).toIso8601String(),
          },
        ]),
      );

      expect(warnings.byAreaId.keys, ['PL:0601']);
      expect(warnings.byAreaId['PL:0601']!.map((w) => w.event.id), [
        'critical',
        'first',
      ]);
      expect(
        warnings.areas.single['properties']['color'],
        neptunWarningColors[3],
      );
    },
  );

  test('Polish warning freshness ignores IMGW health', () {
    expect(neptunPolishWarningSourcesAreFresh(pl([]), now), isTrue);
    expect(
      neptunPolishWarningSourcesAreFresh(
        const PolishWarningMapData([], {'IMGW_METEO': meteo}),
        now,
      ),
      isFalse,
    );
  });

  test('source expiry grays a still-valid Polish warning', () {
    final warnings = NeptunWarnings(
      now: now.add(const Duration(seconds: 300)),
      polishBoundaries: boundaries,
      polandOnline: true,
      poland: pl([event('first')]),
    );
    expect(
      warnings.areas.single['properties']['color'],
      neptunStaleWarningColor,
    );
  });

  test('an official Ukrainian alarm stays separate and grays when offline', () {
    final response = ua(now);
    response['map']['features'] = [
      {
        'type': 'Feature',
        'geometry': geometry,
        'properties': {'eventId': 'UA-fixture', 'freshness': 'FRESH'},
      },
    ];
    final ukraine = UkraineData.parse(response);
    NeptunWarnings warnings(bool online) => NeptunWarnings(
      now: now,
      polishBoundaries: boundaries,
      ukraine: ukraine,
      ukraineOnline: online,
    );
    expect(warnings(true).byAreaId['UA:0']!.single.event.id, 'UA-fixture');
    expect(
      warnings(true).areas.single['properties']['color'],
      neptunUkraineWarningColor,
    );
    expect(
      warnings(false).areas.single['properties']['color'],
      neptunStaleWarningColor,
    );
  });

  test(
    'boundary asset maps every county used for the Polish TERYT markers',
    () {
      final raw =
          jsonDecode(
                File(
                  'assets/poland_warning_boundaries.geojson',
                ).readAsStringSync(),
              )
              as Map;
      final centroids =
          jsonDecode(
                File('assets/poland_powiat_centroids.json').readAsStringSync(),
              )
              as Map;
      final features = (raw['features'] as List).cast<Map>();
      final scopes = features
          .map((item) => item['properties']['teryt'])
          .toSet();
      expect(features, hasLength(397));
      expect(scopes, hasLength(397));
      expect(scopes, containsAll((centroids['powiaty'] as Map).keys));
      expect(scopes, contains('PL'));
      expect(
        features.every((f) => f['geometry']['type'] == 'MultiPolygon'),
        isTrue,
      );
    },
  );
}
