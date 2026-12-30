import 'dart:convert';
import 'package:http/http.dart' as http;
import 'radiation.dart';

Uri paaHour(DateTime at) {
  final utc = at.toUtc();
  final hour = DateTime.utc(
    utc.year,
    utc.month,
    utc.day,
    utc.hour,
  ).toIso8601String();
  return Uri.https('monitoring.paa.gov.pl', '/geoserver/ows', {
    'service': 'WFS',
    'version': '2.0.0',
    'request': 'GetFeature',
    'typeNames': 'paa:kcad_siec_pms_moc_dawki_mapa',
    'outputFormat': 'application/json',
    'viewparams': 'date_from:$hour;date_to:$hour',
  });
}

// A stale deployment may still ask only for 00:00 UTC. Keep the existing
// station list, warning messages and their health independent of this request.
Future<Map<String, dynamic>> refreshPaaHours(
  http.Client client,
  Map<String, dynamic> base,
  DateTime now,
) async {
  final data = RadiationData.parse(base);
  final points = (base['measurements'] as List).cast<Map>();
  if (points.isEmpty ||
      points.any((p) => data.stationBand(p, now, true) != DoseBand.stale)) {
    return base;
  }
  final utc = now.toUtc();
  for (final offset in [0, 1]) {
    final request =
        http.Request('GET', paaHour(utc.subtract(Duration(hours: offset))))
          ..followRedirects = false
          ..headers['Accept'] = 'application/json'
          ..headers['Referer'] = 'https://monitoring.paa.gov.pl/maps-portal/';
    final response = await client
        .send(request)
        .timeout(const Duration(seconds: 10));
    final bytes = await response.stream
        .timeout(const Duration(seconds: 10))
        .fold<List<int>>([], (bytes, chunk) {
          if (bytes.length + chunk.length > 1024 * 1024) {
            throw const FormatException('PAA');
          }
          return bytes..addAll(chunk);
        });
    if (response.statusCode != 200) return base;
    final body = jsonDecode(utf8.decode(bytes));
    if (body is! Map || body['type'] != 'FeatureCollection') return base;
    final features = body['features'] as List;
    if (features.length > 500) return base;
    final fresh = <String, Map>{};
    for (final feature in features) {
      final props = feature['properties'] as Map;
      final station = (props['stacja'] as String).trim();
      final geometry = feature['geometry'];
      if (geometry['type'] != 'Point') continue;
      final xy = geometry['coordinates'] as List;
      final point = points
          .where(
            (p) =>
                p['name'] == station &&
                p['latitude'] is num &&
                p['longitude'] is num &&
                ((xy[0] as num) - p['longitude']).abs() < 0.0001 &&
                ((xy[1] as num) - p['latitude']).abs() < 0.0001,
          )
          .firstOrNull;
      if (point == null) continue;
      final stamp = props['tip_date'] as String;
      if (!RegExp(r'^\d{4}-\d\d-\d\d \d\d:\d\d(:\d\d)?$').hasMatch(stamp)) {
        continue;
      }
      final time = DateTime.tryParse('${stamp.replaceFirst(' ', 'T')}Z');
      if (time == null ||
          time.isAfter(utc) ||
          utc.difference(time).inMinutes >= 120 ||
          !time.isAfter(DateTime.parse(point['measuredAt'] as String))) {
        continue;
      }
      final match = RegExp(
        r'^(\d+(?:\.\d+)?)\s*(?:µSv/h|uSv/h)?$',
        caseSensitive: false,
      ).firstMatch(props['tip_value'].toString().trim().replaceAll(',', '.'));
      final value = double.tryParse(match?.group(1) ?? '');
      if (value == null || !value.isFinite) continue;
      final key = point['stationId'] as String;
      if (fresh.containsKey(key)) return base;
      fresh[key] = {
        ...point,
        'measuredAt': time.toIso8601String(),
        'sourceUpdatedAt': time.toIso8601String(),
        'value': value,
        'unit': 'µSv/h',
        'freshness': 'FRESH',
        'directPaa': true,
      };
    }
    if (fresh.isEmpty) continue;
    return RadiationData.parse({
      ...base,
      'measurements': [
        for (final p in points)
          fresh[p['stationId']] ?? {...p, 'freshness': 'STALE'},
      ],
      'measurementState': fresh.length == points.length ? 'FRESH' : 'STALE',
      'sourceHealth': [
        for (final h in base['sourceHealth'] as List)
          if (h['id'] != 'PAA_MEASUREMENTS') h,
        {
          'id': 'PAA_MEASUREMENTS',
          'state': 'HEALTHY',
          'lastSuccess': utc.toIso8601String(),
          'maxAgeSeconds': 7200,
        },
      ],
    }).data;
  }
  return base;
}
