import 'package:flutter/material.dart';

import 'dose_history.dart';
import 'model.dart';
import 'radiation.dart';

String _value(double v) {
  final fixed = v.toStringAsFixed(3);
  return (double.parse(fixed) == v ? fixed : v.toString()).replaceAll('.', ',');
}

class DoseSheet extends StatelessWidget {
  const DoseSheet({
    super.key,
    required this.point,
    required this.band,
    required this.samples,
    required this.now,
  });
  final Map point;
  final DoseBand band;
  final List<DoseSample> samples;
  final DateTime now;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final dose = microDose(point['value'] as num, point['unit'] as String);
    final age = now.difference(DateTime.parse(point['measuredAt'] as String));
    final ageLabel = age.isNegative
        ? 'czas do sprawdzenia'
        : '${age.inHours} godz. ${age.inMinutes.remainder(60)} min temu';
    final recent = band != DoseBand.stale && samples.length >= 2;
    final delta = recent
        ? samples.last.$2 - samples[samples.length - 2].$2
        : 0.0;
    final previous = recent
        ? DateTime.fromMillisecondsSinceEpoch(samples[samples.length - 2].$1)
        : null;
    final trend = delta > 0
        ? 'Wzrost'
        : delta < 0
        ? 'Spadek'
        : 'Bez zmian';
    final values = samples.map((p) => p.$2);
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('PAA  •  ${point['name']}', style: theme.textTheme.titleLarge),
            const SizedBox(height: 8),
            Row(
              children: [
                Icon(
                  band == DoseBand.stale
                      ? Icons.radio_button_unchecked
                      : Icons.circle,
                  color: DoseBand.forReading(dose, 'µSv/h').color,
                  size: 18,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '${_value(dose)} µSv/h',
                    style: theme.textTheme.headlineSmall,
                  ),
                ),
              ],
            ),
            Text('Pomiar: ${stamp(point['measuredAt'])}'),
            Text(
              band == DoseBand.stale
                  ? 'Ostatni zapis • $ageLabel. Aktualność niepotwierdzona.'
                  : '${band.description} • ${band.label} µSv/h',
            ),
            if (point['directPaa'] == true)
              const Text('Odczyt bezpośrednio z PAA'),
            if (band.verify)
              const Padding(
                padding: EdgeInsets.only(top: 10),
                child: Text(
                  'Powyżej 0,3 µSv/h przyczyna wzrostu wymaga weryfikacji. Sprawdź komunikaty PAA w zakładce Alerty.',
                  style: TextStyle(fontWeight: FontWeight.w600),
                ),
              ),
            const SizedBox(height: 18),
            Text(
              'Ostatnie 24 godziny • µSv/h',
              style: theme.textTheme.titleMedium,
            ),
            if (samples.isEmpty)
              const Text('Brak pomiarów z ostatnich 24 godzin.')
            else ...[
              if (recent)
                Row(
                  children: [
                    Icon(
                      delta > 0
                          ? Icons.north_east
                          : delta < 0
                          ? Icons.south_east
                          : Icons.east,
                      size: 19,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        '$trend względem pomiaru z ${stamp(previous!.toIso8601String())}',
                      ),
                    ),
                  ],
                )
              else
                Text(
                  band == DoseBand.stale
                      ? 'Brak aktualnego trendu.'
                      : 'Trend pojawi się po kolejnym pomiarze.',
                ),
              const SizedBox(height: 12),
              Text('Maks. ${_value(values.reduce((a, b) => a > b ? a : b))}'),
              SizedBox(
                width: double.infinity,
                height: 108,
                child: CustomPaint(
                  painter: _DosePlot(samples, now, theme.colorScheme.onSurface),
                ),
              ),
              Text('Min. ${_value(values.reduce((a, b) => a < b ? a : b))}'),
              const Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [Text('−24 h'), Text('−12 h'), Text('Teraz')],
              ),
              Text(
                'Liczba pomiarów: ${samples.length}',
                style: theme.textTheme.bodySmall,
              ),
            ],
            const Divider(),
            const Text('Pomiar nie jest alarmem.'),
          ],
        ),
      ),
    );
  }
}

class _DosePlot extends CustomPainter {
  _DosePlot(this.samples, this.now, this.ink);
  final List<DoseSample> samples;
  final DateTime now;
  final Color ink;
  @override
  void paint(Canvas canvas, Size size) {
    final low = samples.map((s) => s.$2).reduce((a, b) => a < b ? a : b);
    final high = samples.map((s) => s.$2).reduce((a, b) => a > b ? a : b);
    final pen = Paint()..color = ink.withValues(alpha: 0.22);
    for (final fraction in [0.0, 0.5, 1.0]) {
      final y = 5 + fraction * (size.height - 10);
      canvas.drawLine(Offset(0, y), Offset(size.width, y), pen);
    }
    Offset? last;
    int? time;
    for (final (t, v) in samples) {
      final x =
          5 +
          (size.width - 10) * (1 - (now.millisecondsSinceEpoch - t) / 86400000);
      final y = high == low
          ? size.height / 2
          : 5 + (size.height - 10) * (high - v) / (high - low);
      final at = Offset(x, y);
      if (last != null && time != null && t - time <= 5400000) {
        canvas.drawLine(
          last,
          at,
          pen
            ..color = ink.withValues(alpha: 0.6)
            ..strokeWidth = 1.6,
        );
      }
      canvas.drawCircle(at, 4, pen..color = ink);
      canvas.drawCircle(
        at,
        3,
        pen..color = DoseBand.forReading(v, 'µSv/h').color,
      );
      last = at;
      time = t;
    }
  }

  @override
  bool shouldRepaint(_DosePlot old) =>
      old.samples != samples || old.now != now || old.ink != ink;
}
