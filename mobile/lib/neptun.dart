import 'dart:async';
import 'dart:convert';
import 'dart:math' show Point;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:maplibre_gl/maplibre_gl.dart';

import 'map_interaction.dart';
import 'map_render_queue.dart';
import 'model.dart';
import 'neptun_aviation.dart';
import 'neptun_history_replay.dart';
import 'neptun_live_flights.dart';
import 'neptun_markers.dart';
import 'neptun_passenger_board.dart';
import 'neptun_warnings.dart';
import 'ukraine.dart';

export 'neptun_markers.dart' show neptunIconPng, neptunMapIconId;

class NeptunData {
  final Map<String, dynamic> data;
  NeptunData._(this.data);

  factory NeptunData.parse(dynamic input) {
    if (input is! Map) throw const FormatException('Niepoprawne dane NEPTUN');
    final m = Map<String, dynamic>.from(input);
    final delay = m['safetyDelayHours'],
        minimum = m['minimumPublishedPrecisionKm'];
    if (m['schemaVersion'] != 2 ||
        m['mode'] != 'LIVE_AND_HISTORY' ||
        delay is! num ||
        delay < 24 ||
        minimum is! num ||
        minimum < 10 ||
        m['tracks'] is! List ||
        (m['tracks'] as List).length > 500 ||
        m['map'] is! Map ||
        m['map']['type'] != 'FeatureCollection' ||
        m['map']['features'] is! List ||
        m['live'] is! Map) {
      throw const FormatException('Nieobsługiwany kontrakt NEPTUN');
    }
    final server = DateTime.parse(m['serverTime'] as String);
    final cutoff = server.subtract(Duration(hours: delay.toInt()));
    final live = Map<String, dynamic>.from(m['live'] as Map);
    for (final key in [
      'lastSuccessfulSyncAt',
      'sourceServerTime',
      'validUntil',
    ]) {
      final value = live[key];
      if (value != null && value is! String) {
        throw const FormatException('Niepoprawny czas live NEPTUN');
      }
      if (value is String) DateTime.parse(value);
    }
    if (!{
          'LIVE',
          'STALE',
          'DOWN',
          'NOT_CONFIGURED',
          'UNAVAILABLE',
        }.contains(live['state']) ||
        live['sourceUrl'] is! String ||
        Uri.tryParse(live['sourceUrl'] as String)?.scheme != 'https' ||
        live['threats'] is! List ||
        (live['threats'] as List).length > 5000 ||
        live['map'] is! Map ||
        live['map']['type'] != 'FeatureCollection' ||
        live['map']['features'] is! List) {
      throw const FormatException('Niepoprawny live NEPTUN');
    }
    final liveIds = <String>{};
    for (final raw in live['threats'] as List) {
      if (raw is! Map) {
        throw const FormatException('Niepoprawne zagrożenie NEPTUN');
      }
      final t = Map<String, dynamic>.from(raw);
      if (t['id'] is! String ||
          !liveIds.add(t['id'] as String) ||
          ![
            'uav',
            'fpv',
            'recon',
            'missile',
            'ballistic',
            'kab',
            'mig31k',
            'unknown',
          ].contains(t['type']) ||
          t['title'] !=
              const {
                'uav': 'BSP / dron',
                'fpv': 'FPV / dron',
                'recon': 'Obiekt rozpoznawczy',
                'missile': 'Rakieta',
                'ballistic': 'Zagrożenie balistyczne',
                'kab': 'Kierowana bomba lotnicza',
                'mig31k': 'MiG-31K',
                'unknown': 'Nieokreślone zagrożenie',
              }[t['type']] ||
          !['low', 'medium', 'high'].contains(t['confidenceLevel']) ||
          !['active', 'stale'].contains(t['status']) ||
          t['updatedAt'] is! String ||
          t.containsKey('heading') ||
          t.containsKey('velocity') ||
          t.containsKey('confirmedAt') ||
          t.containsKey('positionQuality') ||
          t.containsKey('explanationShort') ||
          t.containsKey('locality') ||
          t.containsKey('district') ||
          t.containsKey('trail') ||
          t.containsKey('lifecycle') ||
          t.containsKey('displayConfidence') ||
          t.containsKey('presumptiveCourse') ||
          t.containsKey('destination') ||
          t.containsKey('sea') ||
          t.containsKey('regionKey')) {
        throw const FormatException('Niepoprawny live NEPTUN');
      }
      DateTime.parse(t['updatedAt'] as String);
      final lat = t['latitude'],
          lon = t['longitude'],
          precision = t['precisionKm'];
      final areaOnly = t['areaOnly'] == true;
      if ((lat == null) != (lon == null) ||
          (lat == null) != (precision == null) ||
          (lat != null &&
              (lat is! num ||
                  lon is! num ||
                  precision is! num ||
                  !lat.isFinite ||
                  !lon.isFinite ||
                  !precision.isFinite ||
                  lat.abs() > 90 ||
                  lon.abs() > 180 ||
                  precision < minimum)) ||
          (areaOnly && (lat != null || lon != null))) {
        throw const FormatException('Zbyt dokładna lub błędna pozycja NEPTUN');
      }
    }
    for (final rawFeature in live['map']['features'] as List) {
      if (rawFeature is! Map ||
          rawFeature['geometry'] is! Map ||
          rawFeature['geometry']['type'] != 'Point' ||
          rawFeature['geometry']['coordinates'] is! List ||
          (rawFeature['geometry']['coordinates'] as List).length != 2 ||
          rawFeature['properties'] is! Map ||
          rawFeature['properties']['live'] != true ||
          rawFeature['properties']['coarse'] != true ||
          ![
            'uav',
            'fpv',
            'recon',
            'missile',
            'ballistic',
            'kab',
            'mig31k',
            'unknown',
          ].contains(rawFeature['properties']['type']) ||
          rawFeature['properties'].containsKey('heading') ||
          rawFeature['properties'].containsKey('velocity') ||
          rawFeature['properties'].containsKey('prediction') ||
          rawFeature['properties'].containsKey('locality') ||
          rawFeature['properties'].containsKey('district') ||
          rawFeature['properties'].containsKey('explanationShort') ||
          rawFeature['properties'].containsKey('trail') ||
          rawFeature['properties'].containsKey('presumptiveCourse') ||
          rawFeature['properties'].containsKey('destination') ||
          !liveIds.contains(rawFeature['properties']['threatId'])) {
        throw const FormatException('Niepoprawna mapa live NEPTUN');
      }
      final matchingThreat = (live['threats'] as List).cast<Map>().firstWhere(
        (threat) => threat['id'] == rawFeature['properties']['threatId'],
      );
      if (matchingThreat['type'] != rawFeature['properties']['type']) {
        throw const FormatException('Niezgodny typ ikony NEPTUN');
      }
    }

    final ids = <String>{};
    for (final raw in m['tracks'] as List) {
      if (raw is! Map) throw const FormatException('Niepoprawny ślad NEPTUN');
      final t = Map<String, dynamic>.from(raw);
      if (t['id'] is! String ||
          !(t['id'] as String).startsWith('NEPTUN-') ||
          !ids.add(t['id'] as String) ||
          t['title'] is! String ||
          t['description'] is! String ||
          t['lifecycle'] != 'ENDED' ||
          ![
            'CONFIRMED',
            'PROBABLE',
            'UNVERIFIED',
            'REFUTED',
            'DISPUTED',
          ].contains(t['verification']) ||
          t['endedAt'] is! String ||
          t['observations'] is! List ||
          (t['observations'] as List).isEmpty ||
          (t['observations'] as List).length > 100) {
        throw const FormatException('Niepoprawny ślad NEPTUN');
      }
      final ended = DateTime.parse(t['endedAt'] as String);
      if (ended.isAfter(cutoff)) {
        throw const FormatException('Ślad NEPTUN nie jest historyczny');
      }
      if (t['startedAt'] != null) {
        final started = DateTime.parse(t['startedAt'] as String);
        if (started.isAfter(ended)) {
          throw const FormatException('Niepoprawny czas śladu');
        }
      }
      DateTime? previous;
      for (final rawObservation in t['observations'] as List) {
        if (rawObservation is! Map) {
          throw const FormatException('Niepoprawna obserwacja NEPTUN');
        }
        final o = Map<String, dynamic>.from(rawObservation);
        if (o['observedAt'] is! String) {
          throw const FormatException('Brak czasu obserwacji NEPTUN');
        }
        final observed = DateTime.parse(o['observedAt'] as String);
        if (previous != null && observed.isBefore(previous)) {
          throw const FormatException('Niechronologiczne obserwacje NEPTUN');
        }
        if (observed.isAfter(ended)) {
          throw const FormatException('Obserwacja po zakończeniu śladu');
        }
        previous = observed;
        final lat = o['latitude'],
            lon = o['longitude'],
            precision = o['precisionKm'];
        final hasCoordinates = lat != null || lon != null;
        if ((lat == null) != (lon == null) ||
            (hasCoordinates && precision == null) ||
            (!hasCoordinates && precision != null) ||
            (lat != null && (lat is! num || !lat.isFinite || lat.abs() > 90)) ||
            (lon != null &&
                (lon is! num || !lon.isFinite || lon.abs() > 180)) ||
            (precision != null &&
                (precision is! num ||
                    !precision.isFinite ||
                    precision < minimum))) {
          throw const FormatException(
            'Zbyt dokładna lub błędna geometria NEPTUN',
          );
        }
        final source = o['source'];
        if (source is! Map ||
            source['id'] is! String ||
            source['name'] is! String ||
            source['url'] is! String ||
            source['origin'] is! String) {
          throw const FormatException('Brak pochodzenia obserwacji NEPTUN');
        }
      }
    }
    for (final rawFeature in m['map']['features'] as List) {
      if (rawFeature is! Map ||
          rawFeature['geometry'] is! Map ||
          rawFeature['geometry']['type'] != 'LineString' ||
          rawFeature['geometry']['coordinates'] is! List ||
          (rawFeature['geometry']['coordinates'] as List).length < 2 ||
          rawFeature['properties'] is! Map ||
          rawFeature['properties']['historicalOnly'] != true ||
          !ids.contains(rawFeature['properties']['trackId'])) {
        throw const FormatException('Niepoprawna mapa NEPTUN');
      }
      for (final p in rawFeature['geometry']['coordinates'] as List) {
        if (p is! List ||
            p.length != 2 ||
            p[0] is! num ||
            p[1] is! num ||
            !(p[0] as num).isFinite ||
            !(p[1] as num).isFinite ||
            (p[0] as num).abs() > 180 ||
            (p[1] as num).abs() > 90) {
          throw const FormatException('Niepoprawny punkt mapy NEPTUN');
        }
      }
    }
    return NeptunData._(m);
  }

  Map<String, dynamic> get live =>
      Map<String, dynamic>.from(data['live'] as Map);
  List<Map<String, dynamic>> get liveThreats => (live['threats'] as List)
      .map((e) => Map<String, dynamic>.from(e as Map))
      .toList();
  List<Map<String, dynamic>> get tracks => (data['tracks'] as List)
      .map((e) => Map<String, dynamic>.from(e as Map))
      .toList();

  bool isFreshLive(DateTime now) {
    if (live['state'] != 'LIVE') return false;
    final sync = DateTime.tryParse(
      live['lastSuccessfulSyncAt']?.toString() ?? '',
    );
    final validUntil = DateTime.tryParse(live['validUntil']?.toString() ?? '');
    if (sync == null || validUntil == null) return false;
    if (sync.isAfter(now.add(const Duration(seconds: 30)))) return false;
    return validUntil.isAfter(now);
  }
}

String neptunTypeLabel(String value) => switch (value) {
  'uav' => 'BSP / dron',
  'fpv' => 'FPV / dron',
  'recon' => 'Rozpoznanie',
  'missile' => 'Rakieta',
  'ballistic' => 'Balistyka',
  'kab' => 'KAB',
  'mig31k' => 'MiG-31K',
  _ => 'Nieokreślone',
};

Future<void> _registerNeptunMapIcons(
  MapLibreMapController controller,
  double pixelRatio,
) async {
  for (final type in neptunMarkerTypes) {
    await controller.addImage(
      neptunMapIconId(type),
      await neptunIconPng(type, pixelRatio: pixelRatio),
    );
  }
}

Map<String, dynamic>? neptunThreatForFeature(NeptunData data, dynamic feature) {
  if (feature is! Map || feature['properties'] is! Map) return null;
  final id = feature['properties']['threatId'];
  if (id is! String || id.isEmpty) return null;
  for (final threat in data.liveThreats) {
    if (threat['id'] == id) return threat;
  }
  return null;
}

List<Map<String, dynamic>> neptunLiveMarkerFeatures(NeptunData data) {
  final threats = {
    for (final item in data.liveThreats) item['id'] as String: item,
  };
  final markers = <String, Map<String, dynamic>>{};
  for (final feature in (data.live['map']['features'] as List).cast<Map>()) {
    final id = feature['properties']['threatId'] as String;
    final threat = threats[id]!;
    if (threat['latitude'] == null) continue;
    markers[id] = {
      'type': 'Feature',
      'id': feature['id'],
      'geometry': {
        'type': 'Point',
        'coordinates': [threat['longitude'], threat['latitude']],
      },
      'properties': {
        'threatId': id,
        'type': threat['type'],
        'pulse': threat['status'] == 'active' && threat['advisory'] != true,
      },
    };
  }
  final sortedIds = markers.keys.toList()..sort();
  return [for (final id in sortedIds) markers[id]!];
}

({double radius, double opacity}) neptunMarkerPulse(Duration elapsed) {
  final phase = (elapsed.inMilliseconds % 2800) / 2800;
  final fadeIn = (phase * 9).clamp(0.0, 1.0);
  final fadeOut = (1 - phase) * (1 - phase);
  return (radius: 15 + 10 * (1 - fadeOut), opacity: 0.62 * fadeIn * fadeOut);
}

final _pulseColors = [
  'match',
  ['get', 'type'],
  for (final type in neptunMarkerTypes.where((type) => type != 'unknown')) ...[
    type,
    '#${neptunMarkerAccent(type).toARGB32().toRadixString(16).substring(2)}',
  ],
  '#a7b9c8',
];

CircleLayerProperties _pulseLayer({double radius = 15, double opacity = 0}) =>
    CircleLayerProperties(
      circleRadius: radius,
      circleOpacity: 0,
      circleStrokeColor: _pulseColors,
      circleStrokeWidth: 1.4,
      circleStrokeOpacity: opacity,
    );

class NeptunScreen extends StatefulWidget {
  final DataRepository repository;
  final void Function(String) openSource;
  final bool showMap;
  const NeptunScreen({
    super.key,
    required this.repository,
    required this.openSource,
    this.showMap = true,
  });

  @override
  State<NeptunScreen> createState() => _NeptunScreenState();
}

class _NeptunScreenState extends State<NeptunScreen> {
  NeptunData? snapshot;
  bool loading = false, online = false, refreshing = false;
  String? error;
  Timer? timer, warningsTimer;
  PolishWarningMapData? poland;
  UkraineData? ukraine;
  bool polandOnline = false, ukraineOnline = false;
  bool refreshingWarnings = false, showWarnings = true;

  @override
  void initState() {
    super.initState();
    snapshot = widget.repository.cachedNeptun();
    if (widget.showMap) {
      poland = widget.repository.cachedPolishWarningMap();
      ukraine = widget.repository.cachedUkraine();
      unawaited(refreshWarnings());
      warningsTimer = Timer.periodic(
        const Duration(seconds: 45),
        (_) => unawaited(refreshWarnings()),
      );
    }
    if (widget.repository.api.isNotEmpty) unawaited(refresh());
    timer = Timer.periodic(const Duration(seconds: 5), (_) {
      if (mounted && widget.repository.api.isNotEmpty) {
        unawaited(refresh(silent: true));
      }
    });
  }

  @override
  void dispose() {
    timer?.cancel();
    warningsTimer?.cancel();
    super.dispose();
  }

  Future<void> refreshWarnings() async {
    if (!mounted ||
        !widget.showMap ||
        refreshingWarnings ||
        widget.repository.api.isEmpty) {
      return;
    }
    refreshingWarnings = true;
    final repository = widget.repository;
    final generation = repository.dataGeneration;
    bool isCurrent() =>
        mounted &&
        widget.repository == repository &&
        repository.dataGeneration == generation;
    try {
      await Future.wait([
        repository.refreshPolishWarningMap().then<void>(
          (result) {
            if (isCurrent()) {
              setState(() {
                poland = result;
                polandOnline = true;
              });
            }
          },
          onError: (Object _) {
            if (isCurrent()) setState(() => polandOnline = false);
          },
        ),
        repository.refreshUkraine().then<void>(
          (result) {
            if (isCurrent()) {
              setState(() {
                ukraine = result;
                ukraineOnline = true;
              });
            }
          },
          onError: (Object _) {
            if (isCurrent()) setState(() => ukraineOnline = false);
          },
        ),
      ]);
    } finally {
      refreshingWarnings = false;
    }
  }

  Future<void> refreshDisplay() async {
    await Future.wait([refresh(), refreshWarnings()]);
  }

  Future<void> refresh({bool silent = false}) async {
    if (refreshing) return;
    refreshing = true;
    if (!silent) {
      setState(() {
        loading = true;
        error = null;
      });
    }
    try {
      final result = await widget.repository.refreshNeptun();
      if (!mounted) return;
      setState(() {
        snapshot = result;
        online = true;
        error = null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        online = false;
        error = apiFailureMessage(e);
      });
    } finally {
      refreshing = false;
      if (!silent && mounted) setState(() => loading = false);
    }
  }

  String when(dynamic value) => value is String ? stamp(value) : 'Nie podano';

  String typeLabel(String value) => neptunTypeLabel(value);

  Widget liveCard(Map<String, dynamic> t, {required bool current}) {
    final location = (t['region'] as String?)?.trim() ?? '';
    final precision = t['precisionKm'];
    return Card(
      child: ListTile(
        leading: t['advisory'] == true
            ? const Icon(Icons.info_outline)
            : NeptunMarkerGlyph(type: t['type'] as String),
        title: Text(t['title'] as String),
        subtitle: Text(
          '${typeLabel(t['type'] as String)}'
          '${location.isEmpty ? '' : ' • $location'}\n'
          '${t['advisory'] == true
              ? 'Obserwacja informacyjna'
              : current
              ? 'Aktywne zagrożenie w feedzie NEPTUN'
              : 'Ostatnio pobrany wpis NEPTUN'}'
          ' • aktualizacja ${when(t['updatedAt'])}'
          '${precision == null ? '' : ' • pozycja zgrubna ≥ $precision km'}',
        ),
        isThreeLine: true,
      ),
    );
  }

  Widget trackCard(Map<String, dynamic> t) {
    final observations = (t['observations'] as List).cast<Map>();
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                Chip(label: Text(t['verification'] as String)),
                const Chip(label: Text('ZAKOŃCZONY')),
                Chip(label: Text(t['objectType'] as String)),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              t['title'] as String,
              style: Theme.of(context).textTheme.titleMedium,
            ),
            if ((t['description'] as String).isNotEmpty)
              Text(t['description'] as String),
            const SizedBox(height: 8),
            Text('Przebieg: ${t['directionText'] ?? 'Nie ustalono'}'),
            Text('Początek: ${when(t['startedAt'])}'),
            Text('Zakończenie: ${when(t['endedAt'])}'),
            Text('Obserwacje: ${observations.length}'),
            ExpansionTile(
              tilePadding: EdgeInsets.zero,
              title: const Text('Timeline i źródła'),
              children: [
                for (final o in observations)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(
                      '${when(o['observedAt'])} • ${o['locationText'] ?? 'Obszar nieustalony'}',
                    ),
                    subtitle: Text(
                      '${o['verification']} • dokładność publikowana: ${o['precisionKm'] == null ? 'brak geometrii' : '≥ ${o['precisionKm']} km'}'
                      '${o['correction'] == null ? '' : '\nKorekta: ${o['correction']}'}',
                    ),
                    trailing: IconButton(
                      tooltip: 'Otwórz źródło',
                      onPressed: () =>
                          widget.openSource(o['source']['url'] as String),
                      icon: const Icon(Icons.open_in_new),
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final threats = snapshot?.liveThreats ?? const <Map<String, dynamic>>[];
    final tracks = snapshot?.tracks ?? const <Map<String, dynamic>>[];
    final isLive =
        online &&
        snapshot != null &&
        snapshot!.isFreshLive(DateTime.now().toUtc());
    return Scaffold(
      appBar: AppBar(
        title: const Text('NEPTUN'),
        actions: [
          IconButton(
            onPressed: loading || widget.repository.api.isEmpty
                ? null
                : refreshDisplay,
            icon: const Icon(Icons.refresh),
            tooltip: 'Odśwież NEPTUN',
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: refreshDisplay,
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Card(
              child: ListTile(
                leading: Icon(
                  isLive ? Icons.wifi_tethering : Icons.schedule_outlined,
                ),
                title: Text(
                  isLive
                      ? 'LIVE • ${threats.length} aktywnych wpisów'
                      : snapshot == null
                      ? 'BRAK DANYCH BIEŻĄCYCH'
                      : 'Ostatni zapis',
                ),
                subtitle: Text(
                  snapshot == null
                      ? 'Nie pobrano jeszcze poprawnej kopii NEPTUN.'
                      : 'Ostatnia udana synchronizacja: ${when(snapshot?.live['lastSuccessfulSyncAt'])}',
                ),
              ),
            ),
            if (loading) const LinearProgressIndicator(),
            if (error != null) Text(error!),
            if (widget.showMap) ...[
              Wrap(
                spacing: 8,
                runSpacing: 4,
                children: [
                  FilterChip(
                    label: const Text('Oficjalne ostrzeżenia'),
                    selected: showWarnings,
                    onSelected: (value) => setState(() => showWarnings = value),
                  ),
                  ActionChip(
                    label: const Text('Strefy PAŻP ↗'),
                    onPressed: () =>
                        widget.openSource('https://airspace.pansa.pl/map'),
                  ),
                  ActionChip(
                    label: const Text('Loty we Flightradar24 ↗'),
                    onPressed: () => widget.openSource(
                      'https://www.flightradar24.com/50.4,25.2/6',
                    ),
                  ),
                ],
              ),
              NeptunMap(
                data: snapshot,
                animateLive: isLive,
                client: widget.repository.client,
                poland: poland,
                ukraine: ukraine,
                polandOnline: polandOnline,
                ukraineOnline: ukraineOnline,
                showWarnings: showWarnings,
                fetchLiveFlights: widget.repository.refreshNeptunLiveFlights,
                openSource: widget.openSource,
              ),
            ],
            const SizedBox(height: 8),
            TextButton.icon(
              onPressed: () => widget.openSource('https://neptun.in.ua/'),
              icon: const Icon(Icons.open_in_new),
              label: const Text('Dane live: NEPTUN • neptun.in.ua'),
            ),
            const Text(
              'NEPTUN jest agregatorem informacyjnym, nie oficjalnym systemem alarmowym. Pozycje w tej aplikacji są celowo zgrubne; nie pokazujemy kursu, prędkości ani predykcji ruchu.',
            ),
            const SizedBox(height: 12),
            Text(
              isLive ? 'Bieżące zagrożenia' : 'Ostatnio pobrane zagrożenia',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            if (threats.isEmpty)
              const Card(
                child: Padding(
                  padding: EdgeInsets.all(16),
                  child: Text(
                    'Brak bieżących wpisów w ostatniej pobranej kopii NEPTUN. Nie oznacza to braku zagrożenia — kieruj się oficjalnymi alarmami.',
                  ),
                ),
              ),
            ...threats.map((threat) => liveCard(threat, current: isLive)),
            const SizedBox(height: 16),
            Text(
              'Historia zweryfikowana',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const Text(
              'Zakończone ślady są publikowane osobno, po opóźnieniu bezpieczeństwa.',
            ),
            if (tracks.isEmpty)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 12),
                child: Text('Brak opublikowanych śladów historycznych.'),
              ),
            ...tracks.map(trackCard),
          ],
        ),
      ),
    );
  }
}

class NeptunMap extends StatefulWidget {
  final NeptunData? data;
  final PolishWarningMapData? poland;
  final UkraineData? ukraine;
  final bool polandOnline, ukraineOnline, showWarnings;
  final bool animateLive;
  final http.Client? client;
  final Future<NeptunLiveFlights> Function()? fetchLiveFlights;
  final void Function(String)? openSource;

  const NeptunMap({
    super.key,
    required this.data,
    this.animateLive = true,
    this.client,
    this.poland,
    this.ukraine,
    this.polandOnline = false,
    this.ukraineOnline = false,
    this.showWarnings = true,
    this.fetchLiveFlights,
    this.openSource,
  });

  @override
  State<NeptunMap> createState() => _NeptunMapState();
}

class _NeptunMapState extends State<NeptunMap> with WidgetsBindingObserver {
  MapLibreMapController? controller;
  String? error;
  bool ready = false;
  bool get cameraMoving => controller?.isCameraMoving ?? false;
  bool syncInProgress = false;
  bool syncPending = false;
  String? _liveLayerSignature, _historyLayerSignature;
  List<Map<String, dynamic>> _liveMarkers = const [];
  bool _hasPulseMarkers = false;
  bool _allowMotion = false;
  bool _writingPulse = false;
  bool _pulseVisible = false;
  Timer? _pulseTimer;
  final _pulseClock = Stopwatch();
  final _visibleAviation = <NeptunAviationLayer>{};
  final _aviationUpdates = <NeptunAviationLayer>{};
  NeptunAviationData? _aviation;
  NeptunTrafficReport? _traffic;
  bool _trafficRequested = false;
  bool _aviationUnavailable = false;
  NeptunPassengerBoard? _board;
  Timer? _boardTimer;
  bool _boardLoading = false;
  final warningQueue = MapRenderQueue();
  Map<String, Map> polishBoundaries = {};
  NeptunWarnings? renderedWarnings;
  String? warningSignature, warningError;
  bool warningSyncFailed = false;
  int warningRevision = 0;
  Timer? warningClock;
  final _historyReplayQueue = MapRenderQueue();
  List<NeptunHistoryObservation> _historyReplay = const [];
  String? _historyTrackId;
  int _historyStep = 0;
  int _historyReplayRevision = 0;
  Timer? _historyPlayback;
  bool _historyReplayFailed = false;
  NeptunLiveFlights? _liveFlights;
  bool _liveFlightsVisible = false;
  bool _liveFlightsLayerReady = false;
  int _liveFlightsGeneration = 0;
  Timer? _liveFlightsTimer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    warningClock = Timer.periodic(
      const Duration(seconds: 15),
      (_) => unawaited(syncWarnings()),
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _allowMotion =
        !MediaQuery.disableAnimationsOf(context) &&
        TickerMode.valuesOf(context).enabled;
    _updatePulse();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _updatePulse();
    if (state == AppLifecycleState.resumed) {
      unawaited(_refreshLiveFlights());
    } else if (_liveFlightsVisible) {
      _stopLiveFlightsRefresh();
      setState(() => _liveFlights = null);
      unawaited(_clearLiveFlightMarkers());
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _pulseTimer?.cancel();
    _boardTimer?.cancel();
    _stopLiveFlightsRefresh();
    _pulseClock.stop();
    ready = false;
    controller?.removeListener(_updatePulse);
    warningClock?.cancel();
    _historyPlayback?.cancel();
    controller = null;
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant NeptunMap oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!ready) return;
    if (oldWidget.poland != widget.poland ||
        oldWidget.ukraine != widget.ukraine ||
        oldWidget.polandOnline != widget.polandOnline ||
        oldWidget.ukraineOnline != widget.ukraineOnline ||
        oldWidget.showWarnings != widget.showWarnings) {
      unawaited(syncWarnings());
    }
    if (oldWidget.data != widget.data) {
      if (cameraMoving || syncInProgress) {
        syncPending = true;
      } else {
        unawaited(syncSources());
      }
    }
    _updatePulse();
  }

  void _selectHistoryTrack(String? id) {
    _historyPlayback?.cancel();
    final tracks = widget.data?.tracks ?? const <Map<String, dynamic>>[];
    final track = tracks.where((track) => track['id'] == id).firstOrNull;
    final observations = track == null
        ? const <NeptunHistoryObservation>[]
        : NeptunHistoryObservation.fromTrack(track);
    setState(() {
      _historyPlayback = null;
      _historyTrackId = id;
      _historyStep = 0;
      _historyReplay = observations;
    });
    unawaited(_renderHistoryStep());
    if (observations.isNotEmpty) {
      unawaited(
        controller?.animateCamera(
          CameraUpdate.newLatLngZoom(observations.first.point, 5),
        ),
      );
    }
  }

  void _seekHistory(int index) {
    _historyPlayback?.cancel();
    setState(() {
      _historyPlayback = null;
      _historyStep = index;
    });
    unawaited(_renderHistoryStep());
  }

  void _toggleHistoryPlayback() {
    if (_historyPlayback != null) {
      _seekHistory(_historyStep);
      return;
    }
    if (_historyStep == _historyReplay.length - 1) _seekHistory(0);
    setState(() {
      _historyPlayback = Timer.periodic(const Duration(seconds: 1), (_) {
        final next = _historyStep + 1;
        if (next >= _historyReplay.length - 1) {
          _seekHistory(_historyReplay.length - 1);
          return;
        }
        setState(() => _historyStep = next);
        unawaited(_renderHistoryStep());
      });
    });
  }

  Future<void> _renderHistoryStep() async {
    final c = controller;
    if (c == null || !ready || !mounted) return;
    final revision = ++_historyReplayRevision;
    final observations = _historyReplay;
    final index = _historyStep;
    bool current() =>
        mounted &&
        ready &&
        controller == c &&
        _historyReplayRevision == revision;
    try {
      await _historyReplayQueue.run(
        isCurrent: current,
        render: (_) async {
          final observation = observations.isEmpty ? null : observations[index];
          final direction = index > 0
              ? observation?.directionFrom(observations[index - 1])
              : null;
          await c.setGeoJsonSource('neptun-history-replay', {
            'type': 'FeatureCollection',
            'features': [
              if (observation != null)
                {
                  'type': 'Feature',
                  'geometry': {
                    'type': 'Point',
                    'coordinates': [
                      observation.point.longitude,
                      observation.point.latitude,
                    ],
                  },
                  'properties': {
                    'icon': direction == null
                        ? 'neptun-history-point'
                        : 'neptun-history-direction',
                    'rotation': direction ?? 0,
                  },
                },
            ],
          });
        },
      );
      if (current() && _historyReplayFailed) {
        setState(() => _historyReplayFailed = false);
      }
    } catch (_) {
      if (current()) setState(() => _historyReplayFailed = true);
    }
  }

  Widget _historyControls() {
    final tracks = (widget.data?.tracks ?? const <Map<String, dynamic>>[])
        .where(
          (track) =>
              (track['observations'] as List)
                  .cast<Map>()
                  .where((observation) => observation['latitude'] != null)
                  .take(2)
                  .length ==
              2,
        )
        .toList();
    if (tracks.isEmpty && _historyReplay.isEmpty) {
      return const SizedBox.shrink();
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        InputDecorator(
          decoration: const InputDecoration(labelText: 'Trasa archiwalna'),
          child: DropdownButtonHideUnderline(
            child: DropdownButton<String>(
              isExpanded: true,
              value: tracks.any((track) => track['id'] == _historyTrackId)
                  ? _historyTrackId
                  : null,
              hint: const Text('Wybierz zakończony ślad'),
              items: [
                for (final track in tracks)
                  DropdownMenuItem(
                    value: track['id'] as String,
                    child: Text(
                      track['title'] as String,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
              ],
              onChanged: _selectHistoryTrack,
            ),
          ),
        ),
        if (_historyReplay.isNotEmpty) ...[
          Text(
            'Obserwacja ${_historyStep + 1} z ${_historyReplay.length} • '
            '${stamp(_historyReplay[_historyStep].observedAt.toIso8601String())} • '
            'dokładność ≥ ${_historyReplay[_historyStep].precisionKm} km',
          ),
          const Text(
            'Strzałka pokazuje przybliżony kierunek między obserwacjami.',
          ),
          Slider(
            value: _historyStep.toDouble(),
            max: (_historyReplay.length - 1).toDouble(),
            divisions: _historyReplay.length - 1,
            semanticFormatterCallback: (value) =>
                'Obserwacja ${value.round() + 1}',
            onChanged: (value) => _seekHistory(value.round()),
          ),
          Wrap(
            spacing: 8,
            children: [
              TextButton.icon(
                onPressed: _toggleHistoryPlayback,
                icon: Icon(
                  _historyPlayback == null ? Icons.play_arrow : Icons.pause,
                ),
                label: Text(_historyPlayback == null ? 'Odtwórz' : 'Wstrzymaj'),
              ),
              TextButton(
                onPressed: () => _selectHistoryTrack(null),
                child: const Text('Zamknij trasę'),
              ),
            ],
          ),
        ],
        if (_historyReplayFailed)
          const Text('Nie udało się wyświetlić obserwacji na mapie.'),
      ],
    );
  }

  String _officialWarningStatus({required bool ukrainian}) {
    final now = DateTime.now();
    final poland = widget.poland;
    final ukraine = widget.ukraine;
    final active = <String>{
      for (final area
          in renderedWarnings?.byAreaId.values ?? const <List<NeptunWarning>>[])
        for (final warning in area)
          if (warning.current && warning.ukrainian == ukrainian)
            warning.event.id,
    };
    return neptunWarningStatus(
      hasData: (ukrainian ? ukraine : poland) != null,
      online: ukrainian ? widget.ukraineOnline : widget.polandOnline,
      fresh:
          warningLayersReady &&
          warningError == null &&
          !warningSyncFailed &&
          renderedWarnings != null &&
          (ukrainian
              ? ukraine?.freshAt(now, widget.ukraineOnline) == true
              : poland != null &&
                    poland.sources.containsKey('IMGW_METEO') &&
                    poland.sources.values.every(
                      (health) => neptunWarningSourceIsFresh(health, now),
                    )),
      active: active.length,
    );
  }

  void cameraIdle() {
    _updatePulse();
    if (syncPending) {
      syncPending = false;
      unawaited(syncSources());
    } else {
      unawaited(refreshSymbols());
    }
  }

  bool get _canPulse {
    final state = WidgetsBinding.instance.lifecycleState;
    return ready &&
        !cameraMoving &&
        _allowMotion &&
        _hasPulseMarkers &&
        widget.animateLive &&
        (state == null || state == AppLifecycleState.resumed) &&
        widget.data?.isFreshLive(DateTime.now().toUtc()) == true;
  }

  void _updatePulse() {
    if (_canPulse) {
      if (_pulseTimer != null) return;
      _pulseClock
        ..reset()
        ..start();
      _pulseTimer = Timer.periodic(const Duration(milliseconds: 85), (_) {
        if (_canPulse) {
          unawaited(_paintPulse());
        } else {
          _updatePulse();
        }
      });
    } else {
      _pulseTimer?.cancel();
      _pulseTimer = null;
      _pulseClock.stop();
      if (_pulseVisible) unawaited(_paintPulse());
    }
  }

  Future<void> _paintPulse() async {
    final c = controller;
    if (c == null || !ready || _writingPulse) return;
    final animated = _pulseTimer != null;
    final frame = neptunMarkerPulse(_pulseClock.elapsed);
    _writingPulse = true;
    try {
      await c.setLayerProperties(
        'neptun-live-pulse',
        _pulseLayer(
          radius: frame.radius,
          opacity: animated ? frame.opacity : 0,
        ),
      );
      _pulseVisible = animated;
    } catch (_) {
      _pulseTimer?.cancel();
      _pulseTimer = null;
      _pulseClock.stop();
      _pulseVisible = false;
    } finally {
      _writingPulse = false;
      if (ready && _pulseVisible && _pulseTimer == null) {
        unawaited(_paintPulse());
      }
    }
  }

  Future<void> syncSources() async {
    final c = controller;
    if (!ready || c == null) return;
    if (cameraMoving || syncInProgress) {
      syncPending = true;
      return;
    }
    syncInProgress = true;
    final data = widget.data;
    try {
      final markers = data == null
          ? <Map<String, dynamic>>[]
          : neptunLiveMarkerFeatures(data);
      final liveSignature = jsonEncode(markers);
      if (_liveLayerSignature != liveSignature) {
        await c.setGeoJsonSource('neptun-live', {
          'type': 'FeatureCollection',
          'features': markers,
        });
        if (!mounted || controller != c) return;
        _liveLayerSignature = liveSignature;
        _liveMarkers = markers;
        _hasPulseMarkers = markers.any((m) => m['properties']['pulse'] == true);
        _updatePulse();
        await refreshSymbols();
      }
      final history = data?.data['map'] ?? emptyNeptunGeoJson;
      final historySignature = jsonEncode(history);
      if (_historyLayerSignature != historySignature &&
          mounted &&
          controller == c) {
        await c.setGeoJsonSource('neptun-history', history);
        _historyLayerSignature = historySignature;
      }
      if (mounted && error != null) setState(() => error = null);
    } catch (_) {
      if (mounted) {
        setState(() {
          error = 'Nie udało się odświeżyć warstwy NEPTUN.';
        });
      }
    } finally {
      syncInProgress = false;
      if (mounted && syncPending && !cameraMoving) {
        syncPending = false;
        unawaited(syncSources());
      }
    }
  }

  bool renderingSymbols = false;
  bool _refreshSymbolsPending = false;
  String? lastSymbolSignature;

  Future<void> refreshSymbols() async {
    final c = controller;
    if (!ready || c == null || cameraMoving) return;
    if (renderingSymbols) {
      _refreshSymbolsPending = true;
      return;
    }
    _refreshSymbolsPending = false;
    renderingSymbols = true;
    try {
      final bounds = await c.getVisibleRegion();
      if (!mounted || controller != c || cameraMoving) return;
      final positions = <List<Object>>[];
      final options = <SymbolOptions>[];
      for (final feature in _liveMarkers) {
        final coordinates = feature['geometry']['coordinates'] as List;
        final position = LatLng(
          (coordinates[1] as num).toDouble(),
          (coordinates[0] as num).toDouble(),
        );
        if (!bounds.contains(position)) continue;
        final properties = feature['properties'];
        final type = properties['type'] as String;
        positions.add([
          properties['threatId'] as String,
          type,
          ...coordinates.cast<num>(),
        ]);
        options.add(
          SymbolOptions(
            geometry: position,
            iconImage: neptunMapIconId(type),
            iconSize: 1,
            iconAnchor: 'center',
          ),
        );
      }
      final signature = jsonEncode(positions);
      if (lastSymbolSignature == signature) return;
      await c.clearSymbols();
      if (!mounted || controller != c) return;
      if (options.isNotEmpty) await c.addSymbols(options);
      lastSymbolSignature = signature;
    } catch (error) {
      lastSymbolSignature = null;
      debugPrint('NEPTUN bitmap rendering failed: $error');
    } finally {
      renderingSymbols = false;
      if (_refreshSymbolsPending && !cameraMoving && mounted) {
        _refreshSymbolsPending = false;
        unawaited(refreshSymbols());
      }
    }
  }

  String confidenceLabel(dynamic value) => switch (value) {
    'high' => 'wysoka',
    'medium' => 'średnia',
    'low' => 'niska',
    _ => 'nieokreślona',
  };

  void _stopLiveFlightsRefresh() {
    _liveFlightsTimer?.cancel();
    _liveFlightsGeneration++;
  }

  void _toggleLiveFlights(bool enabled) {
    _stopLiveFlightsRefresh();
    setState(() {
      _liveFlightsVisible = enabled;
      _liveFlights = null;
    });
    if (enabled) {
      unawaited(_focusLiveFlightsRegion());
      unawaited(_refreshLiveFlights());
    } else {
      unawaited(_clearLiveFlightMarkers());
    }
  }

  Future<void> _focusLiveFlightsRegion() async {
    try {
      await controller?.animateCamera(
        CameraUpdate.newLatLngBounds(
          LatLngBounds(
            southwest: const LatLng(43.5, 14),
            northeast: const LatLng(56, 42),
          ),
          left: 12,
          right: 12,
          top: 12,
          bottom: 12,
        ),
      );
    } catch (_) {
      // The style may reload before the camera update reaches the map.
    }
  }

  Future<void> _clearLiveFlightMarkers() async {
    if (!_liveFlightsLayerReady) return;
    try {
      await controller?.setGeoJsonSource(
        neptunLiveFlightsSource,
        neptunEmptyFeatures,
      );
    } catch (_) {
      // A reloaded style starts with an empty source.
    }
  }

  Future<void> _refreshLiveFlights() async {
    final c = controller, fetch = widget.fetchLiveFlights;
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    if (!mounted ||
        !_liveFlightsVisible ||
        !_liveFlightsLayerReady ||
        c == null ||
        fetch == null ||
        (lifecycle != null && lifecycle != AppLifecycleState.resumed)) {
      return;
    }
    _stopLiveFlightsRefresh();
    final generation = _liveFlightsGeneration;
    bool current() =>
        mounted && controller == c && generation == _liveFlightsGeneration;

    const unavailable = NeptunLiveFlights(NeptunLiveFlightsState.unavailable);
    NeptunLiveFlights result;
    try {
      result = await fetch();
    } catch (_) {
      result = unavailable;
    }
    if (!current()) return;
    try {
      await c.setGeoJsonSource(neptunLiveFlightsSource, result.map);
    } catch (_) {
      result = unavailable;
      if (current()) await _clearLiveFlightMarkers();
    }
    if (!current()) return;
    setState(() => _liveFlights = result);
    if (result.state != NeptunLiveFlightsState.notConfigured) {
      _liveFlightsTimer = Timer(
        const Duration(minutes: 1),
        () => unawaited(_refreshLiveFlights()),
      );
    }
  }

  String get _liveFlightsStatus => switch (_liveFlights) {
    null => 'Pobieranie pozycji lotów pasażerskich…',
    NeptunLiveFlights(state: NeptunLiveFlightsState.notConfigured) =>
      'Źródło Flightradar24 nie jest podłączone w tej wersji.',
    NeptunLiveFlights(state: NeptunLiveFlightsState.unavailable) =>
      'Pozycje lotów chwilowo niedostępne.',
    final NeptunLiveFlights data =>
      '${data.flights.isEmpty ? 'Brak bieżących pozycji w tym obszarze.' : 'Bieżące pozycje lotów: ${data.flights.length}'}'
          '\nOdczyt: ${stamp(data.checkedAt?.toIso8601String())} • odświeżanie co minutę'
          '${data.limitReached ? '\nLimit odczytu • mapa może pokazywać część lotów.' : ''}',
  };

  Future<bool> _showLiveFlightDetails(
    MapLibreMapController c,
    Point<double> point,
  ) async {
    if (_liveFlights?.flights.isNotEmpty != true) return false;
    final hits = await c.queryRenderedFeatures(point, [
      neptunLiveFlightsLayer,
    ], null);
    if (!mounted || controller != c || hits.isEmpty) return false;
    final id = hits.first['properties']?['flightId'];
    final flight = _liveFlights?.flights[id];
    if (flight == null) return false;
    final country = neptunFlightCountries[flight.country];
    final route = '${flight.from ?? '—'} → ${flight.to ?? '—'}';
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
          child: ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.flight),
            title: Text('${flight.number} · $route'),
            subtitle: Text(
              'Lot pasażerski • $country\n'
              '${flight.altitudeFt} ft • ${(flight.speedKt * 1.852).round()} km/h\n'
              'Pozycja: ${stamp(flight.observedAt.toIso8601String())}\n'
              'Źródło: Flightradar24',
            ),
          ),
        ),
      ),
    );
    return true;
  }

  Future<void> _toggleAviation(NeptunAviationLayer layer, bool visible) async {
    final c = controller;
    final aviation = _aviation;
    final traffic = _traffic;
    if (c == null ||
        aviation == null ||
        traffic == null ||
        _aviationUpdates.contains(layer)) {
      return;
    }
    setState(() => _aviationUpdates.add(layer));
    try {
      await c.setGeoJsonSource(
        layer.sourceId,
        visible
            ? aviation.features(layer, traffic, board: _board)
            : neptunEmptyFeatures,
      );
      if (!mounted || controller != c || _aviation != aviation) return;
      setState(() {
        if (visible) {
          _visibleAviation.add(layer);
        } else {
          _visibleAviation.remove(layer);
        }
      });
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Warstwa chwilowo niedostępna.')),
        );
      }
    } finally {
      if (mounted) setState(() => _aviationUpdates.remove(layer));
    }
    if (visible &&
        layer == NeptunAviationLayer.traffic &&
        _visibleAviation.contains(layer)) {
      unawaited(_refreshTraffic(c, aviation));
    }
    if (layer == NeptunAviationLayer.board) {
      _boardTimer?.cancel();
      if (mounted &&
          _visibleAviation.contains(layer) &&
          widget.client != null) {
        unawaited(_refreshBoard());
        _boardTimer = Timer.periodic(
          const Duration(minutes: 2),
          (_) => unawaited(_refreshBoard()),
        );
      }
    }
  }

  Future<void> _refreshBoard() async {
    final c = controller, client = widget.client;
    final aviation = _aviation, traffic = _traffic;
    const layer = NeptunAviationLayer.board;
    if (c == null ||
        client == null ||
        aviation == null ||
        traffic == null ||
        _boardLoading ||
        !_visibleAviation.contains(layer) ||
        WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
      return;
    }
    setState(() => _boardLoading = true);
    try {
      NeptunPassengerBoard? report;
      try {
        report = await NeptunPassengerBoard.fetch(client);
      } catch (_) {
        // An unreachable board is shown as missing rather than as zero flights.
      }
      if (!mounted ||
          c != controller ||
          !_visibleAviation.contains(layer) ||
          _aviation != aviation) {
        return;
      }
      await c.setGeoJsonSource(
        layer.sourceId,
        aviation.features(layer, traffic, board: report),
      );
      if (mounted && c == controller) setState(() => _board = report);
    } catch (_) {
      if (mounted) setState(() => _board = null);
    } finally {
      if (mounted) setState(() => _boardLoading = false);
    }
  }

  String _boardStatus(NeptunPassengerBoard board) =>
      'Dziś: ${board.arrivals} przylotów i ${board.departures} odlotów w tablicy. '
      'Potwierdzone: ${board.landed} lądowań, ${board.departed} startów.';

  Future<void> _refreshTraffic(
    MapLibreMapController c,
    NeptunAviationData aviation,
  ) async {
    final client = widget.client;
    const layer = NeptunAviationLayer.traffic;
    if (_trafficRequested || client == null) return;
    _trafficRequested = true;
    try {
      final airports = (aviation.airports['features'] as List).cast<Map>();
      final report = await NeptunTrafficReport.fetch(client, {
        for (final airport in airports) airport['properties']['icao'] as String,
      });
      if (!mounted ||
          controller != c ||
          _aviation != aviation ||
          report == null ||
          report.period.compareTo(_traffic!.period) < 0 ||
          _aviationUpdates.contains(layer)) {
        return;
      }
      setState(() => _aviationUpdates.add(layer));
      try {
        if (_visibleAviation.contains(layer)) {
          await c.setGeoJsonSource(
            layer.sourceId,
            aviation.features(layer, report),
          );
        }
        if (mounted && controller == c && _aviation == aviation) {
          setState(() => _traffic = report);
        }
      } finally {
        if (mounted) setState(() => _aviationUpdates.remove(layer));
      }
    } catch (_) {
      // The dated statistics bundled with the app are available offline.
    }
  }

  Future<void> _showAviationDetails(
    MapLibreMapController c,
    Point<double> point,
  ) async {
    const hitOrder = [
      NeptunAviationLayer.board,
      NeptunAviationLayer.airports,
      NeptunAviationLayer.traffic,
      NeptunAviationLayer.airspace,
    ];
    final aviation = _aviation;
    if (_visibleAviation.isEmpty || aviation == null) return;
    Map<String, dynamic>? selected;
    NeptunAviationLayer? selectedLayer;
    for (final layer in hitOrder) {
      if (!_visibleAviation.contains(layer)) continue;
      final hits = await c.queryRenderedFeatures(point, [
        layer.hitLayerId,
      ], null);
      if (!mounted || controller != c) return;
      if (hits.isEmpty || hits.first['properties'] is! Map) continue;
      selected = Map<String, dynamic>.from(hits.first['properties'] as Map);
      selectedLayer = layer;
      break;
    }
    if (!mounted || selected == null) return;
    final info = selected;
    final zone = selectedLayer == NeptunAviationLayer.airspace;
    final traffic = _traffic;
    final operations = traffic?.operations[info['icao']];
    final board = _board;
    final showBoard =
        !zone &&
        info['icao'] == NeptunPassengerBoard.airport &&
        _visibleAviation.contains(NeptunAviationLayer.board);
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                info['name'] as String,
                style: Theme.of(context).textTheme.titleLarge,
              ),
              const SizedBox(height: 6),
              Text(
                zone
                    ? 'Strefa kontrolowana lotniska • podgląd ${aviation.airspaceDate}'
                    : 'Lotnisko cywilne • ${info['iata']} / ${info['icao']}',
              ),
              if (_visibleAviation.contains(NeptunAviationLayer.traffic) &&
                  operations != null)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    '${traffic!.period} • $operations lotów komercyjnych (Eurostat / EUROCONTROL)',
                  ),
                ),
              if (showBoard && board != null && board.isCurrent(DateTime.now()))
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(_boardStatus(board)),
                ),
              if (showBoard && widget.openSource != null)
                TextButton.icon(
                  onPressed: () => widget.openSource!(lublinPassengerBoardUrl),
                  icon: const Icon(Icons.open_in_new, size: 18),
                  label: const Text('Tablica Portu Lotniczego Lublin'),
                ),
              if (zone && widget.openSource != null)
                TextButton.icon(
                  onPressed: () =>
                      widget.openSource!('https://airspace.pansa.pl/map'),
                  icon: const Icon(Icons.open_in_new, size: 18),
                  label: const Text('Bieżąca mapa PAŻP'),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> handleMapTap(Point<double> point, LatLng _) async {
    final c = controller;
    if (!ready || c == null || !mounted) return;
    try {
      debugPrint('NEPTUN native tap: $point');
      final data = widget.data;
      final features = data == null
          ? const []
          : await c.queryRenderedFeatures(point, const [
              'neptun-live-hit-points',
            ], null);
      if (!mounted) return;
      final candidates = <String, Map<String, dynamic>>{};
      if (data != null) {
        for (final feature in features.whereType<Map>()) {
          final item = neptunThreatForFeature(data, feature);
          if (item != null) candidates[item['id'] as String] = item;
        }
      }
      if (candidates.isEmpty) {
        if (await _showLiveFlightDetails(c, point)) return;
        if (mounted && controller == c && !await openWarningsAt(c, point)) {
          await _showAviationDetails(c, point);
        }
        return;
      }
      debugPrint('NEPTUN selected entries: ${candidates.length}');
      Map<String, dynamic>? threat;
      if (candidates.length == 1) {
        threat = candidates.values.single;
      } else {
        threat = await showModalBottomSheet<Map<String, dynamic>>(
          context: context,
          showDragHandle: true,
          isScrollControlled: true,
          builder: (sheetContext) => SafeArea(
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: MediaQuery.sizeOf(sheetContext).height * 0.65,
              ),
              child: ListView(
                shrinkWrap: true,
                children: [
                  Padding(
                    padding: const EdgeInsets.all(16),
                    child: Text(
                      '${candidates.length} wpisów w tym obszarze',
                      style: Theme.of(sheetContext).textTheme.titleLarge,
                    ),
                  ),
                  for (final item in candidates.values)
                    ListTile(
                      leading: NeptunMarkerGlyph(type: item['type'] as String),
                      title: Text(item['title'] as String),
                      subtitle: Text(neptunTypeLabel(item['type'] as String)),
                      onTap: () => Navigator.pop(sheetContext, item),
                    ),
                ],
              ),
            ),
          ),
        );
      }
      if (!mounted) return;
      if (threat == null) return;
      final selectedThreat = threat;
      final location = (selectedThreat['region'] as String?)?.trim() ?? '';
      final precision = selectedThreat['precisionKm'];
      final sourceCount = selectedThreat['sourceCount'];
      await showModalBottomSheet<void>(
        context: context,
        showDragHandle: true,
        builder: (sheetContext) => SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    NeptunMarkerGlyph(type: selectedThreat['type'] as String),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        selectedThreat['title'] as String,
                        style: Theme.of(sheetContext).textTheme.titleLarge,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Text(
                  'Typ: ${neptunTypeLabel(selectedThreat['type'] as String)}',
                ),
                if (location.isNotEmpty) Text('Obszar: $location'),
                Text(
                  'Status: ${selectedThreat['status'] == 'active' ? 'aktywny' : 'nieaktualny / STALE'}',
                ),
                Text(
                  'Aktualizacja: ${stamp(selectedThreat['updatedAt'] as String)}',
                ),
                Text(
                  'Pewność: ${confidenceLabel(selectedThreat['confidenceLevel'])}'
                  '${sourceCount is num ? ' • źródła: $sourceCount' : ''}',
                ),
                if (precision is num)
                  Text('Pozycja celowo zgrubna: ≥ ${precision.toString()} km'),
                const SizedBox(height: 10),
                const Text(
                  'NEPTUN jest źródłem informacyjnym. Aplikacja nie pokazuje kursu, prędkości ani predykcji ruchu.',
                ),
              ],
            ),
          ),
        ),
      );
    } catch (error) {
      debugPrint('NEPTUN map tap failed: $error');
      // A tap must never break map interaction if the style is reloading.
    }
  }

  Future<void> setupContextLayers(MapLibreMapController c) async {
    try {
      final raw =
          jsonDecode(
                await rootBundle.loadString(
                  'assets/poland_warning_boundaries.geojson',
                ),
              )
              as Map;
      if (!mounted || controller != c) return;
      final features = (raw['features'] as List).cast<Map>();
      polishBoundaries = {
        for (final feature in features)
          feature['properties']['teryt'] as String: feature['geometry'] as Map,
      };
    } catch (_) {
      if (mounted) {
        setState(
          () => warningError = 'Granice obszarów Polski są niedostępne.',
        );
      }
    }
    if (!mounted || controller != c) return;

    try {
      await c.addSource(
        'neptun-official',
        const GeojsonSourceProperties(data: emptyNeptunGeoJson),
      );
      await c.addFillLayer(
        'neptun-official',
        'neptun-official-areas',
        const FillLayerProperties(
          fillColor: ['get', 'color'],
          fillOpacity: 0.48,
        ),
        belowLayerId: 'neptun-history-lines',
      );
      await c.addLineLayer(
        'neptun-official',
        'neptun-official-outlines',
        const LineLayerProperties(lineColor: ['get', 'color'], lineWidth: 1.5),
        belowLayerId: 'neptun-history-lines',
        enableInteraction: false,
      );
      warningLayersReady = true;
      await syncWarnings();
    } catch (_) {
      if (mounted) {
        setState(
          () =>
              warningError = 'Warstwa oficjalnych ostrzeżeń jest niedostępna.',
        );
      }
    }

    if (!mounted || controller != c) return;
    if (!mounted || controller != c || polishBoundaries.isEmpty) return;
    try {
      await c.addSource(
        'neptun-polish-borders',
        GeojsonSourceProperties(
          data: {
            'type': 'FeatureCollection',
            'features': [
              for (final entry in polishBoundaries.entries)
                if (entry.key == 'PL' || entry.key.length == 2)
                  {
                    'type': 'Feature',
                    'geometry': entry.value,
                    'properties': {'national': entry.key == 'PL'},
                  },
            ],
          },
        ),
      );
      await c.addLineLayer(
        'neptun-polish-borders',
        'neptun-province-borders',
        const LineLayerProperties(
          lineColor: '#526a87',
          lineWidth: 0.8,
          lineOpacity: 0.48,
        ),
        filter: [
          '==',
          ['get', 'national'],
          false,
        ],
        belowLayerId: 'neptun-history-lines',
        enableInteraction: false,
      );
      await c.addLineLayer(
        'neptun-polish-borders',
        'neptun-country-border',
        const LineLayerProperties(
          lineColor: '#283e63',
          lineWidth: 2.2,
          lineOpacity: 0.85,
        ),
        filter: [
          '==',
          ['get', 'national'],
          true,
        ],
        belowLayerId: 'neptun-history-lines',
        enableInteraction: false,
      );
    } catch (_) {
      if (mounted && warningError == null) {
        setState(
          () => warningError = 'Nie udało się wyświetlić granic Polski.',
        );
      }
    }
  }

  bool warningLayersReady = false;

  Future<void> syncWarnings() async {
    final c = controller;
    if (!mounted || c == null || !ready || !warningLayersReady) return;
    final revision = ++warningRevision;
    try {
      await warningQueue.run(
        isCurrent: () =>
            mounted && controller == c && revision == warningRevision,
        render: (isCurrent) async {
          final next = NeptunWarnings(
            now: DateTime.now(),
            polishBoundaries: polishBoundaries,
            poland: widget.showWarnings ? widget.poland : null,
            ukraine: widget.showWarnings ? widget.ukraine : null,
            polandOnline: widget.polandOnline,
            ukraineOnline: widget.ukraineOnline,
          );
          // Only rewrite the native source when visible geometry or colors change.
          final signature = jsonEncode(next.geoJson);
          if (signature != warningSignature) {
            await c.setGeoJsonSource('neptun-official', next.geoJson);
            warningSignature = signature;
          }
          if (isCurrent()) {
            setState(() {
              renderedWarnings = next;
              warningSyncFailed = false;
            });
          }
        },
      );
    } catch (_) {
      if (mounted && warningRevision == revision) {
        setState(() => warningSyncFailed = true);
      }
    }
  }

  Future<bool> openWarningsAt(
    MapLibreMapController c,
    Point<double> point,
  ) async {
    final warnings = renderedWarnings;
    if (!widget.showWarnings || warnings == null || warnings.areas.isEmpty) {
      return false;
    }
    final hits = await c.queryRenderedFeatures(point, const [
      'neptun-official-areas',
    ], null);
    if (!mounted || renderedWarnings != warnings || !widget.showWarnings) {
      return false;
    }
    final found = <String, NeptunWarning>{};
    for (final hit in hits.whereType<Map>()) {
      final id = hit['properties']?['areaId'];
      for (final warning in warnings.byAreaId[id] ?? const <NeptunWarning>[]) {
        found[warning.event.id] = warning;
      }
    }
    if (found.isEmpty) return false;
    final items = found.values.toList()
      ..sort((a, b) {
        if (a.current != b.current) return a.current ? -1 : 1;
        return b.level.compareTo(a.level);
      });
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (sheetContext) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(sheetContext).height * 0.72,
          ),
          child: ListView(
            shrinkWrap: true,
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
            children: [
              if (items.length > 1)
                Text(
                  'Ostrzeżenia w tym miejscu',
                  style: Theme.of(sheetContext).textTheme.titleLarge,
                ),
              for (final warning in items)
                if (items.length == 1)
                  ...warningDetails(warning)
                else
                  ExpansionTile(
                    tilePadding: EdgeInsets.zero,
                    title: Text(warning.event.title),
                    subtitle: Text(
                      warning.current
                          ? 'Aktualne wg źródła'
                          : 'Aktualność niepotwierdzona',
                    ),
                    expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
                    children: warningDetails(warning, includeTitle: false),
                  ),
            ],
          ),
        ),
      ),
    );
    return true;
  }

  List<Widget> warningDetails(
    NeptunWarning warning, {
    bool includeTitle = true,
  }) {
    final event = warning.event;
    final instructions = (event.data['instructions'] as List? ?? [])
        .whereType<String>();
    final area = event.data['locationText'];
    return [
      if (includeTitle)
        Text(event.title, style: Theme.of(context).textTheme.titleLarge),
      Text(
        warning.current ? 'Aktualne wg źródła' : 'Aktualność niepotwierdzona',
      ),
      if (area is String && area.isNotEmpty) Text('Obszar: $area'),
      Text('Od: ${stamp(event.data['validFrom'])}'),
      Text('Do: ${stamp(event.data['validTo'])}'),
      const SizedBox(height: 8),
      Text(event.description),
      if (event.sources.any((source) => source['id'] == 'IMGW_METEO'))
        const Text('Źródło danych: IMGW-PIB. Dane zostały przetworzone.'),
      if (instructions.isNotEmpty) ...[
        const SizedBox(height: 8),
        Text('Zalecenia źródła', style: Theme.of(context).textTheme.titleSmall),
        for (final instruction in instructions) Text(instruction),
      ],
      for (final source in event.sources)
        TextButton.icon(
          onPressed: widget.openSource == null
              ? null
              : () => widget.openSource!(source['url'] as String),
          icon: const Icon(Icons.open_in_new),
          label: Text(source['name'] as String),
        ),
    ];
  }

  Widget warningKey(String hex, String label) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Icon(
        Icons.square_rounded,
        size: 13,
        color: Color(int.parse(hex.substring(1), radix: 16) | 0xff000000),
      ),
      const SizedBox(width: 4),
      Text(label, style: Theme.of(context).textTheme.labelSmall),
    ],
  );

  Future<void> styled() async {
    if (!mounted) return;
    final c = controller;
    if (c == null) return;
    final pixelRatio = MediaQuery.devicePixelRatioOf(context);
    ready = false;
    _liveFlightsLayerReady = false;
    _stopLiveFlightsRefresh();
    _pulseVisible = false;
    _updatePulse();
    _liveLayerSignature = null;
    _historyLayerSignature = null;
    _historyReplayRevision++;
    _liveMarkers = const [];
    _hasPulseMarkers = false;
    lastSymbolSignature = null;
    try {
      final aviation = await NeptunAviationData.load();
      if (!mounted || controller != c) return;
      final traffic = _traffic ?? aviation.bundledTraffic;
      await addNeptunAviationLayers(
        c,
        aviation,
        _visibleAviation,
        traffic,
        board: _board,
      );
      if (mounted && controller == c) {
        setState(() {
          _aviation = aviation;
          _traffic = traffic;
          _aviationUnavailable = false;
        });
      }
    } catch (_) {
      if (mounted && controller == c) {
        setState(() {
          _aviation = null;
          _aviationUnavailable = true;
        });
      }
    }
    if (!mounted || controller != c) return;
    if (widget.fetchLiveFlights != null) {
      try {
        await addNeptunLiveFlightsLayer(c);
        if (!mounted || controller != c) return;
        setState(() {
          _liveFlightsLayerReady = true;
          _liveFlights = null;
        });
        unawaited(_refreshLiveFlights());
      } catch (_) {
        if (!mounted || controller != c) return;
        setState(() {
          _liveFlights = const NeptunLiveFlights(
            NeptunLiveFlightsState.unavailable,
          );
        });
      }
    }
    try {
      await c.addSource(
        'neptun-history',
        GeojsonSourceProperties(
          data: widget.data?.data['map'] ?? emptyNeptunGeoJson,
        ),
      );
      await c.addLineLayer(
        'neptun-history',
        'neptun-history-lines',
        const LineLayerProperties(
          lineColor: '#7062c8',
          lineWidth: 3,
          lineOpacity: 0.55,
        ),
      );
      for (final type in ['point', 'direction']) {
        await c.addImage(
          'neptun-history-$type',
          await neptunIconPng('history-$type', pixelRatio: pixelRatio),
        );
      }
      await c.addSource(
        'neptun-history-replay',
        const GeojsonSourceProperties(data: emptyNeptunGeoJson),
      );
      await c.addSymbolLayer(
        'neptun-history-replay',
        'neptun-history-replay-marker',
        SymbolLayerProperties(
          iconImage: const ['get', 'icon'],
          iconRotate: const ['get', 'rotation'],
          iconRotationAlignment: 'map',
          iconAllowOverlap: true,
          iconIgnorePlacement: true,
          iconSize: 1 / pixelRatio,
        ),
      );
      await c.addSource(
        'neptun-live',
        GeojsonSourceProperties(
          // Populate only after images and symbol layers have been registered.
          data: {'type': 'FeatureCollection', 'features': []},
          // Keep the type of each live entry visible even at country scale.
          // Nearby entries may overlap; tapping them opens the entry picker.
          cluster: false,
        ),
      );
      await _registerNeptunMapIcons(c, pixelRatio);
      await c.addCircleLayer(
        'neptun-live',
        'neptun-live-pulse',
        _pulseLayer(),
        filter: [
          '==',
          ['get', 'pulse'],
          true,
        ],
      );
      await c.addCircleLayer(
        'neptun-live',
        'neptun-live-hit-points',
        const CircleLayerProperties(
          circleColor: '#000000',
          circleRadius: 22,
          circleOpacity: 0.001,
        ),
      );
      // Bitmap annotations retain a fixed screen size at every zoom and do not
      // disappear through collision placement. No remote glyphs are required.
      await c.setSymbolIconAllowOverlap(true);
      await c.setSymbolIconIgnorePlacement(true);
      if (!mounted || controller != c) return;
      ready = true;
      unawaited(syncSources());
      unawaited(setupContextLayers(c));
      unawaited(_renderHistoryStep());
    } catch (_) {
      if (mounted) {
        setState(() {
          error = 'Warstwa NEPTUN nie może zostać wyświetlona.';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Wrap(
        spacing: 6,
        runSpacing: 2,
        children: [
          for (final layer in NeptunAviationLayer.values)
            FilterChip(
              label: Text(layer.label),
              selected: _visibleAviation.contains(layer),
              showCheckmark: false,
              visualDensity: VisualDensity.compact,
              onSelected: _aviation == null || _aviationUpdates.contains(layer)
                  ? null
                  : (visible) => unawaited(_toggleAviation(layer, visible)),
            ),
          if (widget.fetchLiveFlights != null)
            FilterChip(
              avatar: const Icon(Icons.flight, size: 16),
              label: const Text('Loty na żywo'),
              selected: _liveFlightsVisible,
              showCheckmark: false,
              visualDensity: VisualDensity.compact,
              onSelected: _liveFlightsLayerReady ? _toggleLiveFlights : null,
            ),
        ],
      ),
      const SizedBox(height: 6),
      SizedBox(
        height: 380,
        child: ClipRRect(
          borderRadius: BorderRadius.circular(16),
          child: MapLibreMap(
            gestureRecognizers: mapGestureRecognizers(),
            styleString: const String.fromEnvironment(
              'MAP_STYLE_URL',
              defaultValue: 'https://tiles.openfreemap.org/styles/fiord',
            ),
            initialCameraPosition: const CameraPosition(
              target: LatLng(50.4, 25.2),
              zoom: 5,
            ),
            onMapCreated: (c) {
              if (!mounted) return;
              controller?.removeListener(_updatePulse);
              controller = c..addListener(_updatePulse);
            },
            onStyleLoadedCallback: styled,
            onCameraIdle: cameraIdle,
            onMapIdle: () {
              if (lastSymbolSignature == null && _liveMarkers.isNotEmpty) {
                unawaited(refreshSymbols());
              }
            },
            onMapClick: (point, coordinates) =>
                unawaited(handleMapTap(point, coordinates)),
            featureTapsTriggersMapClick: true,
          ),
        ),
      ),
      Align(
        alignment: Alignment.centerRight,
        child: TextButton.icon(
          icon: const Icon(Icons.center_focus_strong, size: 18),
          label: const Text('Pogranicze PL'),
          onPressed: _aviation == null
              ? null
              : () => controller?.animateCamera(
                  CameraUpdate.newLatLngZoom(const LatLng(51.4, 22.1), 5.35),
                ),
        ),
      ),
      const SizedBox(height: 6),
      if (widget.showWarnings)
        Wrap(
          spacing: 12,
          runSpacing: 4,
          children: [
            for (final entry in neptunWarningColors.entries)
              warningKey(entry.value, 'Polska · poziom ${entry.key}'),
            warningKey(neptunUkraineWarningColor, 'Ukraina · alarm'),
            warningKey(neptunStaleWarningColor, 'Aktualność niepotwierdzona'),
          ],
        ),
      if (widget.showWarnings) ...[
        Text('Polska • ${_officialWarningStatus(ukrainian: false)}'),
        Text('Ukraina • ${_officialWarningStatus(ukrainian: true)}'),
      ],
      _historyControls(),
      if (widget.showWarnings && warningError != null) Text(warningError!),
      if (widget.showWarnings && warningSyncFailed)
        const Text('Nie udało się odświeżyć warstwy oficjalnych ostrzeżeń.'),
      if (_liveFlightsVisible)
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.flight, color: Color(0xffd4fa86)),
          title: const Text('Loty pasażerskie · Flightradar24'),
          subtitle: Text(_liveFlightsStatus),
          trailing: widget.openSource == null
              ? null
              : IconButton(
                  tooltip: 'Otwórz mapę Flightradar24',
                  onPressed: () => widget.openSource!(neptunLiveFlightsUrl),
                  icon: const Icon(Icons.open_in_new),
                ),
        ),
      if (_aviationUnavailable) const Text('Warstwy lotnicze są niedostępne.'),
      if (_aviation != null &&
          _visibleAviation.contains(NeptunAviationLayer.airspace))
        Text('Strefy CTR • podgląd ${_aviation!.airspaceDate}'),
      if (_visibleAviation.contains(NeptunAviationLayer.traffic) &&
          _traffic != null)
        Text(
          'Statystyki lotów • ${_traffic!.period} • liczba lotów komercyjnych',
        ),
      if (_visibleAviation.contains(NeptunAviationLayer.board))
        ListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Tablica pasażerska · Lublin'),
          subtitle: Text(switch (_board) {
            final NeptunPassengerBoard board
                when board.isCurrent(DateTime.now()) =>
              '${_boardStatus(board)}\nOdczyt: ${stamp(board.checkedAt.toIso8601String())}',
            _ when _boardLoading => 'Pobieranie tablicy lotów…',
            _ => 'Brak bieżących danych z tablicy.',
          }),
          trailing: widget.openSource == null
              ? null
              : IconButton(
                  tooltip: 'Otwórz tablicę lotniska',
                  onPressed: () => widget.openSource!(lublinPassengerBoardUrl),
                  icon: const Icon(Icons.open_in_new),
                ),
        ),
      ExpansionTile(
        title: const Text('Legenda mapy'),
        subtitle: const Text('Pozycje zagrożeń są przybliżone'),
        tilePadding: const EdgeInsets.symmetric(horizontal: 4),
        childrenPadding: const EdgeInsets.fromLTRB(4, 0, 4, 12),
        expandedCrossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 14,
            runSpacing: 4,
            children: [
              for (final type in neptunMarkerTypes)
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    NeptunMarkerGlyph(type: type, size: 32),
                    Text(neptunTypeLabel(type)),
                  ],
                ),
            ],
          ),
          const SizedBox(height: 6),
          const Text(
            'Puls oznacza bieżący wpis. Fioletowa linia oznacza ślad historyczny.',
          ),
          if (_liveFlightsVisible)
            const Padding(
              padding: EdgeInsets.only(top: 8),
              child: Text(
                'Jasnozielone samoloty to bieżące loty pasażerskie w Polsce, na Słowacji, na Węgrzech, w Rumunii, Mołdawii, Białorusi i zachodniej części Rosji.',
              ),
            ),
          const SizedBox(height: 8),
          const Text(
            'Kolor tła oznacza państwo. Większe turkusowe koło oznacza więcej lotów w danym miesiącu.',
          ),
          const SizedBox(height: 4),
          const Text(
            'Obrysy CTR pokazują zasięg orientacyjny z podanego wydania. Dane OpenAIP / AirspaceConverter, CC BY-NC-SA 4.0.',
          ),
          if (widget.openSource != null)
            Wrap(
              children: [
                TextButton(
                  onPressed: () =>
                      widget.openSource!('https://ourairports.com/data/'),
                  child: const Text('OurAirports'),
                ),
                TextButton(
                  onPressed: () => widget.openSource!(
                    'https://alus.it/AirspaceConverter/countries/pl.php',
                  ),
                  child: const Text('OpenAIP / AirspaceConverter'),
                ),
                TextButton(
                  onPressed: () => widget.openSource!(
                    'https://creativecommons.org/licenses/by-nc-sa/4.0/',
                  ),
                  child: const Text('Licencja danych CTR'),
                ),
                TextButton(
                  onPressed: () => widget.openSource!(
                    'https://ec.europa.eu/eurostat/databrowser/view/avia_tf_airpm/default/table',
                  ),
                  child: const Text('Eurostat / EUROCONTROL'),
                ),
              ],
            ),
        ],
      ),
      if (error != null) Text(error!),
    ],
  );
}
