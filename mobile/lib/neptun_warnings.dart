import 'dart:convert';

import 'map_layers.dart';
import 'model.dart';
import 'ukraine.dart';

const neptunWarningColors = {1: '#e5bd31', 2: '#ed8029', 3: '#d63b5d'};
const neptunStaleWarningColor = '#66798d';
const neptunUkraineWarningColor = '#a743bd';
const emptyNeptunGeoJson = {
  'type': 'FeatureCollection',
  'features': <dynamic>[],
};

class PolishWarningMapData {
  final List<SafetyEvent> events;
  final Map<String, Map> sources;

  final bool includesRsoNotices;

  const PolishWarningMapData(
    this.events,
    this.sources, {
    this.includesRsoNotices = false,
  });

  factory PolishWarningMapData.parse(String text, {bool overview = false}) {
    final data = jsonDecode(text);
    if (data is! Map ||
        data['schemaVersion'] != 1 ||
        data['regionId'] != 'PL' ||
        (overview && data['mode'] != 'overview') ||
        data['events'] is! List ||
        data['sources'] is! List) {
      throw const FormatException('Niepoprawna warstwa polskich ostrzeżeń');
    }
    final sources = <String, Map>{};
    for (final source in (data['sources'] as List).cast<Map>()) {
      final id = source['id'];
      if (id is! String || sources.containsKey(id)) {
        throw const FormatException('Niepoprawne źródło ostrzeżeń');
      }
      sources[id] = source;
    }
    return PolishWarningMapData(
      (data['events'] as List).map(SafetyEvent.parse).toList(),
      sources,
      includesRsoNotices: overview && data['includesRsoNotices'] == true,
    );
  }
}

bool _isImgwSource(Object? id) =>
    id == 'IMGW' || (id is String && id.startsWith('IMGW_'));

bool neptunPolishWarningSourcesAreFresh(
  PolishWarningMapData data,
  DateTime now,
) {
  final sources = data.sources.entries.where(
    (source) => !_isImgwSource(source.key),
  );
  return sources.isNotEmpty &&
      sources.every((source) => neptunWarningSourceIsFresh(source.value, now));
}

bool neptunWarningSourceIsFresh(Map? health, DateTime now) {
  final age = health?['maxAgeSeconds'];
  final last = DateTime.tryParse('${health?['lastSuccess'] ?? ''}');
  return health?['state'] == 'HEALTHY' &&
      health?['complete'] == true &&
      age is num &&
      age.isFinite &&
      age > 0 &&
      last != null &&
      !last.isAfter(now.add(const Duration(seconds: 30))) &&
      now.isBefore(last.add(Duration(seconds: age.toInt())));
}

String neptunWarningStatus({
  required bool hasData,
  required bool online,
  required bool fresh,
  required int active,
}) {
  if (!hasData) return 'Brak aktualnych danych';
  if (!online) return 'Ostatnia zapisana kopia';
  if (!fresh) {
    return active == 0
        ? 'Aktualność danych niepotwierdzona'
        : 'Aktywne ostrzeżenia na mapie: $active · niepełne dane';
  }
  return active == 0
      ? 'Brak aktywnych ostrzeżeń w warstwie mapy'
      : 'Aktywne ostrzeżenia na mapie: $active';
}

class NeptunWarning {
  final SafetyEvent event;
  final bool current;
  final bool ukrainian;
  final int level;

  const NeptunWarning(
    this.event, {
    required this.current,
    required this.ukrainian,
    required this.level,
  });

  String get color => !current
      ? neptunStaleWarningColor
      : ukrainian
      ? neptunUkraineWarningColor
      : neptunWarningColors[level]!;
}

class NeptunWarnings {
  final areas = <Map<String, dynamic>>[];
  final byAreaId = <String, List<NeptunWarning>>{};

  Map<String, dynamic> get geoJson => {
    'type': 'FeatureCollection',
    'features': areas,
  };

  void _add(String id, Map geometry, List<NeptunWarning> warnings) {
    final ranked = warnings.toList()
      ..sort((a, b) {
        if (a.current != b.current) return a.current ? -1 : 1;
        return b.level.compareTo(a.level);
      });
    final main = ranked.first;
    byAreaId[id] = ranked;
    areas.add({
      'type': 'Feature',
      'geometry': geometry,
      'properties': {
        'areaId': id,
        'color': main.color,
        'priority': main.current ? main.level : 0,
      },
    });
  }

  NeptunWarnings({
    required DateTime now,
    required Map<String, Map> polishBoundaries,
    PolishWarningMapData? poland,
    UkraineData? ukraine,
    bool polandOnline = false,
    bool ukraineOnline = false,
  }) {
    final polishAreas = <String, List<NeptunWarning>>{};
    final sources = poland?.sources ?? const <String, Map>{};

    for (final event in poland?.events ?? const <SafetyEvent>[]) {
      final validFrom = DateTime.tryParse('${event.data['validFrom'] ?? ''}');
      if (!mapEventIsLive(event, now) ||
          (validFrom?.isAfter(now) ?? false) ||
          event.data['verification'] != 'CONFIRMED' ||
          event.data['officialWarning'] != true ||
          event.data['isDemo'] == true ||
          event.hasPoint ||
          event.sources.any((source) => _isImgwSource(source['id'])) ||
          !event.sources.any((source) => (source['tier'] as int) <= 2)) {
        continue;
      }
      final teryt = mapEventTerytCodes(event);
      final scopes = teryt.isNotEmpty
          ? teryt
          : switch (event.data['areaPrecision']) {
              'COUNTRY' when event.areas.contains('PL') => const ['PL'],
              'PROVINCE' => event.areas.where((id) => id != 'PL').toList(),
              _ => const <String>[],
            };
      final level = switch (event.data['severity']) {
        'CRITICAL' => 3,
        'HIGH' => 2,
        'NORMAL' => 1,
        _ => 0,
      };
      if (level == 0 || scopes.isEmpty) continue;
      final current =
          polandOnline &&
          event.sources.any((source) {
            return source['tier'] is int &&
                (source['tier'] as int) <= 2 &&
                neptunWarningSourceIsFresh(sources[source['id']], now);
          });
      for (final scope in scopes.toSet()) {
        if (!polishBoundaries.containsKey(scope)) continue;
        polishAreas
            .putIfAbsent(scope, () => [])
            .add(
              NeptunWarning(
                event,
                current: current,
                ukrainian: false,
                level: level,
              ),
            );
      }
    }
    for (final area in polishAreas.entries) {
      _add('PL:${area.key}', polishBoundaries[area.key]!, area.value);
    }

    if (ukraine != null) {
      final current = ukraine.freshAt(now, ukraineOnline);
      final byId = {
        for (final event in (ukraine.data['events'] as List).cast<Map>())
          event['id']: event,
      };
      final features = ukraine.data['map']['features'] as List;
      for (final (index, feature) in features.cast<Map>().indexed) {
        final raw = byId[feature['properties']['eventId']];
        if (raw == null) continue;
        final event = SafetyEvent.parse(raw);
        final expiration = DateTime.tryParse('${raw['validTo'] ?? ''}');
        if (expiration != null && !expiration.isAfter(now)) continue;
        if (!['ACTIVE', 'UNKNOWN'].contains(raw['lifecycle']) ||
            raw['ukraine']['kind'] != 'OFFICIAL_ALERT' ||
            raw['verification'] == 'REFUTED' ||
            raw['messageContext'] != 'ACTUAL' ||
            raw['isDemo'] == true) {
          continue;
        }
        _add('UA:$index', feature['geometry'] as Map, [
          NeptunWarning(
            event,
            current:
                current &&
                raw['freshness'] == 'FRESH' &&
                mapEventIsLive(event, now),
            ukrainian: true,
            level: 1,
          ),
        ]);
      }
    }

    // Within each layer, MapLibre draws the last feature on top.
    areas.sort((a, b) {
      final pa = a['properties'] as Map;
      final pb = b['properties'] as Map;
      return (pa['priority'] as int).compareTo(pb['priority'] as int);
    });
  }
}
