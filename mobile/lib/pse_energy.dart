import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

const pseEnergySourceUrl = 'https://www.pse.pl/dane-systemowe';
final _pseEnergyApi = Uri.https('www.pse.pl', '/transmissionMapService');

enum GenerationSource {
  thermal('cieplne', 'Elektrownie cieplne'),
  onshore('ladowewiatrowe', 'Wiatr na lądzie'),
  offshore('morskiewiatrowe', 'Wiatr na morzu'),
  solar('PV', 'Fotowoltaika'),
  hydro('wodne', 'Elektrownie wodne'),
  otherRenewable('inne', 'Pozostałe OZE');

  const GenerationSource(this.field, this.label);
  final String field;
  final String label;
}

enum EnergyNeighbour {
  sweden('SE', 'Szwecja'),
  lithuania('LT', 'Litwa'),
  germany('DE', 'Niemcy'),
  ukraine('UA', 'Ukraina'),
  czechia('CZ', 'Czechy'),
  slovakia('SK', 'Słowacja');

  const EnergyNeighbour(this.code, this.label);
  final String code;
  final String label;
}

class PseEnergyReading {
  const PseEnergyReading._({
    required this.measuredAt,
    required this.generationMw,
    required this.demandMw,
    required this.mix,
    required this.flows,
  });

  final DateTime measuredAt;
  final double generationMw;
  final double demandMw;
  final Map<GenerationSource, double> mix;

  // Positive values are physical imports into Poland, negative are exports.
  final Map<EnergyNeighbour, double> flows;

  double? get importedMw => flows.length == EnergyNeighbour.values.length
      ? flows.values
            .where((mw) => mw > 0)
            .fold<double>(0.0, (sum, mw) => sum + mw)
      : null;

  double? get exportedMw => flows.length == EnergyNeighbour.values.length
      ? flows.values
            .where((mw) => mw < 0)
            .fold<double>(0.0, (sum, mw) => sum - mw)
      : null;

  bool isFreshAt(DateTime now) =>
      now.difference(measuredAt) <= const Duration(minutes: 5);

  static PseEnergyReading parse(Object? payload, {required DateTime now}) {
    if (payload is! Map ||
        (payload['status'] != '0' && payload['status'] != 0)) {
      throw const FormatException('PSE nie udostępnia odczytu');
    }
    final timestamp = payload['timestamp'];
    final data = payload['data'];
    if (timestamp is! int ||
        timestamp <= 0 ||
        timestamp >
            now.add(const Duration(minutes: 2)).millisecondsSinceEpoch ||
        data is! Map) {
      throw const FormatException('Nieprawidłowy odczyt PSE');
    }
    final summary = data['podsumowanie'];
    final transfers = data['przesyly'];
    if (summary is! Map || transfers is! List) {
      throw const FormatException('Nieprawidłowy odczyt PSE');
    }
    final generation = _nonNegativePower(summary['generacja']);
    final demand = _nonNegativePower(summary['zapotrzebowanie']);
    if (generation == null || demand == null) {
      throw const FormatException('Brak bilansu mocy PSE');
    }
    final mix = <GenerationSource, double>{};
    for (final source in GenerationSource.values) {
      final value = _nonNegativePower(summary[source.field]);
      if (value != null) mix[source] = value;
    }
    final flows = <EnergyNeighbour, double>{};
    for (final neighbour in EnergyNeighbour.values) {
      final matching = transfers.where(
        (row) => row is Map && row['id'] == neighbour.code,
      );
      if (matching.length != 1) continue;
      final value = (matching.single as Map)['wartosc'];
      if (value is num && value.isFinite) flows[neighbour] = value.toDouble();
    }
    return PseEnergyReading._(
      measuredAt: DateTime.fromMillisecondsSinceEpoch(timestamp, isUtc: true),
      generationMw: generation,
      demandMw: demand,
      mix: Map.unmodifiable(mix),
      flows: Map.unmodifiable(flows),
    );
  }
}

double? _nonNegativePower(Object? value) =>
    value is num && value.isFinite && value >= 0 ? value.toDouble() : null;

Future<PseEnergyReading> fetchPseEnergy(http.Client client) async {
  final abort = Completer<void>();
  final request = http.AbortableRequest(
    'GET',
    _pseEnergyApi,
    abortTrigger: abort.future,
  )..followRedirects = false;
  final response = await client
      .send(request)
      .then(http.Response.fromStream)
      .timeout(
        const Duration(seconds: 8),
        onTimeout: () {
          abort.complete();
          throw TimeoutException('Przekroczono czas oczekiwania na PSE');
        },
      );
  if (response.statusCode != 200) {
    throw http.ClientException(
      'PSE HTTP ${response.statusCode}',
      _pseEnergyApi,
    );
  }
  return PseEnergyReading.parse(
    jsonDecode(utf8.decode(response.bodyBytes)),
    now: DateTime.now(),
  );
}
