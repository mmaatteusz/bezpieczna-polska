import 'dart:async';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

import '../pse_energy.dart';
import '../ui/province_outline.dart';
import '../warsaw_time.dart';

class EnergyScreen extends StatefulWidget {
  const EnergyScreen({
    super.key,
    required this.client,
    required this.active,
    required this.openLink,
  });

  final http.Client client;
  final bool active;
  final Future<void> Function(String) openLink;

  @override
  State<EnergyScreen> createState() => _EnergyScreenState();
}

class _EnergyScreenState extends State<EnergyScreen> {
  static const _refreshInterval = Duration(minutes: 1);
  late final AppLifecycleListener _lifecycle;
  Timer? _timer;
  PseEnergyReading? _reading;
  DateTime? _lastAttempt;
  bool _loading = false;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(onStateChange: (_) => _schedule());
    _schedule();
  }

  @override
  void didUpdateWidget(covariant EnergyScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.active != oldWidget.active) _schedule();
  }

  void _schedule() {
    _timer?.cancel();
    _timer = null;
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    if (!widget.active ||
        (lifecycle != null && lifecycle != AppLifecycleState.resumed)) {
      return;
    }
    final lastAttempt = _lastAttempt;
    final delay = lastAttempt == null
        ? Duration.zero
        : _refreshInterval - DateTime.now().difference(lastAttempt);
    if (delay <= Duration.zero) unawaited(_refresh());
    _timer = Timer(delay > Duration.zero ? delay : _refreshInterval, _schedule);
  }

  Future<void> _refresh() async {
    if (_loading) return;
    _lastAttempt = DateTime.now();
    setState(() => _loading = true);
    try {
      final next = await fetchPseEnergy(widget.client);
      if (!mounted) return;
      setState(() {
        final previous = _reading;
        _failed =
            previous != null && next.measuredAt.isBefore(previous.measuredAt);
        if (!_failed) _reading = next;
      });
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    _lifecycle.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final reading = _reading;
    final stale = reading != null && !reading.isFreshAt(DateTime.now());
    final theme = Theme.of(context);
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 720),
        child: RefreshIndicator(
          onRefresh: _refresh,
          child: ListView(
            key: const PageStorageKey('energy'),
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.fromLTRB(18, 12, 18, 20),
            children: [
              Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Bilans mocy Polski',
                          style: theme.textTheme.titleLarge,
                        ),
                        if (reading != null)
                          Text(
                            'Pomiar PSE • ${_measurementTime(reading.measuredAt)}',
                            style: theme.textTheme.bodySmall,
                          ),
                      ],
                    ),
                  ),
                  if (_loading)
                    const Padding(
                      padding: EdgeInsets.all(14),
                      child: SizedBox.square(
                        dimension: 20,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          semanticsLabel: 'Pobieranie danych PSE',
                        ),
                      ),
                    )
                  else
                    IconButton(
                      onPressed: _refresh,
                      icon: const Icon(Icons.refresh),
                      tooltip: 'Odśwież dane PSE',
                    ),
                ],
              ),
              if (_failed || stale)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Text(
                    reading == null
                        ? 'Dane PSE są chwilowo niedostępne.'
                        : stale
                        ? 'Ostatni odczyt PSE ma ponad 5 minut.'
                        : 'Brak nowego odczytu. Wyświetlamy ostatnie dane.',
                    style: TextStyle(color: theme.colorScheme.tertiary),
                  ),
                ),
              if (reading != null) ...[
                _EnergyCard(
                  children: [
                    _PowerRow(
                      'Produkcja',
                      reading.generationMw,
                      prominent: true,
                    ),
                    _PowerRow(
                      'Zapotrzebowanie',
                      reading.demandMw,
                      prominent: true,
                    ),
                  ],
                ),
                _EnergyCard(
                  title: 'Wymiana transgraniczna',
                  children: [
                    _FlowMap(reading.flows),
                    const Divider(),
                    _PowerRow('Import razem', reading.importedMw),
                    _PowerRow('Eksport razem', reading.exportedMw),
                    if (reading.importedMw case final imported?)
                      if (reading.exportedMw case final exported?)
                        _PowerRow(
                          switch (imported - exported) {
                            > 0 => 'Saldo · import',
                            < 0 => 'Saldo · eksport',
                            _ => 'Saldo wymiany',
                          },
                          (imported - exported).abs(),
                          prominent: true,
                        ),
                  ],
                ),
                _EnergyCard(
                  title: 'Produkcja według źródeł',
                  children: [
                    for (final source in GenerationSource.values)
                      _PowerRow(source.label, reading.mix[source]),
                  ],
                ),
                _EnergyCard(
                  title: 'Przepływy według kraju',
                  children: [
                    for (final neighbour in EnergyNeighbour.values)
                      _FlowRow(neighbour, reading.flows[neighbour]),
                  ],
                ),
              ] else if (!_failed)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 12),
                  child: Text('Pobieramy dane o produkcji i wymianie energii.'),
                ),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  onPressed: () =>
                      unawaited(widget.openLink(pseEnergySourceUrl)),
                  icon: const Icon(Icons.open_in_new, size: 18),
                  label: const Text('Źródło danych · PSE'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

String _measurementTime(DateTime instant) {
  final date = warsawWallClock(instant);
  String two(int value) => '$value'.padLeft(2, '0');
  return '${two(date.day)}.${two(date.month)}.${date.year}, '
      '${two(date.hour)}:${two(date.minute)}:${two(date.second)}';
}

String _formatPower(double mw) {
  final parts = mw.toStringAsFixed(1).split('.');
  final integer = parts.first.replaceAll(
    RegExp(r'\B(?=(\d{3})+(?!\d))'),
    '\u202f',
  );
  return parts.last == '0' ? '$integer MW' : '$integer,${parts.last} MW';
}

class _EnergyCard extends StatelessWidget {
  const _EnergyCard({this.title, required this.children});

  final String? title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Card(
    margin: const EdgeInsets.symmetric(vertical: 6),
    child: Padding(
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (title case final heading?)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Text(
                heading,
                style: Theme.of(context).textTheme.titleMedium,
              ),
            ),
          ...children,
        ],
      ),
    ),
  );
}

class _PowerRow extends StatelessWidget {
  const _PowerRow(this.label, this.mw, {this.prominent = false});

  final String label;
  final double? mw;
  final bool prominent;

  @override
  Widget build(BuildContext context) {
    final value = mw;
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        children: [
          Expanded(flex: 3, child: Text(label)),
          const SizedBox(width: 8),
          Expanded(
            flex: 2,
            child: Text(
              value == null ? 'Brak danych' : _formatPower(value),
              textAlign: TextAlign.end,
              style: prominent
                  ? theme.textTheme.titleMedium
                  : theme.textTheme.labelLarge,
            ),
          ),
        ],
      ),
    );
  }
}

class _FlowRow extends StatelessWidget {
  const _FlowRow(this.neighbour, this.mw);

  final EnergyNeighbour neighbour;
  final double? mw;

  @override
  Widget build(BuildContext context) {
    final value = mw;
    if (value == null) return _PowerRow(neighbour.label, null);
    final direction = switch (value) {
      > 0 => 'Import',
      < 0 => 'Eksport',
      _ => 'Bez przepływu',
    };
    return _PowerRow('${neighbour.label} · $direction', value.abs());
  }
}

const _mapPositions = <EnergyNeighbour, Alignment>{
  EnergyNeighbour.sweden: Alignment(-0.2, -0.94),
  EnergyNeighbour.lithuania: Alignment(0.94, -0.69),
  EnergyNeighbour.germany: Alignment(-0.98, -0.12),
  EnergyNeighbour.ukraine: Alignment(0.98, 0.39),
  EnergyNeighbour.czechia: Alignment(-0.65, 0.91),
  EnergyNeighbour.slovakia: Alignment(0.48, 0.94),
};

class _FlowMap extends StatelessWidget {
  const _FlowMap(this.flows);

  final Map<EnergyNeighbour, double> flows;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return ExcludeSemantics(
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 375),
            child: AspectRatio(
              aspectRatio: 1.36,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: colors.surfaceContainerLow,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    const FractionallySizedBox(
                      widthFactor: 0.56,
                      heightFactor: 0.60,
                      child: FittedBox(
                        child: ProvinceOutline(
                          region: null,
                          size: Size(180, 146),
                        ),
                      ),
                    ),
                    CustomPaint(painter: _FlowArrows(flows, colors)),
                    const Center(
                      child: Text(
                        'PL',
                        style: TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    for (final entry in _mapPositions.entries)
                      Align(
                        alignment: entry.value,
                        child: Padding(
                          padding: const EdgeInsets.all(5),
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              color: colors.surfaceContainerLowest,
                              border: Border.all(color: colors.outlineVariant),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 3,
                              ),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    entry.key.code,
                                    style: Theme.of(
                                      context,
                                    ).textTheme.labelLarge,
                                    textScaler: TextScaler.noScaling,
                                  ),
                                  Text(
                                    switch (flows[entry.key]) {
                                      final mw? => _formatPower(mw.abs()),
                                      null => '–',
                                    },
                                    style: Theme.of(
                                      context,
                                    ).textTheme.labelSmall,
                                    textScaler: TextScaler.noScaling,
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _FlowArrows extends CustomPainter {
  const _FlowArrows(this.flows, this.colors);

  final Map<EnergyNeighbour, double> flows;
  final ColorScheme colors;

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    for (final entry in _mapPositions.entries) {
      final mw = flows[entry.key];
      if (mw == null || mw == 0) continue;
      final country = entry.value.alongSize(size);
      final inside = Offset.lerp(center, country, 0.28)!;
      final outside = Offset.lerp(center, country, 0.54)!;
      final from = mw > 0 ? outside : inside;
      final to = mw > 0 ? inside : outside;
      final vector = to - from;
      final unit = vector / vector.distance;
      final wing = Offset(-unit.dy, unit.dx) * 5;
      final base = to - unit * 8;
      final arrow = Path()
        ..moveTo(from.dx, from.dy)
        ..lineTo(to.dx, to.dy)
        ..moveTo(base.dx + wing.dx, base.dy + wing.dy)
        ..lineTo(to.dx, to.dy)
        ..lineTo(base.dx - wing.dx, base.dy - wing.dy);
      final paint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round;
      canvas.drawPath(
        arrow,
        paint
          ..color = colors.surfaceContainerLow
          ..strokeWidth = 5,
      );
      canvas.drawPath(
        arrow,
        paint
          ..color = (mw > 0 ? colors.primary : colors.tertiary)
          ..strokeWidth = 2.5,
      );
    }
  }

  @override
  bool shouldRepaint(_FlowArrows oldDelegate) =>
      flows != oldDelegate.flows || colors != oldDelegate.colors;
}
