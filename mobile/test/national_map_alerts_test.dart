import 'package:bezpieczna_polska/map_layers.dart';
import 'package:bezpieczna_polska/model.dart';
import 'package:bezpieczna_polska/ui/safety_event_card.dart';
import 'package:flutter_test/flutter_test.dart';

SafetyEvent eventFixture({
  required String id,
  required List<String> regions,
  double? latitude,
  double? longitude,
  DateTime? validTo,
  String sourceId = 'RCB',
  String title = 'Alert testowy',
}) {
  return SafetyEvent({
    'id': id,
    'title': title,
    'description': 'Test mapy.',
    'revision': 1,
    'regions': regions,
    'sources': [
      {
        'id': sourceId,
        'name': sourceId.startsWith('IMGW')
            ? 'IMGW-PIB'
            : 'Rządowe Centrum Bezpieczeństwa',
        'url': 'https://www.gov.pl/web/rcb',
        'tier': 1,
      },
    ],
    'lifecycle': 'ACTIVE',
    'messageContext': 'ACTUAL',
    'verification': 'CONFIRMED',
    'validTo': validTo?.toIso8601String(),
    'latitude': latitude,
    'longitude': longitude,
  });
}

void main() {
  final now = DateTime.utc(2026, 9, 26, 10);

  test('a valid RSO notice missing from the overview gets a red marker', () {
    SafetyEvent notice(String id, DateTime validTo) =>
        eventFixture(
            id: id,
            regions: ['04'],
            sourceId: 'RSO',
            title: 'Komunikat drogowy',
            validTo: validTo,
          )
          ..data.addAll({
            'description': 'Utrudnienie na drodze krajowej.',
            'messageContext': 'UNKNOWN',
            'verification': 'UNVERIFIED',
          });
    final active = notice('rso-current', now.add(const Duration(hours: 1)));
    final expired = notice('rso-expired', now);
    final exercise = notice('rso-exercise', now.add(const Duration(hours: 1)))
      ..data['description'] = 'Test syren w powiecie.';
    final imgw = eventFixture(
      id: 'imgw-current',
      regions: ['04'],
      sourceId: 'IMGW_METEO',
    );

    final merged = mergeMapRsoNotices(
      [imgw],
      [active, active, expired, exercise],
      now,
    );

    expect(merged.map((event) => event.id), ['imgw-current', 'rso-current']);
    expect(merged.last.data['verification'], 'UNVERIFIED');
    expect(
      mapEventFeatures(merged.last, now).single['properties']['mapCategory'],
      'ALERT',
    );
  });

  test('regional RCB alert without coordinates gets overview markers', () {
    final event = eventFixture(
      id: 'RCB-regional',
      regions: ['04', '14'],
      validTo: now.add(const Duration(hours: 2)),
    );

    final features = mapEventFeatures(event, now);

    expect(features, hasLength(2));
    expect(
      features.map((feature) => feature['properties']['regionId']).toSet(),
      {'04', '14'},
    );
    expect(
      features.every(
        (feature) => feature['properties']['mapLocationKind'] == 'REGION_SCOPE',
      ),
      isTrue,
    );
  });

  test('event with coordinates keeps its real point', () {
    final event = eventFixture(
      id: 'point-event',
      regions: ['04'],
      latitude: 53.1,
      longitude: 18.2,
      validTo: now.add(const Duration(hours: 2)),
    );

    final features = mapEventFeatures(event, now);

    expect(features, hasLength(1));
    expect(features.single['geometry']['coordinates'], [18.2, 53.1]);
    expect(features.single['properties']['mapLocationKind'], 'EVENT_POINT');
    expect(features.single['properties']['mapCategory'], 'ALERT');
  });

  test('IMGW TERYT warning is placed at affected powiats', () {
    final event = SafetyEvent({
      ...eventFixture(
        id: 'imgw-teryt',
        regions: ['04', '14'],
        validTo: now.add(const Duration(hours: 2)),
        sourceId: 'IMGW_METEO',
      ).data,
      'locationText': 'TERYT: 0403, 1465',
      'areaPrecision': 'PROVINCE_SUBSET',
    });

    final features = mapEventFeatures(
      event,
      now,
      administrativeAnchors: const {
        '0403': [18.6, 53.0],
        '1465': [21.0, 52.2],
      },
    );

    expect(features, hasLength(2));
    final coordinatesByTeryt = {
      for (final feature in features)
        feature['properties']['terytCode']: feature['geometry']['coordinates'],
    };
    expect(coordinatesByTeryt['0403'], [18.6, 53.0]);
    expect(coordinatesByTeryt['1465'], [21.0, 52.2]);
    expect(
      features.every(
        (feature) => feature['properties']['mapLocationKind'] == 'TERYT_SCOPE',
      ),
      isTrue,
    );
  });

  test('missing TERYT centroid falls back to its voivodeship anchor', () {
    final event = SafetyEvent({
      ...eventFixture(
        id: 'imgw-teryt-fallback',
        regions: ['04'],
        validTo: now.add(const Duration(hours: 2)),
        sourceId: 'IMGW_METEO',
      ).data,
      'locationText': 'TERYT: 0403',
      'areaPrecision': 'PROVINCE_SUBSET',
    });

    final features = mapEventFeatures(event, now);

    expect(features, hasLength(1));
    expect(features.single['geometry']['coordinates'], mapRegionAnchors['04']);
    expect(features.single['properties']['mapLocationKind'], 'REGION_SCOPE');
  });

  test('multiple RCB alerts at the same point get one visible count label', () {
    final first = mapEventFeatures(
      eventFixture(
        id: 'rcb-count-1',
        regions: ['04'],
        validTo: now.add(const Duration(hours: 2)),
      ),
      now,
    ).single;
    final second = mapEventFeatures(
      eventFixture(
        id: 'rcb-count-2',
        regions: ['04'],
        validTo: now.add(const Duration(hours: 2)),
      ),
      now,
    ).single;

    final features = markMapRcbCounts([first, second]);

    expect(
      features.map((feature) => feature['properties']['mapRcbCount']).toList(),
      [2, 2],
    );
    expect(
      features
          .where(
            (feature) => feature['properties']['mapRcbCountLeader'] == true,
          )
          .length,
      1,
    );
  });

  test('RCB count ignores non-RCB alert at the same point', () {
    final first = mapEventFeatures(
      eventFixture(
        id: 'rcb-only-count-1',
        regions: ['04'],
        validTo: now.add(const Duration(hours: 2)),
      ),
      now,
    ).single;
    final second = mapEventFeatures(
      eventFixture(
        id: 'rcb-only-count-2',
        regions: ['04'],
        validTo: now.add(const Duration(hours: 2)),
      ),
      now,
    ).single;
    final rso = mapEventFeatures(
      eventFixture(
        id: 'rso-same-point',
        regions: ['04'],
        validTo: now.add(const Duration(hours: 2)),
        sourceId: 'RSO',
      ),
      now,
    ).single;

    final features = markMapRcbCounts([first, second, rso]);

    expect(features[0]['properties']['mapRcbCount'], 2);
    expect(features[1]['properties']['mapRcbCount'], 2);
    expect(features[2]['properties'].containsKey('mapRcbCount'), isFalse);
  });

  test('overlapping alert and IMGW markers are marked for deconfliction', () {
    final alert = mapEventFeatures(
      eventFixture(
        id: 'alert-overlap',
        regions: ['04'],
        validTo: now.add(const Duration(hours: 2)),
      ),
      now,
    ).single;
    final imgw = mapEventFeatures(
      eventFixture(
        id: 'imgw-overlap',
        regions: ['04'],
        validTo: now.add(const Duration(hours: 2)),
        sourceId: 'IMGW_METEO',
      ),
      now,
    ).single;

    final features = markMapCategoryCollisions([alert, imgw]);

    expect(
      features.every(
        (feature) => feature['properties']['mapCollision'] == true,
      ),
      isTrue,
    );
  });

  test('IMGW meteo and hydro warnings use the blue map layer', () {
    for (final sourceId in ['IMGW_METEO', 'IMGW_HYDRO']) {
      final event = eventFixture(
        id: 'imgw-event-$sourceId',
        regions: ['04'],
        validTo: now.add(const Duration(hours: 2)),
        sourceId: sourceId,
      );

      final features = mapEventFeatures(event, now);

      expect(features, isNotEmpty);
      expect(
        features.every(
          (feature) => feature['properties']['mapCategory'] == 'IMGW',
        ),
        isTrue,
      );
      expect(mapEventIsImgw(event), isTrue);
    }
  });

  test('IMGW visibility can be toggled independently from other events', () {
    final imgw = eventFixture(
      id: 'imgw-toggle',
      regions: ['04'],
      validTo: now.add(const Duration(hours: 2)),
      sourceId: 'IMGW_METEO',
    );
    final rcb = eventFixture(
      id: 'rcb-toggle',
      regions: ['04'],
      validTo: now.add(const Duration(hours: 2)),
    );

    expect(
      mapEventVisibleForLayers(imgw, showEvents: true, showImgw: false),
      isFalse,
    );
    expect(
      mapEventVisibleForLayers(rcb, showEvents: true, showImgw: false),
      isTrue,
    );
    expect(
      mapEventVisibleForLayers(imgw, showEvents: false, showImgw: true),
      isTrue,
    );
  });

  test('drought notices without a point stay active without province pins', () {
    const titles = {
      'WCZK-18': 'Ostrzeżenie hydrologiczne:Susza hydrologiczna - stopień 1',
      'IMGW_HYDRO': 'IMGW: Susza hydrologiczna',
      'RSO': 'SUSZA HYDROLOGICZNA - Wisła',
    };
    for (final entry in titles.entries) {
      final event = SafetyEvent({
        ...eventFixture(
          id: '${entry.key}-drought',
          regions: ['18', '26'],
          title: entry.value,
          sourceId: entry.key,
          validTo: entry.key == 'WCZK-18' ? null : DateTime.utc(9999, 12, 31),
        ).data,
        'locationText': 'Wisła od ujścia Wisłoki do Sanu',
        'areaPrecision': 'PROVINCE_SUBSET',
      });

      expect(safetyEventIsActive(event, now), isTrue);
      expect(mapEventFeatures(event, now), isEmpty);
    }
  });

  test('drought notice keeps the point supplied by the source', () {
    final event = eventFixture(
      id: 'rso-drought-point',
      regions: ['04'],
      latitude: 53.3,
      longitude: 17.9,
      title: 'Susza hydrologiczna',
      sourceId: 'RSO',
      validTo: now.add(const Duration(days: 1)),
    );
    final feature = mapEventFeatures(event, now).single;
    expect(feature['geometry']['coordinates'], [17.9, 53.3]);
  });

  test('future event with a cached active status has no marker yet', () {
    final event = SafetyEvent({
      ...eventFixture(id: 'future-event', regions: ['04']).data,
      'validFrom': now.add(const Duration(hours: 1)).toIso8601String(),
    });
    expect(mapEventFeatures(event, now), isEmpty);
  });

  test('RCB cancellation from older RSO snapshots has no marker', () {
    final event = eventFixture(
      id: 'rso-cancellation',
      regions: ['04'],
      title: 'ALERT RCB: odwołanie zagrożenia',
      sourceId: 'RSO',
      validTo: now.add(const Duration(days: 1)),
    );
    expect(mapEventFeatures(event, now), isEmpty);
  });

  test('expired event is not rendered on overview map', () {
    final event = eventFixture(
      id: 'expired-event',
      regions: ['04'],
      validTo: now.subtract(const Duration(seconds: 1)),
    );

    expect(mapEventFeatures(event, now), isEmpty);
  });
}
