import 'dart:convert';

double microDose(num value, String unit) => switch (unit) {
  'nSv/h' => value / 1000,
  'µSv/h' => value.toDouble(),
  _ => throw const FormatException('Nieznana jednostka PAA'),
};

typedef DoseSample = (int, double);

List<DoseSample> doseHistory(Map station, DateTime now, [Object? local]) {
  final end = now.millisecondsSinceEpoch;
  final start = end - const Duration(hours: 24).inMilliseconds;
  final samples = <int, double>{};
  final latest = DateTime.parse(
    station['measuredAt'] as String,
  ).millisecondsSinceEpoch;
  for (final rows in [local, station['history']]) {
    if (rows is! List) continue;
    for (final row in rows) {
      if (row case [int t, num value]) {
        if (t >= start &&
            t < latest &&
            t <= end &&
            value.isFinite &&
            value >= 0) {
          samples[t] = value.toDouble();
        }
      }
    }
  }
  if (latest >= start && latest <= end) {
    samples[latest] = microDose(
      station['value'] as num,
      station['unit'] as String,
    );
  }
  final times = samples.keys.toList()..sort();
  return [for (final t in times) (t, samples[t]!)];
}

String stationKey(Map p) =>
    jsonEncode([p['stationId'], p['latitude'], p['longitude']]);

Map readDoseCache(String? raw) {
  try {
    return raw == null ? {} : jsonDecode(raw) as Map;
  } catch (_) {
    return {};
  }
}

String mergeDoseCache(List points, String? raw, DateTime now) {
  final old = readDoseCache(raw);
  final updated = <String, List>{};
  for (final p in points.cast<Map>()) {
    final key = stationKey(p);
    final prior = old[key];
    final end = now.millisecondsSinceEpoch;
    final merged = <int, double>{};
    if (prior is List) {
      for (final row in prior) {
        if (row case [int t, num value]) {
          if (t >= end - 86400000 && t <= end && value >= 0 && value.isFinite) {
            merged[t] = value.toDouble();
          }
        }
      }
    }
    for (final (t, v) in doseHistory(p, now)) {
      merged[t] = v;
    }
    final times = merged.keys.toList()..sort();
    final rows = times.reversed.take(289).map((t) => (t, merged[t]!));
    updated[key] = [
      for (final sample in rows) [sample.$1, sample.$2],
    ];
  }
  return jsonEncode(updated);
}
