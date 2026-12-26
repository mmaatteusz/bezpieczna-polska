import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:geocoding/geocoding.dart';
import 'package:maplibre_gl/maplibre_gl.dart';
import '../investments.dart';

class CaseCluster {
  final double x, y;
  final rows = <BuildingCase>[];
  CaseCluster(this.x, this.y);
}

// Keep a stable anchor for each group so adding members cannot move it
// over another label. Coordinates use MapLibre's 512 px world at zoom 0.
List<CaseCluster> clusterCases(List<BuildingCase> rows, double zoom) {
  final groups = <CaseCluster>[];
  final span = 360 * 42 / (512 * math.pow(2, zoom));
  for (final row in rows) {
    final ring = row.polygons.first.first;
    final x =
        (ring.map((p) => p.first).reduce(math.min) +
            ring.map((p) => p.first).reduce(math.max)) /
        2;
    final y =
        (ring.map((p) => p.last).reduce(math.min) +
            ring.map((p) => p.last).reduce(math.max)) /
        2;
    final group = groups.where((g) {
      final dx = g.x - x, dy = (g.y - y) / math.cos(y * math.pi / 180);
      return dx * dx + dy * dy < span * span;
    }).firstOrNull;
    if (group == null) {
      groups.add(CaseCluster(x, y)..rows.add(row));
    } else {
      group.rows.add(row);
    }
  }
  return groups;
}

class InvestmentMap extends StatefulWidget {
  const InvestmentMap({super.key});
  @override
  State<InvestmentMap> createState() => _InvestmentMapState();
}

class _InvestmentMapState extends State<InvestmentMap> {
  static const _empty = <String, dynamic>{
    'type': 'FeatureCollection',
    'features': [],
  };
  MapLibreMapController? controller;
  final address = TextEditingController();
  int year = 2026;
  bool ready = false, busy = false, moved = false;
  String? error;
  String category = 'Wszystkie', status = 'Każdy status';
  RegistryPage? page;
  List<CaseCluster> groups = [];
  List<BuildingCase> get visible =>
      page?.records
          .where(
            (r) =>
                (category == 'Wszystkie' || r.group == category) &&
                (status == 'Każdy status' || r.label == status),
          )
          .toList() ??
      [];
  double zoom = 14;
  bool rendering = false, pending = false;
  int revision = 0;

  Timer? styleTimeout;

  @override
  void initState() {
    super.initState();
    styleTimeout = Timer(const Duration(seconds: 25), () {
      if (mounted && !ready && error == null) {
        setState(
          () => error =
              'Mapa nie odpowiada. Sprawdź połączenie i otwórz ją ponownie.',
        );
      }
    });
  }

  @override
  void dispose() {
    styleTimeout?.cancel();
    address.dispose();
    super.dispose();
  }

  Future<void> setup() async {
    final c = controller!;
    try {
      await c.addGeoJsonSource('plots', _empty);
      await c.addFillLayer(
        'plots',
        'plots-fill',
        const FillLayerProperties(
          fillColor: '#007C80',
          fillOpacity: 0.23,
          fillOutlineColor: '#005860',
        ),
        enableInteraction: false,
      );
      await c.addGeoJsonSource('cases', _empty);
      await c.addCircleLayer(
        'cases',
        'case-dot',
        const CircleLayerProperties(
          circleRadius: 15,
          circleColor: '#075D64',
          circleStrokeWidth: 2,
          circleStrokeColor: '#ffffff',
        ),
      );
      await c.addSymbolLayer(
        'cases',
        'case-count',
        const SymbolLayerProperties(
          textField: ['get', 'label'],
          textSize: 13,
          textFont: ['Noto Sans Regular'],
          textColor: '#ffffff',
          textAllowOverlap: true,
          textIgnorePlacement: true,
        ),
        enableInteraction: false,
      );
      if (!mounted) return;
      c.onFeatureTapped.add((point, coords, id, layer, annotation) {
        if (!mounted || layer != 'case-dot' || rendering) return;
        final index = int.tryParse(id);
        if (index != null && index >= 0 && index < groups.length) {
          details(groups[index].rows);
        }
      });
      setState(() => ready = true);
      await fetch();
    } catch (_) {
      if (mounted) {
        setState(
          () => error = 'Nie udało się przygotować mapy. Otwórz ją ponownie.',
        );
      }
    }
  }

  Future<void> redraw() async {
    pending = true;
    if (rendering || !ready) return;
    rendering = true;
    try {
      while (pending && mounted) {
        pending = false;
        final rows = visible;
        final next = clusterCases(rows, zoom);
        await controller!.setGeoJsonSource('plots', {
          'type': 'FeatureCollection',
          'features': [
            for (final row in rows)
              {
                'type': 'Feature',
                'properties': <String, dynamic>{},
                'geometry': {
                  'type': 'MultiPolygon',
                  'coordinates': row.polygons,
                },
              },
          ],
        });
        if (!mounted) return;
        await controller!.setGeoJsonSource('cases', {
          'type': 'FeatureCollection',
          'features': [
            for (final (i, g) in next.indexed)
              {
                'type': 'Feature',
                'id': '$i',
                'properties': {
                  'label': g.rows.length == 1 ? '•' : '${g.rows.length}',
                },
                'geometry': {
                  'type': 'Point',
                  'coordinates': [g.x, g.y],
                },
              },
          ],
        });
        groups = next;
      }
    } catch (_) {
      if (mounted) {
        setState(() => error = 'Błąd rysowania działek. Ponów pobieranie.');
      }
    } finally {
      rendering = false;
    }
  }

  Future<void> fetch() async {
    if (!ready || busy) return;
    final current = revision;
    setState(() {
      busy = true;
      error = null;
      page = null;
      status = 'Każdy status';
      moved = false;
    });
    await redraw();
    if (!mounted) return;
    try {
      final b = await controller!.getVisibleRegion();
      final a = b.southwest, z = b.northeast;
      if (z.longitude - a.longitude > 0.14 ||
          z.latitude - a.latitude > 0.10 ||
          z.longitude <= a.longitude) {
        setStateIfMounted('Przybliż mapę do dzielnicy i pobierz ponownie.');
        return;
      }
      if (z.latitude < 49 ||
          a.latitude > 55 ||
          z.longitude < 14 ||
          a.longitude > 24.2) {
        setStateIfMounted('Wybierz obszar w Polsce.');
        return;
      }
      final data = await loadRegistry(year, [
        a.longitude,
        a.latitude,
        z.longitude,
        z.latitude,
      ]);
      if (!mounted) return;
      setState(() {
        page = data;
        moved = current != revision;
      });
      await redraw();
    } catch (_) {
      setStateIfMounted(
        'Nie udało się pobrać danych GUNB. Spróbuj ponownie lub przybliż mapę.',
      );
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  void setStateIfMounted(String message) {
    if (mounted) setState(() => error = message);
  }

  Future<void> findPlace(String input) async {
    if (busy || !ready || input.trim().isEmpty) return;
    FocusScope.of(context).unfocus();
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final places = await Geocoding()
          .locationFromAddress('${input.trim()}, Polska')
          .timeout(const Duration(seconds: 10));
      final p = places.firstWhere(
        (p) =>
            p.latitude >= 49 &&
            p.latitude <= 55 &&
            p.longitude >= 14 &&
            p.longitude <= 24.2,
      );
      if (!mounted) return;
      await controller!.moveCamera(
        CameraUpdate.newLatLngZoom(LatLng(p.latitude, p.longitude), 14),
      );
      if (!mounted) return;
      setState(() {
        busy = false;
      });
      await fetch();
    } catch (_) {
      if (mounted) {
        setState(() {
          busy = false;
          error = 'Nie znaleziono adresu. Wskaż obszar na mapie.';
        });
      }
    }
  }

  void details(List<BuildingCase> rows) {
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      useSafeArea: true,
      builder: (ctx) => ListView(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 36),
        children: [
          Text(
            'Sprawy na działkach · ${rows.length}',
            style: Theme.of(ctx).textTheme.titleLarge,
          ),
          const Text(
            'Źródło GUNB / Geoportal. Status dotyczy postępowania. Rejestr nie potwierdza rozpoczęcia prac.',
          ),
          for (final r in rows) ...[
            const Divider(height: 28),
            Text(r.name, style: Theme.of(ctx).textTheme.titleMedium),
            Text([r.place, r.group].where((s) => s.isNotEmpty).join(' · ')),
            if (r.parcel.isNotEmpty) SelectableText('Działka ${r.parcel}'),
            if (r.number.isNotEmpty) SelectableText('Nr sprawy ${r.number}'),
            if (r.date.isNotEmpty) Text('Data wpływu ${r.date}'),
            Text(r.label, style: const TextStyle(fontWeight: FontWeight.bold)),
            Text(r.authority),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                icon: const Icon(Icons.center_focus_strong),
                label: const Text('Pokaż działkę'),
                onPressed: () {
                  Navigator.pop(ctx);
                  final g = clusterCases([r], 18).first;
                  controller?.animateCamera(
                    CameraUpdate.newLatLngZoom(LatLng(g.y, g.x), 17),
                  );
                },
              ),
            ),
          ],
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final rows = visible;
    final states = page?.records.map((r) => r.label).toSet() ?? <String>{};
    return Scaffold(
      appBar: AppBar(title: const Text('Mapa inwestycji')),
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14),
              child: TextField(
                controller: address,
                textInputAction: TextInputAction.search,
                onSubmitted: findPlace,
                decoration: InputDecoration(
                  hintText: 'Miejscowość lub ulica',
                  isDense: true,
                  border: const OutlineInputBorder(),
                  suffixIcon: IconButton(
                    tooltip: 'Szukaj',
                    onPressed: ready && !busy
                        ? () => findPlace(address.text)
                        : null,
                    icon: const Icon(Icons.search),
                  ),
                ),
              ),
            ),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 14),
              child: Row(
                children: [
                  DropdownButton<int>(
                    value: year,
                    items: [
                      for (var i = 2026; i >= 2020; i--)
                        DropdownMenuItem(value: i, child: Text('$i')),
                    ],
                    onChanged: busy || !ready
                        ? null
                        : (v) {
                            if (v != null) {
                              year = v;
                              fetch();
                            }
                          },
                  ),
                  const SizedBox(width: 12),
                  DropdownButton<String>(
                    value: category,
                    items: [
                      for (final s in [
                        'Wszystkie',
                        'Mieszkania',
                        'Sieci',
                        'Transport',
                        'Przemysł',
                        'Inne',
                      ])
                        DropdownMenuItem(value: s, child: Text(s)),
                    ],
                    onChanged: (v) {
                      if (v != null) {
                        setState(() => category = v);
                        redraw();
                      }
                    },
                  ),
                  const SizedBox(width: 12),
                  DropdownButton<String>(
                    value: status,
                    items: [
                      for (final s in {'Każdy status', ...states})
                        DropdownMenuItem(value: s, child: Text(s)),
                    ],
                    onChanged: (v) {
                      if (v != null) {
                        setState(() => status = v);
                        redraw();
                      }
                    },
                  ),
                ],
              ),
            ),
            Expanded(
              child: Stack(
                children: [
                  MapLibreMap(
                    styleString: const String.fromEnvironment(
                      'MAP_STYLE_URL',
                      defaultValue:
                          'https://tiles.openfreemap.org/styles/liberty',
                    ),
                    initialCameraPosition: const CameraPosition(
                      target: LatLng(53.1267, 18.04199),
                      zoom: 14,
                    ),
                    trackCameraPosition: true,
                    onMapCreated: (c) => controller = c,
                    onStyleLoadedCallback: setup,
                    onCameraIdle: () {
                      if (!mounted || !ready) return;
                      revision++;
                      final next = controller?.cameraPosition?.zoom ?? zoom;
                      if (next != zoom) {
                        zoom = next;
                        redraw();
                      }
                      if (page != null && !moved) setState(() => moved = true);
                    },
                  ),
                  if (busy || (!ready && error == null))
                    const LinearProgressIndicator(),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 8, 14, 6),
              child: Column(
                children: [
                  Text(
                    error ??
                        (!ready
                            ? 'Ładowanie mapy…'
                            : busy
                            ? 'Pobieranie spraw…'
                            : [
                                if (moved)
                                  'Zmieniono obszar. Pobierz dane ponownie.',
                                if (page?.truncated == true)
                                  'Limit 150 wpisów. Przybliż mapę.',
                                if ((page?.skipped ?? 0) > 0)
                                  'Pominięte wpisy: ${page!.skipped}.',
                                if (rows.isEmpty)
                                  'Brak wpisów dla tego wyboru.',
                              ].join(' ')),
                    textAlign: TextAlign.center,
                  ),
                  Row(
                    children: [
                      Expanded(
                        child: FilledButton.icon(
                          onPressed: ready && !busy ? fetch : null,
                          icon: const Icon(Icons.refresh),
                          label: const Text('Pobierz obszar'),
                        ),
                      ),
                      TextButton.icon(
                        onPressed: rows.isEmpty ? null : () => details(rows),
                        icon: const Icon(Icons.list),
                        label: Text('Lista (${rows.length})'),
                      ),
                    ],
                  ),
                  Text(
                    'GUNB · Geoportal  /  Obrysy działek, liczby wpisów',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
