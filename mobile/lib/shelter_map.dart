import 'radiation.dart';
import 'dose_sheet.dart';
import 'paa_hourly.dart';

import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:geolocator/geolocator.dart';
import 'package:maplibre_gl/maplibre_gl.dart';

import 'map_interaction.dart';
import 'map_layers.dart';
import 'official_map_warnings.dart';
import 'map_render_queue.dart';
import 'model.dart';
import 'neptun_warnings.dart';
import 'shelters.dart';
import 'shelter_markers.dart';
import 'ui/safety_event_card.dart';

class _MapLegend extends StatelessWidget {
  final bool showAlerts;
  final bool showImgw;
  final bool showShelters;
  final bool showWatched;
  final bool showRadiation;

  const _MapLegend({
    required this.showAlerts,
    required this.showImgw,
    required this.showShelters,
    required this.showWatched,
    required this.showRadiation,
  });

  @override
  Widget build(BuildContext context) {
    final items = <Widget>[
      if (showAlerts)
        const _MapLegendItem(
          color: Color(0xffb3261e),
          label: 'Alerty i komunikaty',
        ),
      if (showImgw)
        const _MapLegendItem(
          color: Color(0xff1565c0),
          label: 'Ostrzeżenia IMGW',
        ),
      if (showShelters)
        const _MapLegendItem(
          color: Color(0xff2e7d32),
          label: 'Punkty schronienia',
        ),
      if (showWatched)
        const _MapLegendItem(
          color: Color(0xffef6c00),
          label: 'Obserwowane miejsca',
        ),
      if (showRadiation)
        SizedBox(
          width: double.infinity,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                'PAA • Moc dawki (µSv/h)',
                style: Theme.of(context).textTheme.labelMedium,
              ),
              const SizedBox(height: 4),
              Wrap(
                alignment: WrapAlignment.center,
                spacing: 12,
                runSpacing: 4,
                children: [
                  for (final band in DoseBand.values)
                    if (band != DoseBand.stale)
                      _MapLegendItem(color: band.color, label: band.label),
                  const Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.radio_button_unchecked, size: 14),
                      SizedBox(width: 4),
                      Flexible(
                        child: Text(
                          'Pierścień • ostatni zapis',
                          style: TextStyle(fontSize: 12),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Text(
                'Pulsująca obwódka powyżej 0,3 µSv/h oznacza odczyt wymagający weryfikacji. Pomiar nie jest alarmem.',
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
          ),
        ),
    ];
    if (items.isEmpty) return const SizedBox.shrink();

    return Material(
      key: const ValueKey('map-legend'),
      color: Theme.of(context).colorScheme.surface.withValues(alpha: 0.94),
      borderRadius: BorderRadius.circular(12),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
        child: Wrap(
          alignment: WrapAlignment.center,
          spacing: 14,
          runSpacing: 6,
          children: items,
        ),
      ),
    );
  }
}

class _MapLegendItem extends StatelessWidget {
  final Color color;
  final String label;

  const _MapLegendItem({required this.color, required this.label});

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Container(
        width: 10,
        height: 10,
        decoration: BoxDecoration(color: color, shape: BoxShape.circle),
      ),
      const SizedBox(width: 5),
      Flexible(
        child: Text(label, style: Theme.of(context).textTheme.labelSmall),
      ),
    ],
  );
}

class ShelterMap extends StatefulWidget {
  final DataRepository repository;
  final String region;
  final bool ukraine;
  final bool active;
  final Snapshot? snapshot;
  final Map<String, dynamic>? radiation;
  final bool radiationOnline;
  final Snapshot? regionalSnapshot;
  final bool regionalOnline;
  final List<SafetyEvent> events;
  final List<WatchedLocation> watchedLocations;
  final void Function(SafetyEvent) openEvent;
  final void Function(String) openLink;
  const ShelterMap({
    super.key,
    this.active = true,
    this.snapshot,
    this.radiation,
    this.radiationOnline = false,
    this.regionalSnapshot,
    this.regionalOnline = false,
    required this.events,
    required this.watchedLocations,
    required this.openEvent,
    required this.repository,
    required this.region,
    required this.ukraine,
    required this.openLink,
  });
  @override
  State<ShelterMap> createState() => _ShelterMapState();
}

class _ShelterMapState extends State<ShelterMap> {
  MapLibreMapController? controller;
  Timer? debounce, clock, styleFallback, onlineRetry;
  bool showRadiation = false, locating = false;
  bool showEvents = true, showImgw = true, showWatched = true;
  bool showShelters = true;
  bool showGpsInterference = false, gpsInterferenceLoading = false;
  bool legendAlertsVisible = false, legendImgwVisible = false;
  bool hasWarningMarkers = false;
  bool legendSheltersVisible = false, legendWatchedVisible = false;
  bool legendRadiationVisible = false;
  bool ready = false, loading = false, online = false, fallbackStyle = false;
  bool nationalEventsLoading = false;
  String? nationalEventsError;
  bool radiationRefreshRunning = false, radiationOverrideOnline = false;
  int ticket = 0, gpsInterferenceTicket = 0;
  final shelterRenderQueue = MapRenderQueue();
  bool openingShelter = false;
  bool shelterZoomVisible = true;
  String availability = 'ALL', message = 'Przygotowywanie mapy…';
  String? gpsInterferenceError;
  MapViewport? viewport;
  GpsInterferenceViewport? gpsInterference;
  MapRequest? renderedRequest;
  Snapshot? nationalSnapshot, freshlyFetchedNationalSnapshot;
  List<OfficialWarningFeed> directFeeds = const [];
  PolishWarningMapData? nationalWarnings;
  bool nationalWarningsOnline = false;
  DateTime? nationalEventsUpdatedAt, radiationLastFetch;
  Map<String, dynamic>? radiationOverride;
  Map<String, List<double>> administrativeAnchors = const {};
  ShelterMapProvider get provider => ShelterMapProvider(widget.repository);
  GpsInterferenceProvider get gpsInterferenceProvider =>
      GpsInterferenceProvider(widget.repository);
  Map<String, dynamic>? get currentRadiation =>
      radiationOverride ?? widget.radiation;
  bool get currentRadiationOnline => radiationOverride != null
      ? radiationOverrideOnline
      : widget.radiationOnline;

  bool get currentRadiationHasPoints {
    final raw = currentRadiation;
    if (raw == null) return false;
    try {
      return (RadiationData.parse(raw).data['measurements'] as List).isNotEmpty;
    } catch (_) {
      return false;
    }
  }

  Snapshot? get currentNationalSnapshot {
    final local = widget.snapshot;
    final national = nationalSnapshot;
    if (local == null || local.region != 'PL') return national;
    if (national == null ||
        DateTime.parse(
          local.data['serverTime'] as String,
        ).isAfter(DateTime.parse(national.data['serverTime'] as String))) {
      return local;
    }
    return national;
  }

  List<OfficialWarningFeed> get newerDirectFeeds {
    final snapshot = currentNationalSnapshot;
    if (nationalWarningsOnline) return const [];
    if (snapshot == null) return directFeeds;
    if (nationalEventsError == null && snapshot.freshAt(DateTime.now())) {
      return const [];
    }
    final snapshotTime = DateTime.parse(snapshot.data['serverTime'] as String);
    return directFeeds
        .where((feed) => feed.checkedAt.isAfter(snapshotTime))
        .toList();
  }

  bool usableRsoSnapshot(Snapshot snapshot, PolishWarningMapData overview) {
    final rsoUpdated = DateTime.tryParse(
      '${overview.sources['RSO']?['lastSuccess'] ?? ''}',
    );
    return rsoUpdated != null &&
        !DateTime.parse(
          snapshot.data['serverTime'] as String,
        ).isBefore(rsoUpdated);
  }

  List<SafetyEvent> get contextEvents {
    final overview = nationalWarnings;
    if (nationalWarningsOnline && overview != null) {
      final snapshot = currentNationalSnapshot;
      if (!overview.includesRsoNotices &&
          snapshot != null &&
          usableRsoSnapshot(snapshot, overview)) {
        return mergeMapRsoNotices(
          overview.events,
          snapshot.events,
          DateTime.now(),
        );
      }
      return overview.events;
    }
    final base =
        currentNationalSnapshot?.alertEvents ??
        nationalWarnings?.events ??
        widget.events;
    final feeds = newerDirectFeeds;
    if (feeds.isEmpty) return base;
    final replaced = feeds.map((feed) => feed.source).toSet();
    final events = <String, SafetyEvent>{};
    for (final event in base) {
      final reports = event.reports;
      if (reports.every(
        (r) => r.sources.every((s) => !replaced.contains(s['id'])),
      )) {
        events[event.id] = event;
      } else {
        for (final report in reports) {
          if (report.sources.any((s) => !replaced.contains(s['id']))) {
            events[report.id] = report;
          }
        }
      }
    }
    for (final feed in feeds) {
      for (final event in feed.events) {
        events[event.id] = event;
      }
    }
    return events.values.toList();
  }

  String warningLayerStatus({required bool imgw, required bool hasMarkers}) {
    final snapshot = currentNationalSnapshot;
    final hasLiveFeed = nationalWarningsOnline && nationalWarnings != null;
    if (!hasLiveFeed &&
        snapshot == null &&
        nationalWarnings == null &&
        newerDirectFeeds.isEmpty) {
      if (nationalEventsLoading) return 'Pobieranie danych…';
      return widget.regionalSnapshot == null
          ? 'Dane niedostępne'
          : 'Dane krajowe niedostępne · widok regionalny';
    }
    final now = DateTime.now();
    final liveSnapshot =
        snapshot != null &&
        (identical(snapshot, freshlyFetchedNationalSnapshot) ||
            identical(snapshot, widget.regionalSnapshot) &&
                widget.regionalOnline) &&
        snapshot.freshAt(now);
    if (!hasLiveFeed && !liveSnapshot) {
      if (newerDirectFeeds.isNotEmpty) return 'Częściowe dane źródeł';
      return 'Ostatni zapis';
    }
    final sources = hasLiveFeed
        ? nationalWarnings!.sources.values
        : (snapshot!.data['sources'] as List).whereType<Map>();
    final matching = sources.where((source) {
      if (source['enabled'] == false) return false;
      final id = source['id'];
      final isImgw = id == 'IMGW_METEO' || id == 'IMGW_HYDRO';
      return imgw ? isImgw : !isImgw && source['sourceClass'] == 'STATUS';
    });
    final current =
        matching.isNotEmpty &&
        matching.every((source) {
          final last = DateTime.tryParse('${source['lastSuccess'] ?? ''}');
          final maxAge = source['maxAgeSeconds'];
          return source['state'] == 'HEALTHY' &&
              last != null &&
              maxAge is num &&
              maxAge > 0 &&
              !last.isAfter(now.add(const Duration(seconds: 30))) &&
              now.difference(last).inMilliseconds < maxAge * 1000;
        });
    if (!current) {
      return hasMarkers
          ? 'Widoczne w kadrze · aktualność części danych niepotwierdzona'
          : 'Brak znaczników w kadrze · dane niepełne';
    }
    return hasMarkers ? 'Widoczne w kadrze' : 'Brak znaczników w kadrze';
  }

  List<double>? visibleLegendBbox;

  List<Map<String, dynamic>> contextEventFeatures(DateTime now) =>
      markMapRcbCounts(
        markMapCategoryCollisions(
          contextEvents
              .where(
                (event) => mapEventVisibleForLayers(
                  event,
                  showEvents: showEvents,
                  showImgw: showImgw,
                ),
              )
              .expand(
                (event) => mapEventFeatures(
                  event,
                  now,
                  administrativeAnchors: administrativeAnchors,
                ),
              )
              .toList(),
        ),
      );

  bool featureInsideBbox(Map feature, List<double> bbox) {
    final geometry = feature['geometry'];
    if (geometry is! Map || geometry['type'] != 'Point') return false;
    final coordinates = geometry['coordinates'];
    if (coordinates is! List || coordinates.length != 2) return false;
    final lon = coordinates[0], lat = coordinates[1];
    if (lon is! num || lat is! num) return false;
    return lon >= bbox[0] && lon <= bbox[2] && lat >= bbox[1] && lat <= bbox[3];
  }

  String? featurePointKey(Map feature) {
    final geometry = feature['geometry'];
    if (geometry is! Map || geometry['type'] != 'Point') return null;
    final coordinates = geometry['coordinates'];
    if (coordinates is! List || coordinates.length != 2) return null;
    final lon = coordinates[0], lat = coordinates[1];
    if (lon is! num || lat is! num) return null;
    return '${lon.toDouble().toStringAsFixed(6)}:'
        '${lat.toDouble().toStringAsFixed(6)}';
  }

  bool viewportHasSheltersInBbox(MapViewport? value, List<double> bbox) {
    final features = value?.data['features'];
    if (features is! List) return false;
    return features.whereType<Map>().any(
      (feature) => featureInsideBbox(feature, bbox),
    );
  }

  Future<void> syncShelterAnnotations(MapViewport? value, int current) =>
      shelterRenderQueue.run(
        isCurrent: () => mounted && ready && current == ticket,
        render: (isCurrent) => renderShelterAnnotations(value, isCurrent),
      );

  Future<void> renderShelterAnnotations(
    MapViewport? value,
    bool Function() isCurrent,
  ) async {
    final c = controller;
    if (c == null || !ready || widget.ukraine) return;
    final pixelRatio = MediaQuery.devicePixelRatioOf(context);

    await c.clearCircles();
    if (!isCurrent()) return;
    await c.clearSymbols();
    if (!isCurrent()) return;
    final rawFeatures = value?.data['features'];
    if (rawFeatures is! List || rawFeatures.isEmpty) return;

    final metadataZoom = value?.metadata['zoom'];
    final zoom =
        c.cameraPosition?.zoom ??
        (metadataZoom is num ? metadataZoom.toDouble() : 10.0);
    if (!showShelters || !mapShowsShelters(zoom)) return;
    final options = <CircleOptions>[];
    final data = <Map<String, dynamic>>[];
    final labels = <SymbolOptions>[];
    final labelData = <Map<String, dynamic>>[];
    final labelImages = <String, String>{};

    for (final feature in shelterDisplayFeatures(rawFeatures, zoom)) {
      final coordinates = feature['geometry']['coordinates'] as List;
      final p = Map<String, dynamic>.from(feature['properties'] as Map);
      final lon = (coordinates[0] as num).toDouble();
      final lat = (coordinates[1] as num).toDouble();
      final annotationData = <String, dynamic>{
        'kind': 'shelter-annotation',
        'properties': p,
        'coordinates': [lon, lat],
      };
      if (p['cluster'] == true) {
        final count = p['point_count'] as int;
        final imageKey = '$count:$pixelRatio';
        var imageName = labelImages[imageKey];
        if (imageName == null) {
          imageName = 'shelter-cluster-${labelImages.length}';
          final bytes = await shelterClusterImage(count, pixelRatio);
          if (!isCurrent()) return;
          await c.addImage(imageName, bytes);
          if (!isCurrent()) return;
          labelImages[imageKey] = imageName;
        }
        labels.add(
          SymbolOptions(
            geometry: LatLng(lat, lon),
            iconImage: imageName,
            iconSize: 1,
            iconAnchor: 'center',
            zIndex: 2,
          ),
        );
        labelData.add(annotationData);
      } else {
        options.add(
          CircleOptions(
            geometry: LatLng(lat, lon),
            circleColor: '#2e7d32',
            circleRadius: 6,
            circleOpacity: 0.92,
            circleStrokeColor: '#ffffff',
            circleStrokeWidth: 1.5,
          ),
        );
        data.add(annotationData);
      }
    }
    if (options.isNotEmpty) {
      await c.addCircles(options, data);
    }
    if (!isCurrent()) return;
    if (labels.isNotEmpty) {
      await c.addSymbols(labels, labelData);
    }
  }

  Future<void> openShelterData(
    Map<String, dynamic> properties,
    List<dynamic> coordinates,
  ) async {
    final c = controller;
    if (c == null || !mounted || coordinates.length != 2) return;
    final lon = coordinates[0], lat = coordinates[1];
    if (lon is! num || lat is! num) return;

    if (properties['cluster'] == true) {
      final expansionZoom = properties['expansionZoom'];
      if (expansionZoom is num) {
        await c.animateCamera(
          CameraUpdate.newLatLngZoom(
            LatLng(lat.toDouble(), lon.toDouble()),
            expansionZoom.toDouble(),
          ),
        );
      }
      return;
    }

    final shelter = ShelterPoint.parse(properties);
    final navigationUrl = shelterNavigationUrl(
      latitude: (shelter.data['latitude'] as num).toDouble(),
      longitude: (shelter.data['longitude'] as num).toDouble(),
    );
    if (!mounted) return;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (context) => SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                shelter.address,
                style: Theme.of(context).textTheme.titleLarge,
              ),
              Text('${properties['municipality']} • ${properties['county']}'),
              Text(shelter.availability),
              const Text(
                'Punkt schronienia wg PSP. Klasa ochrony, pojemność i bieżący dostęp nie są potwierdzone.',
              ),
              Text('Data danych: ${properties['dataDate']}'),
              if (!online || viewport?.freshAt(DateTime.now()) != true)
                const Text(
                  'Ostatnie zapisane dane — aktualność niepotwierdzona',
                ),
              const SizedBox(height: 12),
              SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  onPressed: () {
                    Navigator.of(context).pop();
                    widget.openLink(navigationUrl);
                  },
                  icon: const Icon(Icons.navigation_outlined),
                  label: const Text('Nawiguj do schronu'),
                ),
              ),
              TextButton(
                onPressed: () => widget.openLink(
                  'https://dane.gov.pl/pl/dataset/28058,punkty-schronienia-w-polsce',
                ),
                child: const Text('Źródło: KG PSP / dane.gov.pl'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> openShelterAnnotation(Map<String, dynamic>? raw) async {
    if (raw == null || raw['kind'] != 'shelter-annotation' || openingShelter) {
      return;
    }
    final properties = raw['properties'];
    final coordinates = raw['coordinates'];
    if (properties is! Map || coordinates is! List) return;
    openingShelter = true;
    try {
      await openShelterData(
        Map<String, dynamic>.from(properties),
        List<dynamic>.from(coordinates),
      );
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Nie udało się otworzyć schronienia')),
        );
      }
    } finally {
      openingShelter = false;
    }
  }

  Future<void> openShelterCircle(Circle circle) =>
      openShelterAnnotation(circle.data);

  Future<void> openShelterSymbol(Symbol symbol) =>
      openShelterAnnotation(symbol.data);

  void updateMapLegend(
    List<double> bbox, {
    bool? sheltersVisible,
    bool? radiationVisible,
  }) {
    final eventFeatures = contextEventFeatures(DateTime.now());
    bool categoryVisible(String category) => eventFeatures.any((feature) {
      if (!featureInsideBbox(feature, bbox)) return false;
      final properties = feature['properties'];
      return properties is Map && properties['mapCategory'] == category;
    });
    final watchedVisible =
        showWatched &&
        widget.watchedLocations.any(
          (location) =>
              location.longitude >= bbox[0] &&
              location.longitude <= bbox[2] &&
              location.latitude >= bbox[1] &&
              location.latitude <= bbox[3],
        );
    final nextAlerts = showEvents && categoryVisible('ALERT');
    final nextImgw = showImgw && categoryVisible('IMGW');
    final nextShelters =
        showShelters && (sheltersVisible ?? legendSheltersVisible);
    final nextRadiation = showRadiation
        ? (radiationVisible ?? legendRadiationVisible)
        : false;
    final nextBbox = List<double>.from(bbox);
    if (!mounted) return;
    if (legendAlertsVisible == nextAlerts &&
        legendImgwVisible == nextImgw &&
        hasWarningMarkers == eventFeatures.isNotEmpty &&
        legendSheltersVisible == nextShelters &&
        legendWatchedVisible == watchedVisible &&
        legendRadiationVisible == nextRadiation) {
      visibleLegendBbox = nextBbox;
      return;
    }
    setState(() {
      visibleLegendBbox = nextBbox;
      legendAlertsVisible = nextAlerts;
      legendImgwVisible = nextImgw;
      hasWarningMarkers = eventFeatures.isNotEmpty;
      legendSheltersVisible = nextShelters;
      legendWatchedVisible = watchedVisible;
      legendRadiationVisible = nextRadiation;
    });
  }

  LatLng get homeTarget {
    final lat = widget.repository.primaryLocationLatitude;
    final lon = widget.repository.primaryLocationLongitude;
    return lat != null && lon != null
        ? LatLng(lat, lon)
        : const LatLng(52.1, 19.4);
  }

  double get homeZoom =>
      widget.repository.primaryLocationLatitude != null ? 10.5 : 5.2;

  static const empty = {'type': 'FeatureCollection', 'features': <dynamic>[]};
  static const onlineStyle = String.fromEnvironment(
    'MAP_STYLE_URL',
    defaultValue: 'https://tiles.openfreemap.org/styles/liberty',
  );
  static const offlineStyle =
      '{"version":8,"name":"Bezpieczna Polska offline","sources":{},"layers":[{"id":"offline-background","type":"background","paint":{"background-color":"#e9ecef"}}]}';
  @override
  void initState() {
    super.initState();
    nationalSnapshot = widget.repository.cached('PL');
    directFeeds = widget.repository.officialMapWarnings.cached();
    widget.repository.officialMapWarnings.addListener(updateDirectWarnings);
    nationalWarnings = widget.repository.cachedPolishWarningMap(overview: true);
    clock = Timer.periodic(const Duration(minutes: 1), (_) {
      if (!mounted || !widget.active) return;
      setState(() {});
      if (showRadiation) {
        final c = controller;
        final bbox = visibleLegendBbox;
        if (ready && c != null && bbox != null && !loading) {
          unawaited(renderRadiation(c, bbox).catchError((Object _) {}));
        }
        unawaited(refreshRadiationSnapshot());
      }
      unawaited(syncContextLayers());
      unawaited(refreshNationalEvents());
    });
  }

  void updateDirectWarnings() {
    setState(
      () => directFeeds = widget.repository.officialMapWarnings.cached(),
    );
    if (widget.active) unawaited(syncContextLayers());
  }

  @override
  void didUpdateWidget(covariant ShelterMap oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.repository != widget.repository) {
      oldWidget.repository.officialMapWarnings.removeListener(
        updateDirectWarnings,
      );
      widget.repository.officialMapWarnings.addListener(updateDirectWarnings);
      directFeeds = widget.repository.officialMapWarnings.cached();
    }
    if (oldWidget.region != widget.region ||
        oldWidget.repository != widget.repository ||
        (oldWidget.radiation != widget.radiation &&
            (radiationOverride == null ||
                !showRadiation ||
                widget.radiation == null))) {
      radiationOverride = null;
      radiationOverrideOnline = false;
      radiationLastFetch = null;
    }
    if (showRadiation &&
        (oldWidget.radiation != widget.radiation ||
            oldWidget.radiationOnline != widget.radiationOnline)) {
      idle();
    }
    if (widget.snapshot != null && oldWidget.snapshot != widget.snapshot) {
      nationalEventsError = null;
    }
    if (widget.active &&
        (!oldWidget.active ||
            oldWidget.events != widget.events ||
            oldWidget.snapshot != widget.snapshot ||
            oldWidget.watchedLocations != widget.watchedLocations)) {
      unawaited(syncContextLayers());
    }
    if (!oldWidget.active && widget.active) {
      idle();
    } else if (oldWidget.active && !widget.active) {
      _updatePulse(false);
      debounce?.cancel();
      onlineRetry?.cancel();
    }
    if (oldWidget.region != widget.region) {
      nationalSnapshot = widget.repository.cached('PL');
      nationalEventsUpdatedAt = null;
      nationalEventsError = null;
      idle();
    }
  }

  Future<void> refreshRadiationSnapshot({bool force = false}) async {
    if (!mounted || !showRadiation || radiationRefreshRunning) return;
    final now = DateTime.now();
    final retryAfter = currentRadiationHasPoints
        ? const Duration(minutes: 5)
        : const Duration(minutes: 1);
    if (!force &&
        radiationLastFetch != null &&
        now.difference(radiationLastFetch!) < retryAfter) {
      return;
    }
    radiationRefreshRunning = true;
    radiationLastFetch = now;
    try {
      final region = widget.region;
      final repo = widget.repository;
      final generation = repo.dataGeneration;
      final snapshot = await repo.refresh(region);
      final raw = snapshot.data['radiation'];
      if (raw is! Map) throw const FormatException('Brak danych PAA');
      var normalized = RadiationData.parse(raw).data;
      if (!mounted ||
          !showRadiation ||
          widget.region != region ||
          repo != widget.repository ||
          generation != repo.dataGeneration) {
        return;
      }
      try {
        final updated = await refreshPaaHours(
          repo.client,
          normalized,
          DateTime.now(),
        );
        if (!identical(updated, normalized) &&
            generation == repo.dataGeneration) {
          normalized = updated;
          await repo.recordDoseHistory(region, normalized);
        }
      } catch (_) {
        // Keep the dated server values if the official hourly feed is unavailable.
      }
      if (!mounted ||
          !showRadiation ||
          widget.region != region ||
          repo != widget.repository ||
          generation != repo.dataGeneration) {
        return;
      }
      setState(() {
        radiationOverride = normalized;
        radiationOverrideOnline = true;
      });
    } catch (_) {
      if (mounted && radiationOverride != null) {
        setState(() => radiationOverrideOnline = false);
      }
    } finally {
      radiationRefreshRunning = false;
      if (mounted) unawaited(refresh());
    }
  }

  @override
  void dispose() {
    widget.repository.officialMapWarnings.removeListener(updateDirectWarnings);
    ticket++;
    ready = false;
    controller = null;
    debounce?.cancel();
    _pulse?.cancel();
    clock?.cancel();
    styleFallback?.cancel();
    onlineRetry?.cancel();
    super.dispose();
  }

  void armStyleFallback(MapLibreMapController c) {
    styleFallback?.cancel();
    styleFallback = Timer(const Duration(seconds: 4), () async {
      if (!mounted || ready || controller != c) return;
      try {
        fallbackStyle = true;
        await c.setStyle(offlineStyle);
        if (mounted) {
          setState(
            () => message =
                'OFFLINE MAPA • podkład sieciowy nie odpowiedział. Uruchomiono lokalne płótno dla zapisanych overlayów.',
          );
        }
      } catch (_) {
        if (mounted) {
          setState(
            () => message =
                'Nie udało się uruchomić ani podkładu online, ani lokalnego płótna mapy.',
          );
        }
      }
    });
  }

  Future<void> retryOnlineStyle() async {
    final c = controller;
    if (c == null) return;
    setState(() {
      ready = false;
      fallbackStyle = false;
      message = 'Ładowanie podkładu online…';
    });
    armStyleFallback(c);
    try {
      await c.setStyle(onlineStyle);
    } catch (_) {
      // Timer above switches to the local style without claiming live map data.
    }
  }

  Future<void> styled() async {
    if (!mounted) return;
    final c = controller;
    if (c == null) return;
    styleFallback?.cancel();
    try {
      // Changing annotation placement rebuilds its native layer at the top.
      // Configure it before adding context layers so later shelter refreshes
      // never cover watched places or the user's position.
      await c.setSymbolIconAllowOverlap(true);
      await c.setSymbolIconIgnorePlacement(true);
      if (!widget.ukraine) {
        final voivodeships =
            jsonDecode(
                  await rootBundle.loadString(
                    'assets/poland_voivodeships_min.geojson',
                  ),
                )
                as Map<String, dynamic>;
        try {
          final rawAnchors =
              jsonDecode(
                    await rootBundle.loadString(
                      'assets/poland_powiat_centroids.json',
                    ),
                  )
                  as Map<String, dynamic>;
          final rawPowiaty = rawAnchors['powiaty'];
          if (rawAnchors['schemaVersion'] != 2 || rawPowiaty is! Map) {
            throw const FormatException('Niepoprawne centroidy TERYT');
          }
          final parsed = <String, List<double>>{};
          for (final entry in rawPowiaty.entries) {
            final coordinates = entry.value;
            if (entry.key is! String ||
                !RegExp(r'^\d{4}$').hasMatch(entry.key as String) ||
                coordinates is! List ||
                coordinates.length != 2 ||
                coordinates.any((value) => value is! num)) {
              throw const FormatException('Niepoprawny punkt TERYT');
            }
            parsed[entry.key as String] = [
              (coordinates[0] as num).toDouble(),
              (coordinates[1] as num).toDouble(),
            ];
          }
          if (parsed.length < 300) {
            throw const FormatException('Niepełny zestaw centroidów TERYT');
          }
          administrativeAnchors = parsed;
        } catch (_) {
          // Map remains usable; a missing local helper must not break live data.
          administrativeAnchors = const {};
        }
        await c.addSource(
          'voivodeships',
          GeojsonSourceProperties(data: voivodeships),
        );
        await c.addLineLayer(
          'voivodeships',
          'voivodeship-borders',
          const LineLayerProperties(
            lineColor: '#5f6b73',
            lineWidth: 1.0,
            lineOpacity: 0.30,
          ),
        );
      }
      await c.addSource(
        'gps-interference',
        GeojsonSourceProperties(data: empty),
      );
      await c.addFillLayer(
        'gps-interference',
        'gps-interference-fill',
        const FillLayerProperties(
          fillColor: [
            'match',
            ['get', 'level'],
            'HIGH',
            '#e53935',
            'MEDIUM',
            '#fdd835',
            '#43a047',
          ],
          fillOpacity: 0.42,
          fillOutlineColor: '#455a64',
        ),
      );
      await c.addSource('radiation', GeojsonSourceProperties(data: empty));
      await c.addCircleLayer(
        'radiation',
        'radiation-halo',
        _halo(0),
        filter: [
          '==',
          ['get', 'verify'],
          true,
        ],
      );
      await c.addCircleLayer(
        'radiation',
        'radiation-points',
        const CircleLayerProperties(
          circleColor: [
            'to-color',
            ['get', 'doseColor'],
          ],
          circleRadius: [
            'case',
            ['get', 'archived'],
            5,
            7,
          ],
          circleOpacity: [
            'case',
            ['get', 'archived'],
            0.0,
            1.0,
          ],
          circleStrokeColor: [
            'case',
            ['get', 'archived'],
            [
              'to-color',
              ['get', 'doseColor'],
            ],
            ['to-color', '#182631'],
          ],
          circleStrokeWidth: [
            'case',
            ['get', 'archived'],
            3,
            1.5,
          ],
        ),
      );
      await c.addSource('shelters', GeojsonSourceProperties(data: empty));
      // Shelter circles and cluster counts are rendered through MapLibre
      // annotations. This avoids Android style-source refresh issues after
      // panning and keeps count labels above the green cluster circles.
      await c.addSource('events', GeojsonSourceProperties(data: empty));
      await c.addCircleLayer(
        'events',
        'event-alert-points',
        const CircleLayerProperties(
          circleColor: '#b3261e',
          circleRadius: 8,
          circleStrokeColor: '#ffffff',
          circleStrokeWidth: 2,
        ),
        filter: [
          'all',
          [
            '==',
            ['get', 'mapCategory'],
            'ALERT',
          ],
          [
            '==',
            ['get', 'mapCollision'],
            false,
          ],
        ],
      );
      await c.addCircleLayer(
        'events',
        'event-imgw-points',
        const CircleLayerProperties(
          circleColor: '#1565c0',
          circleRadius: 8,
          circleStrokeColor: '#ffffff',
          circleStrokeWidth: 2,
        ),
        filter: [
          'all',
          [
            '==',
            ['get', 'mapCategory'],
            'IMGW',
          ],
          [
            '==',
            ['get', 'mapCollision'],
            false,
          ],
        ],
      );
      await c.addCircleLayer(
        'events',
        'event-alert-collision-points',
        const CircleLayerProperties(
          circleColor: '#b3261e',
          circleRadius: 8,
          circleStrokeColor: '#ffffff',
          circleStrokeWidth: 2,
          circleTranslate: [-9.0, 0.0],
        ),
        filter: [
          'all',
          [
            '==',
            ['get', 'mapCategory'],
            'ALERT',
          ],
          [
            '==',
            ['get', 'mapCollision'],
            true,
          ],
        ],
      );
      await c.addCircleLayer(
        'events',
        'event-imgw-collision-points',
        const CircleLayerProperties(
          circleColor: '#1565c0',
          circleRadius: 8,
          circleStrokeColor: '#ffffff',
          circleStrokeWidth: 2,
          circleTranslate: [9.0, 0.0],
        ),
        filter: [
          'all',
          [
            '==',
            ['get', 'mapCategory'],
            'IMGW',
          ],
          [
            '==',
            ['get', 'mapCollision'],
            true,
          ],
        ],
      );
      await c.addSymbolLayer(
        'events',
        'event-rcb-counts',
        const SymbolLayerProperties(
          textField: [
            'to-string',
            ['get', 'mapRcbCount'],
          ],
          textSize: 11,
          textColor: '#ffffff',
          textAllowOverlap: true,
          textIgnorePlacement: true,
        ),
        filter: [
          'all',
          [
            '==',
            ['get', 'mapIsRcb'],
            true,
          ],
          [
            '>',
            ['get', 'mapRcbCount'],
            1,
          ],
          [
            '==',
            ['get', 'mapRcbCountLeader'],
            true,
          ],
          [
            '==',
            ['get', 'mapCollision'],
            false,
          ],
        ],
      );
      await c.addSymbolLayer(
        'events',
        'event-rcb-collision-counts',
        const SymbolLayerProperties(
          textField: [
            'to-string',
            ['get', 'mapRcbCount'],
          ],
          textSize: 11,
          textColor: '#ffffff',
          textTranslate: [-9.0, 0.0],
          textAllowOverlap: true,
          textIgnorePlacement: true,
        ),
        filter: [
          'all',
          [
            '==',
            ['get', 'mapIsRcb'],
            true,
          ],
          [
            '>',
            ['get', 'mapRcbCount'],
            1,
          ],
          [
            '==',
            ['get', 'mapRcbCountLeader'],
            true,
          ],
          [
            '==',
            ['get', 'mapCollision'],
            true,
          ],
        ],
      );
      await c.addSource('watched', GeojsonSourceProperties(data: empty));
      await c.addCircleLayer(
        'watched',
        'watched-points',
        const CircleLayerProperties(
          circleColor: '#ef6c00',
          circleRadius: 7,
          circleStrokeColor: '#ffffff',
          circleStrokeWidth: 2,
        ),
      );
      await c.addSource('user-location', GeojsonSourceProperties(data: empty));
      await c.addCircleLayer(
        'user-location',
        'user-location-point',
        const CircleLayerProperties(
          circleColor: '#1976d2',
          circleRadius: 9,
          circleStrokeColor: '#ffffff',
          circleStrokeWidth: 3,
        ),
        // The location must stay visible without consuming shelter taps.
        enableInteraction: false,
      );
      if (!mounted) return;
      ready = true;
      await syncContextLayers();
      await refresh();
    } catch (_) {
      if (mounted) {
        setState(() => message = 'Nie udało się uruchomić warstwy mapy');
      }
    }
  }

  void cameraMove(CameraPosition position) {
    final visible = mapShowsShelters(position.zoom);
    final hide = shelterZoomVisible && !visible;
    shelterZoomVisible = visible;
    if (!hide || !mounted || !ready || widget.ukraine) return;
    // Invalidate a pending close-up request before it can restore markers on
    // the overview. Clear annotations without waiting for network refreshes.
    final current = ++ticket;
    onlineRetry?.cancel();
    viewport = null;
    renderedRequest = null;
    unawaited(syncShelterAnnotations(null, current));
    setState(() {
      loading = false;
      legendSheltersVisible = false;
      message =
          'Przybliż mapę do miasta lub okolicy, aby zobaczyć schronienia.';
    });
  }

  void idle() {
    if (!widget.active) return;
    debounce?.cancel();
    debounce = Timer(const Duration(milliseconds: 350), refresh);
  }

  void scheduleOnlineRetry() {
    onlineRetry?.cancel();
    if (!mounted || !widget.active || widget.ukraine || !ready) return;
    onlineRetry = Timer(const Duration(seconds: 15), () {
      if (!mounted || !ready || loading || online || widget.ukraine) {
        return;
      }
      unawaited(refresh());
    });
  }

  Future<void> refreshNationalEvents({bool force = false}) async {
    if (!ready ||
        !widget.active ||
        widget.repository.api.isEmpty ||
        nationalEventsLoading) {
      return;
    }
    final now = DateTime.now();
    if (!force &&
        nationalEventsUpdatedAt != null &&
        now.difference(nationalEventsUpdatedAt!) < const Duration(minutes: 1)) {
      return;
    }
    setState(() => nationalEventsLoading = true);
    final repository = widget.repository;
    var directStarted = false;
    void readDirect() {
      if (directStarted || !mounted || !widget.active) return;
      directStarted = true;
      unawaited(repository.officialMapWarnings.refresh(force: force));
    }

    Timer? slowSnapshot;
    if (force || currentNationalSnapshot == null) {
      readDirect();
    } else {
      slowSnapshot = Timer(const Duration(seconds: 4), readDirect);
    }
    final generation = repository.dataGeneration;
    try {
      try {
        final data = await repository.refreshPolishWarningMap(overview: true);
        if (!mounted || generation != repository.dataGeneration) return;
        nationalWarnings = data;
        nationalWarningsOnline = true;
        nationalEventsError = null;
        final snapshot = currentNationalSnapshot;
        if (!data.includesRsoNotices &&
            data.sources['RSO']?['lastSuccess'] != null &&
            (snapshot == null || !usableRsoSnapshot(snapshot, data))) {
          setState(() {});
          unawaited(syncContextLayers());
          try {
            final refreshed = await repository.refresh('PL');
            if (mounted && generation == repository.dataGeneration) {
              nationalSnapshot = freshlyFetchedNationalSnapshot = refreshed;
            }
          } catch (_) {
            // The overview remains usable even if RSO cannot be supplemented.
          }
        }
        return;
      } catch (_) {
        if (!mounted || generation != repository.dataGeneration) return;
        nationalWarningsOnline = false;
      }
      final snapshot = await repository.refresh('PL');
      if (!mounted || generation != repository.dataGeneration) return;
      nationalSnapshot = freshlyFetchedNationalSnapshot = snapshot;
      nationalEventsError = null;
    } catch (error) {
      if (!mounted || generation != repository.dataGeneration) return;
      freshlyFetchedNationalSnapshot = null;
      if (error is ApiFailure && error.kind != ApiFailureKind.notConfigured) {
        readDirect();
      }
      nationalEventsError = error is ApiFailure && error.statusCode != null
          ? 'Nie udało się pobrać pełnej listy ostrzeżeń (HTTP ${error.statusCode}).'
          : 'Nie udało się pobrać pełnej listy ostrzeżeń dla Polski.';
    } finally {
      slowSnapshot?.cancel();
      nationalEventsUpdatedAt = DateTime.now();
      nationalEventsLoading = false;
      if (mounted && generation == repository.dataGeneration) {
        setState(() {});
        unawaited(syncContextLayers());
      }
    }
  }

  Future<void> syncContextLayers() async {
    final c = controller;
    if (!widget.active || !ready || c == null || widget.ukraine) return;

    final eventFeatures = contextEventFeatures(DateTime.now());
    final watchedFeatures = showWatched
        ? widget.watchedLocations
              .map(
                (location) => {
                  'type': 'Feature',
                  'geometry': {
                    'type': 'Point',
                    'coordinates': [location.longitude, location.latitude],
                  },
                  'properties': {
                    'locationId': location.id,
                    'label': location.label,
                  },
                },
              )
              .toList()
        : <Map<String, dynamic>>[];

    await c.setGeoJsonSource('events', {
      'type': 'FeatureCollection',
      'features': eventFeatures,
    });
    await c.setGeoJsonSource('watched', {
      'type': 'FeatureCollection',
      'features': watchedFeatures,
    });
    final bbox = visibleLegendBbox;
    if (bbox != null) {
      updateMapLegend(bbox);
    }
  }

  Future<void> refreshGpsInterferenceForCurrentViewport() async {
    final c = controller;
    if (!ready || c == null || widget.ukraine || !showGpsInterference) return;
    final bounds = await c.getVisibleRegion();
    final west = bounds.southwest.longitude.clamp(-180, 180).toDouble();
    final east = bounds.northeast.longitude.clamp(-180, 180).toDouble();
    final south = bounds.southwest.latitude.clamp(-85, 85).toDouble();
    final north = bounds.northeast.latitude.clamp(-85, 85).toDouble();
    if (west >= east || south >= north) return;
    await refreshGpsInterferenceForBounds([west, south, east, north]);
  }

  Future<void> refreshGpsInterferenceForBounds(List<double> bbox) async {
    final c = controller;
    if (!ready || c == null || widget.ukraine || !showGpsInterference) return;
    final current = ++gpsInterferenceTicket;
    if (mounted) {
      setState(() {
        gpsInterferenceLoading = true;
        gpsInterferenceError = null;
      });
    }
    try {
      final result = await gpsInterferenceProvider.fetch(bbox);
      if (!mounted ||
          current != gpsInterferenceTicket ||
          !showGpsInterference) {
        return;
      }
      await c.setGeoJsonSource('gps-interference', result.data);
      if (!mounted || current != gpsInterferenceTicket) return;
      setState(() {
        gpsInterference = result;
        gpsInterferenceError = null;
      });
    } catch (failure) {
      if (!mounted || current != gpsInterferenceTicket) return;
      if (gpsInterference == null) {
        await c.setGeoJsonSource('gps-interference', empty);
      }
      setState(() => gpsInterferenceError = apiFailureMessage(failure));
    } finally {
      if (mounted && current == gpsInterferenceTicket) {
        setState(() => gpsInterferenceLoading = false);
      }
    }
  }

  Future<void> setGpsInterferenceVisible(bool value) async {
    setState(() {
      showGpsInterference = value;
      gpsInterferenceError = null;
    });
    if (!value) {
      gpsInterferenceTicket++;
      gpsInterference = null;
      gpsInterferenceLoading = false;
      await controller?.setGeoJsonSource('gps-interference', empty);
      return;
    }
    await refreshGpsInterferenceForCurrentViewport();
  }

  Timer? _pulse;
  bool _pulseBusy = false;

  CircleLayerProperties _halo(double phase) => CircleLayerProperties(
    circleRadius: 11 + phase * 6,
    circleOpacity: 0,
    circleStrokeColor: '#B54209',
    circleStrokeWidth: 2.5,
    circleStrokeOpacity: 0.95 - phase * 0.68,
  );

  void _updatePulse(bool needed) {
    if (!needed ||
        !mounted ||
        !widget.active ||
        !showRadiation ||
        MediaQuery.disableAnimationsOf(context)) {
      _pulse?.cancel();
      _pulse = null;
      return;
    }
    _pulse ??= Timer.periodic(const Duration(milliseconds: 80), (timer) async {
      final c = controller;
      if (c == null ||
          !ready ||
          _pulseBusy ||
          !mounted ||
          !widget.active ||
          !showRadiation) {
        return;
      }
      _pulseBusy = true;
      try {
        await c.setLayerProperties(
          'radiation-halo',
          _halo((timer.tick % 24) / 24),
        );
      } catch (_) {
        // The map style may be reloading.
        timer.cancel();
        if (identical(_pulse, timer)) _pulse = null;
      } finally {
        _pulseBusy = false;
      }
    });
  }

  Future<void> renderRadiation(
    MapLibreMapController c,
    List<double> bbox,
  ) async {
    final [west, south, east, north] = bbox;
    if (showRadiation) {
      try {
        final data = currentRadiation == null
            ? null
            : RadiationData.parse(currentRadiation);
        final now = DateTime.now();
        final online = currentRadiationOnline;
        final items = (data?.data['measurements'] as List? ?? []).cast<Map>();
        final visible = items
            .where(
              (p) =>
                  p['latitude'] is num &&
                  p['longitude'] is num &&
                  p['longitude'] >= west &&
                  p['longitude'] <= east &&
                  p['latitude'] >= south &&
                  p['latitude'] <= north,
            )
            .toList();
        var hasHighReading = false;
        final features = visible.map((p) {
          final band = data!.stationBand(p, now, online);
          hasHighReading = hasHighReading || band.verify;
          return {
            'type': 'Feature',
            'geometry': {
              'type': 'Point',
              'coordinates': [p['longitude'], p['latitude']],
            },
            'properties': {
              'stationId': p['stationId'],
              'doseColor': DoseBand.forReading(
                p['value'] as num,
                p['unit'] as String,
              ).hex,
              'archived': band == DoseBand.stale,
              'verify': band.verify,
            },
          };
        }).toList();
        await c.setGeoJsonSource('radiation', {
          'type': 'FeatureCollection',
          'features': features,
        });
        if (!mounted) return;
        _updatePulse(hasHighReading);
        updateMapLegend(bbox, radiationVisible: visible.isNotEmpty);
      } catch (_) {
        _updatePulse(false);
        // A broken PAA payload must never break shelters/events on the map.
        await c.setGeoJsonSource('radiation', empty);
        updateMapLegend(bbox, radiationVisible: false);
      }
    } else {
      await c.setGeoJsonSource('radiation', empty);
      updateMapLegend(bbox, radiationVisible: false);
    }
  }

  Future<void> refresh() async {
    final c = controller;
    if (!widget.active || !ready || c == null || widget.ukraine) return;
    final current = ++ticket;
    setState(() => loading = true);
    unawaited(refreshNationalEvents());
    MapRequest? request;
    try {
      final bounds = await c.getVisibleRegion();
      if (!mounted || current != ticket) return;
      final west = bounds.southwest.longitude.clamp(-180, 180).toDouble(),
          east = bounds.northeast.longitude.clamp(-180, 180).toDouble();
      final south = bounds.southwest.latitude.clamp(-85, 85).toDouble(),
          north = bounds.northeast.latitude.clamp(-85, 85).toDouble();
      if (west >= east || south >= north) {
        throw const FormatException('Obszar poza zakresem');
      }
      final bbox = <double>[west, south, east, north];
      updateMapLegend(bbox);
      if (showGpsInterference) {
        unawaited(refreshGpsInterferenceForBounds([west, south, east, north]));
      }
      await renderRadiation(c, bbox);
      if (!mounted || current != ticket) return;
      final zoom = (c.cameraPosition?.zoom ?? 5).clamp(0, 22).toDouble();
      shelterZoomVisible = mapShowsShelters(zoom);
      updateMapLegend(
        bbox,
        sheltersVisible:
            showShelters &&
            mapShowsShelters(zoom) &&
            viewportHasSheltersInBbox(viewport, bbox),
      );
      if (!showShelters || !mapShowsShelters(zoom)) {
        onlineRetry?.cancel();
        await c.setGeoJsonSource('shelters', empty);
        await syncShelterAnnotations(null, current);
        if (!mounted || current != ticket) return;
        viewport = null;
        renderedRequest = null;
        await syncContextLayers();
        updateMapLegend(bbox, sheltersVisible: false);
        if (!mounted || current != ticket) return;
        setState(() {
          message = showShelters
              ? 'Przybliż mapę do miasta lub okolicy, aby zobaczyć schronienia.'
              : 'Warstwa schronień jest wyłączona.';
        });
        return;
      }
      await syncContextLayers();
      if (!mounted || current != ticket) return;
      request = shelterViewportRequest(
        [west, south, east, north],
        zoom,
        availability,
      );
      // Keep the previous viewport during ordinary pan/zoom so markers do not
      // blink out while the replacement request is in flight. A changed
      // region/filter is a different dataset and must be cleared immediately.
      if (mapDatasetChanged(renderedRequest, request)) {
        viewport = null;
        renderedRequest = null;
        await c.setGeoJsonSource('shelters', empty);
        await syncShelterAnnotations(null, current);
        updateMapLegend(bbox, sheltersVisible: false);
      }
      final result = await provider.fetch(request);
      if (!mounted || current != ticket) return;
      await c.setGeoJsonSource('shelters', result.data);
      await syncShelterAnnotations(result, current);
      if (!mounted || current != ticket) return;
      updateMapLegend(
        bbox,
        sheltersVisible: viewportHasSheltersInBbox(result, bbox),
      );
      onlineRetry?.cancel();
      setState(() {
        viewport = result;
        renderedRequest = request;
        online = true;
        message = ''; // Freshness is shown once, below the map.
      });
    } catch (failure) {
      if (!mounted || current != ticket) return;
      final cached = request == null ? null : provider.cached(request);
      MapViewport? offline;
      MapRequest? fallbackRequest = request;
      if (cached == null && request != null) {
        offline = await provider.offline(request);
        if (offline == null && widget.region != 'PL') {
          final regionalRequest = MapRequest(
            request.bbox,
            request.zoom,
            widget.region,
            request.availability,
          );
          offline = await provider.offline(regionalRequest);
          if (offline != null) fallbackRequest = regionalRequest;
        }
      }
      if (!mounted || current != ticket) return;
      final fallback = cached ?? offline;
      if (fallback != null) {
        await c.setGeoJsonSource('shelters', fallback.data);
        await syncShelterAnnotations(fallback, current);
      } else {
        // The previous viewport is no longer valid for the new camera area.
        await c.setGeoJsonSource('shelters', empty);
        await syncShelterAnnotations(null, current);
      }
      if (!mounted || current != ticket) return;
      final bbox = visibleLegendBbox;
      if (bbox != null) {
        updateMapLegend(
          bbox,
          sheltersVisible: viewportHasSheltersInBbox(fallback, bbox),
        );
      }
      setState(() {
        viewport = fallback;
        renderedRequest = fallback == null ? null : fallbackRequest;
        online = false;
        message = fallback == null
            ? apiFailureMessage(failure)
            : offline != null
            ? 'OFFLINE • lokalny overlay schronień z pakietu z ${stamp(offline.metadata['offlinePackageTimestamp'])}. Podkład bazowy OpenFreeMap nie jest częścią pakietu i może być niedostępny. Brak nowych danych nie oznacza bezpieczeństwa.'
            : 'Pokazano zapisaną kopię viewportu. ${apiFailureMessage(failure)}';
      });
      scheduleOnlineRetry();
    } finally {
      if (mounted && current == ticket) setState(() => loading = false);
    }
  }

  Future<String?> chooseEventCategory({
    required List<SafetyEvent> alerts,
    required List<SafetyEvent> imgw,
  }) {
    if (!mounted) return Future.value(null);
    return showModalBottomSheet<String>(
      context: context,
      builder: (sheetContext) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Co chcesz otworzyć?',
                style: Theme.of(sheetContext).textTheme.titleLarge,
              ),
              const SizedBox(height: 4),
              const Text('W tym miejscu nakładają się różne typy informacji.'),
              const SizedBox(height: 12),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const CircleAvatar(
                  backgroundColor: Color(0xffb3261e),
                  child: Icon(Icons.notifications_active_outlined),
                ),
                title: const Text('Zdarzenia i komunikaty'),
                subtitle: Text(
                  alerts.length == 1 ? '1 pozycja' : '${alerts.length} pozycji',
                ),
                onTap: () => Navigator.of(sheetContext).pop('ALERT'),
              ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const CircleAvatar(
                  backgroundColor: Color(0xff1565c0),
                  child: Icon(Icons.cloud_outlined),
                ),
                title: const Text('Ostrzeżenia IMGW'),
                subtitle: Text(
                  imgw.length == 1 ? '1 pozycja' : '${imgw.length} pozycji',
                ),
                onTap: () => Navigator.of(sheetContext).pop('IMGW'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> showEventChoice(
    List<SafetyEvent> events, {
    required String title,
    required Color color,
  }) async {
    if (!mounted || events.isEmpty) return;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (sheetContext) => SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title, style: Theme.of(sheetContext).textTheme.titleLarge),
              const SizedBox(height: 12),
              for (final event in events)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: Container(
                    width: 14,
                    height: 14,
                    decoration: BoxDecoration(
                      color: color,
                      shape: BoxShape.circle,
                    ),
                  ),
                  title: Text(event.title),
                  subtitle: Text(
                    [
                      safetySourceLabel(event),
                      if (event.data['locationText'] case final String area
                          when area.trim().isNotEmpty &&
                              mapEventTerytCodes(event).isEmpty)
                        area.trim()
                      else if (event.areas.isNotEmpty)
                        event.areas
                            .map((code) => regions[code] ?? code)
                            .join(', '),
                      safetyEventTimeLabel(event),
                    ].join('\n'),
                  ),
                  onTap: () {
                    Navigator.of(sheetContext).pop();
                    widget.openEvent(event);
                  },
                ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> tapped(math.Point<double> point, LatLng location) async {
    final c = controller;
    if (c == null || !ready) return;
    try {
      if (showRadiation) {
        final points = await c.queryRenderedFeatures(point, [
          'radiation-points',
        ], null);
        if (points.isNotEmpty && mounted) {
          final properties = (points.first as Map)['properties'] as Map;
          if (currentRadiation == null) return;
          final data = RadiationData.parse(currentRadiation);
          final p = (data.data['measurements'] as List)
              .cast<Map>()
              .where((m) => m['stationId'] == properties['stationId'])
              .firstOrNull;
          if (p == null) return;
          final now = DateTime.now();
          final band = data.stationBand(p, now, currentRadiationOnline);
          final samples = widget.repository.stationHistory(
            widget.region,
            p,
            now,
          );
          await showModalBottomSheet<void>(
            context: context,
            isScrollControlled: true,
            useSafeArea: true,
            showDragHandle: true,
            builder: (_) =>
                DoseSheet(point: p, band: band, samples: samples, now: now),
          );
          return;
        }
      }
      if (showGpsInterference) {
        final gpsHits = await c.queryRenderedFeatures(point, [
          'gps-interference-fill',
        ], null);
        if (gpsHits.isNotEmpty && mounted) {
          final properties = Map<String, dynamic>.from(
            (gpsHits.first as Map)['properties'] as Map,
          );
          await showModalBottomSheet<void>(
            context: context,
            builder: (context) => SafeArea(
              child: Padding(
                padding: const EdgeInsets.all(20),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Zakłócenia GPS/GNSS',
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                    const SizedBox(height: 8),
                    Text('Poziom: ${properties['level']}'),
                    Text('Obniżona dokładność: ${properties['percentBad']}%'),
                    Text(
                      'Samoloty: ${properties['goodAircraft']} prawidłowych / ${properties['badAircraft']} z obniżoną dokładnością',
                    ),
                    Text('Dzień: ${properties['date']} UTC'),
                    const SizedBox(height: 8),
                    const Text(
                      'To wskaźnik obniżonej dokładności nawigacji raportowanej przez statki powietrzne. Nie potwierdza przyczyny ani celowego zagłuszania.',
                    ),
                    TextButton(
                      onPressed: () =>
                          widget.openLink('https://gpsjam.org/faq'),
                      child: const Text('Źródło i metodologia: GPSJAM'),
                    ),
                  ],
                ),
              ),
            ),
          );
          return;
        }
      }
      final contextHits = await c.queryRenderedFeatures(point, [
        'event-alert-points',
        'event-imgw-points',
        'event-alert-collision-points',
        'event-imgw-collision-points',
        'watched-points',
      ], null);
      if (contextHits.isNotEmpty && mounted) {
        final renderedEventIds = <String>{};
        final hitEventPoints = <String>{};
        String? locationId;
        for (final rawHit in contextHits) {
          if (rawHit is! Map || rawHit['properties'] is! Map) continue;
          final properties = Map<String, dynamic>.from(
            rawHit['properties'] as Map,
          );
          final eventId = properties['eventId']?.toString();
          if (eventId != null && eventId.isNotEmpty) {
            renderedEventIds.add(eventId);
            final pointKey = featurePointKey(rawHit);
            if (pointKey != null) hitEventPoints.add(pointKey);
          }
          locationId ??= properties['locationId']?.toString();
        }

        final now = DateTime.now();
        final hitEventIds = <String>{};
        // Include both color layers at each tapped coordinate and use only
        // current features, which may have changed since MapLibre drew them.
        if (renderedEventIds.isNotEmpty) {
          for (final feature in contextEventFeatures(now)) {
            final eventId = feature['properties']['eventId'] as String;
            if (renderedEventIds.contains(eventId) ||
                hitEventPoints.contains(featurePointKey(feature))) {
              hitEventIds.add(eventId);
            }
          }
        }

        final hitEvents =
            [
              for (final event in contextEvents)
                if (hitEventIds.remove(event.id)) event,
            ]..sort((a, b) {
              final priority = safetyEventPriority(
                a,
                now,
              ).compareTo(safetyEventPriority(b, now));
              return priority != 0
                  ? priority
                  : safetyEventTime(b).compareTo(safetyEventTime(a));
            });
        if (hitEvents.length == 1) {
          widget.openEvent(hitEvents.single);
          return;
        }
        if (hitEvents.length > 1) {
          final alerts = hitEvents
              .where((event) => !mapEventIsImgw(event))
              .toList();
          final imgw = hitEvents.where(mapEventIsImgw).toList();

          if (alerts.isNotEmpty && imgw.isNotEmpty) {
            final category = await chooseEventCategory(
              alerts: alerts,
              imgw: imgw,
            );
            if (!mounted || category == null) return;
            if (category == 'IMGW') {
              await showEventChoice(
                imgw,
                title: 'Ostrzeżenia IMGW',
                color: const Color(0xff1565c0),
              );
            } else {
              await showEventChoice(
                alerts,
                title: 'Zdarzenia i komunikaty',
                color: const Color(0xffb3261e),
              );
            }
            return;
          }

          final onlyImgw = imgw.isNotEmpty;
          await showEventChoice(
            onlyImgw ? imgw : alerts,
            title: onlyImgw ? 'Ostrzeżenia IMGW' : 'Zdarzenia i komunikaty',
            color: onlyImgw ? const Color(0xff1565c0) : const Color(0xffb3261e),
          );
          return;
        }

        if (locationId != null) {
          WatchedLocation? selected;
          for (final item in widget.watchedLocations) {
            if (item.id == locationId) {
              selected = item;
              break;
            }
          }
          if (selected != null) {
            final item = selected;
            await showModalBottomSheet<void>(
              context: context,
              builder: (context) => SafeArea(
                child: Padding(
                  padding: const EdgeInsets.all(20),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        item.label,
                        style: Theme.of(context).textTheme.titleLarge,
                      ),
                      const SizedBox(height: 8),
                      Text(
                        'Promień alertów: ${item.radiusKm.toStringAsFixed(0)} km',
                      ),
                      if (item.regionId != null)
                        Text(
                          'Region: ${regions[item.regionId] ?? item.regionId}',
                        ),
                      const SizedBox(height: 8),
                      const Text(
                        'Obserwowane miejsce jest zapisane lokalnie. Aplikacja nie tworzy historii przemieszczania.',
                      ),
                    ],
                  ),
                ),
              ),
            );
            return;
          }
        }
      }
      return;
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Nie udało się odczytać punktu')),
        );
      }
    }
  }

  Future<void> locateUser() async {
    final c = controller;
    if (c == null || !ready) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Mapa jeszcze się ładuje.')),
        );
      }
      return;
    }
    if (locating) return;
    setState(() => locating = true);
    try {
      if (!await Geolocator.isLocationServiceEnabled()) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text(
                'Lokalizacja w telefonie jest wyłączona. Włącz ją i spróbuj ponownie.',
              ),
            ),
          );
        }
        return;
      }
      var permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied) {
        permission = await Geolocator.requestPermission();
      }
      if (permission == LocationPermission.denied ||
          permission == LocationPermission.deniedForever) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                permission == LocationPermission.deniedForever
                    ? 'Dostęp do lokalizacji jest zablokowany w ustawieniach systemu.'
                    : 'Bez zgody na lokalizację nie można pokazać Twojej pozycji.',
              ),
            ),
          );
        }
        return;
      }
      final position = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.high,
          timeLimit: Duration(seconds: 12),
        ),
      );
      await c.setGeoJsonSource('user-location', {
        'type': 'FeatureCollection',
        'features': [
          {
            'type': 'Feature',
            'geometry': {
              'type': 'Point',
              'coordinates': [position.longitude, position.latitude],
            },
            'properties': const {'kind': 'user-location'},
          },
        ],
      });
      await c.animateCamera(
        CameraUpdate.newLatLngZoom(
          LatLng(position.latitude, position.longitude),
          13,
        ),
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Pokazano bieżącą pozycję. Lokalizacja nie jest zapisywana.',
            ),
          ),
        );
      }
    } on TimeoutException {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Nie udało się ustalić lokalizacji na czas. Spróbuj ponownie.',
            ),
          ),
        );
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Nie udało się pobrać lokalizacji.')),
        );
      }
    } finally {
      if (mounted) setState(() => locating = false);
    }
  }

  void zoom(double delta) {
    final c = controller, position = controller?.cameraPosition;
    if (c != null && position != null) {
      c.animateCamera(
        CameraUpdate.zoomTo((position.zoom + delta).clamp(0, 22).toDouble()),
      );
    }
  }

  Future<void> goHome() async {
    final c = controller;
    if (c == null) return;
    await c.animateCamera(CameraUpdate.newLatLngZoom(homeTarget, homeZoom));
  }

  Future<void> focusWarningMarkers() async {
    final c = controller;
    if (c == null) return;
    final points = contextEventFeatures(DateTime.now()).map((feature) {
      final coordinates = feature['geometry']['coordinates'] as List;
      return LatLng(
        (coordinates[1] as num).toDouble(),
        (coordinates[0] as num).toDouble(),
      );
    }).toList();
    if (points.isEmpty) return;
    var south = points.first.latitude, north = south;
    var west = points.first.longitude, east = west;
    for (final point in points.skip(1)) {
      south = math.min(south, point.latitude);
      north = math.max(north, point.latitude);
      west = math.min(west, point.longitude);
      east = math.max(east, point.longitude);
    }
    if (south == north && west == east) {
      await c.animateCamera(CameraUpdate.newLatLngZoom(points.first, 7));
      return;
    }
    await c.animateCamera(
      CameraUpdate.newLatLngBounds(
        LatLngBounds(
          southwest: LatLng(south, west),
          northeast: LatLng(north, east),
        ),
        left: 50,
        right: 58,
        top: 50,
        bottom: 40,
      ),
    );
  }

  Future<void> focusShelters() async {
    final c = controller;
    if (c == null) return;
    await c.animateCamera(CameraUpdate.zoomTo(shelterDetailZoom + 0.5));
  }

  void setRadiationVisible(bool value) {
    if (!value) _updatePulse(false);
    setState(() {
      showRadiation = value;
      if (!value) legendRadiationVisible = false;
    });
    if (value) {
      unawaited(refreshRadiationSnapshot(force: true));
    } else {
      unawaited(refresh());
    }
  }

  Future<void> setSheltersVisible(bool value) async {
    final current = ++ticket;
    onlineRetry?.cancel();
    setState(() {
      showShelters = value;
      if (!value) {
        loading = false;
        legendSheltersVisible = false;
        viewport = null;
        renderedRequest = null;
      }
    });
    if (!value) await syncShelterAnnotations(null, current);
    if (!mounted || current != ticket) return;
    await refresh();
  }

  Widget layerBar() {
    final scheme = Theme.of(context).colorScheme;
    Widget chip(
      String label,
      Color color,
      bool selected,
      ValueChanged<bool> onSelected,
    ) => FilterChip(
      label: Text(label),
      selected: selected,
      showCheckmark: true,
      selectedColor: color.withValues(alpha: 0.22),
      checkmarkColor: scheme.onSurface,
      padding: const EdgeInsets.symmetric(horizontal: 5),
      labelPadding: const EdgeInsets.symmetric(horizontal: 4),
      side: BorderSide(color: selected ? color : scheme.outlineVariant),
      onSelected: onSelected,
    );
    return Row(
      key: const ValueKey('map-layer-bar'),
      children: [
        Expanded(
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              spacing: 6,
              children: [
                chip('Alerty', const Color(0xffb3261e), showEvents, (value) {
                  setState(() => showEvents = value);
                  unawaited(syncContextLayers());
                }),
                chip('IMGW', const Color(0xff1565c0), showImgw, (value) {
                  setState(() => showImgw = value);
                  unawaited(syncContextLayers());
                }),
                chip(
                  'Schronienia',
                  const Color(0xff2e7d32),
                  showShelters,
                  setSheltersVisible,
                ),
                chip(
                  'PAA',
                  const Color(0xff7563b8),
                  showRadiation,
                  setRadiationVisible,
                ),
              ],
            ),
          ),
        ),
        const SizedBox(width: 8),
        IconButton.outlined(
          tooltip: 'Opcje mapy',
          icon: const Icon(Icons.tune),
          onPressed: showLayers,
        ),
      ],
    );
  }

  Future<void> showLayers() async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (sheetContext) => StatefulBuilder(
        builder: (context, update) => SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  'Opcje mapy',
                  style: Theme.of(context).textTheme.titleLarge,
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Obserwowane miejsca'),
                  value: showWatched,
                  onChanged: (value) {
                    setState(() => showWatched = value);
                    update(() {});
                    unawaited(syncContextLayers());
                  },
                ),
                DropdownButtonFormField<String>(
                  key: ValueKey(availability),
                  initialValue: availability,
                  decoration: const InputDecoration(
                    labelText: 'Punkty schronienia',
                    border: OutlineInputBorder(),
                  ),
                  items: const [
                    DropdownMenuItem(value: 'ALL', child: Text('Wszystkie')),
                    DropdownMenuItem(
                      value: '24H',
                      child: Text('Całodobowe wg źródła'),
                    ),
                    DropdownMenuItem(
                      value: 'ON_REQUEST',
                      child: Text('Na żądanie'),
                    ),
                    DropdownMenuItem(
                      value: 'LIMITED_HOURS',
                      child: Text('Określone godziny'),
                    ),
                    DropdownMenuItem(
                      value: 'UNKNOWN',
                      child: Text('Dostępność nieustalona'),
                    ),
                  ],
                  onChanged: (value) {
                    if (value == null) return;
                    setState(() => availability = value);
                    update(() {});
                    unawaited(refresh());
                  },
                ),
                const Divider(height: 20),
                Text(
                  'Mapy zewnętrzne',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.satellite_alt_outlined),
                  title: const Text('Monitoring GNSS / GPS RTGMS'),
                  subtitle: const Text(
                    'Otwiera zewnętrzną mapę monitoringu GNSS',
                  ),
                  trailing: const Icon(Icons.open_in_new_rounded),
                  onTap: () {
                    Navigator.pop(sheetContext);
                    widget.openLink('https://www.rtgms.pl/map');
                  },
                ),
                const SizedBox(height: 12),
                const Text(
                  'Legenda na mapie aktualizuje się automatycznie i pokazuje tylko te typy danych, które są faktycznie widoczne w bieżącym kadrze.',
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    Widget mapControl(Widget child) => Material(
      color: scheme.surfaceContainerLowest,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(10),
        side: BorderSide(color: scheme.outlineVariant),
      ),
      clipBehavior: Clip.antiAlias,
      child: child,
    );

    final fresh = online && viewport?.freshAt(DateTime.now()) == true;
    final showMapLegend =
        legendAlertsVisible ||
        legendImgwVisible ||
        legendSheltersVisible ||
        legendWatchedVisible ||
        legendRadiationVisible;
    Widget gpsLegend(Color color, String label) => Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 11,
          height: 11,
          decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        ),
        const SizedBox(width: 5),
        Text(label, style: Theme.of(context).textTheme.labelSmall),
      ],
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!widget.ukraine) ...[layerBar(), const SizedBox(height: 8)],
        SizedBox(
          height: (MediaQuery.sizeOf(context).height * 0.62)
              .clamp(430.0, 620.0)
              .toDouble(),
          child: Material(
            color: scheme.surfaceContainerLow,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(14),
              side: BorderSide(color: scheme.outlineVariant),
            ),
            clipBehavior: Clip.antiAlias,
            child: Stack(
              children: [
                MapLibreMap(
                  compassEnabled: false,
                  styleString: onlineStyle,
                  // MapLibre draws later annotation managers above earlier ones.
                  annotationOrder: const [
                    AnnotationType.fill,
                    AnnotationType.line,
                    AnnotationType.circle,
                    AnnotationType.symbol,
                  ],
                  gestureRecognizers: mapGestureRecognizers(),
                  initialCameraPosition: CameraPosition(
                    target: widget.ukraine ? const LatLng(49, 31) : homeTarget,
                    zoom: widget.ukraine ? 5 : homeZoom,
                  ),
                  trackCameraPosition: true,
                  minMaxZoomPreference: const MinMaxZoomPreference(0, 22),
                  onMapCreated: (c) {
                    if (!mounted) return;
                    controller = c;
                    c.onCircleTapped.add((circle) {
                      if (!mounted) return;
                      unawaited(openShelterCircle(circle));
                    });
                    c.onSymbolTapped.add((symbol) {
                      if (!mounted) return;
                      unawaited(openShelterSymbol(symbol));
                    });
                    armStyleFallback(c);
                  },
                  onStyleLoadedCallback: styled,
                  onCameraMove: cameraMove,
                  onCameraIdle: idle,
                  onMapClick: tapped,
                  featureTapsTriggersMapClick: true,
                ),
                Positioned(
                  right: 10,
                  top: 10,
                  child: Column(
                    children: [
                      MapNorthButton(controller: () => controller),
                      const SizedBox(height: 8),
                      mapControl(
                        Column(
                          children: [
                            IconButton(
                              tooltip: 'Przybliż',
                              onPressed: () => zoom(1),
                              icon: const Icon(Icons.add),
                            ),
                            SizedBox(
                              width: 44,
                              child: Divider(color: scheme.outlineVariant),
                            ),
                            IconButton(
                              tooltip: 'Oddal',
                              onPressed: () => zoom(-1),
                              icon: const Icon(Icons.remove),
                            ),
                          ],
                        ),
                      ),
                      if (!widget.ukraine) ...[
                        const SizedBox(height: 8),
                        mapControl(
                          IconButton(
                            tooltip: 'Pokaż moją lokalizację',
                            onPressed: locating ? null : locateUser,
                            icon: locating
                                ? const SizedBox(
                                    width: 18,
                                    height: 18,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                    ),
                                  )
                                : const Icon(Icons.my_location),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                if (!widget.ukraine)
                  Positioned(
                    left: 10,
                    top: 10,
                    child: mapControl(
                      IconButton(
                        tooltip: 'Wróć do wybranej miejscowości',
                        onPressed: goHome,
                        icon: const Icon(Icons.home_outlined),
                      ),
                    ),
                  ),
                if (loading)
                  const Align(
                    alignment: Alignment.topCenter,
                    child: LinearProgressIndicator(),
                  ),
              ],
            ),
          ),
        ),
        if (!widget.ukraine) ...[
          const SizedBox(height: 8),
          if (showMapLegend)
            _MapLegend(
              showAlerts: legendAlertsVisible,
              showImgw: legendImgwVisible,
              showShelters: legendSheltersVisible,
              showWatched: legendWatchedVisible,
              showRadiation: legendRadiationVisible,
            ),
          if ((showEvents || showImgw) &&
              (nationalEventsError != null || newerDirectFeeds.isNotEmpty)) ...[
            if (nationalEventsError != null)
              Text(
                nationalEventsError!,
                style: Theme.of(context).textTheme.bodySmall,
              ),
            if (newerDirectFeeds.isNotEmpty)
              Text(
                'Ostatni odczyt bezpośredni: ${newerDirectFeeds.map((f) => "${f.label} · ${stamp(f.checkedAt.toIso8601String())}").join(", ")}',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            if (nationalEventsError != null && !nationalEventsLoading)
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  onPressed: () => refreshNationalEvents(force: true),
                  icon: const Icon(Icons.refresh),
                  label: const Text('Odśwież ostrzeżenia'),
                ),
              ),
          ],
          if (ready &&
              visibleLegendBbox != null &&
              (showEvents || showImgw) &&
              !legendAlertsVisible &&
              !legendImgwVisible) ...[
            if (hasWarningMarkers ||
                nationalEventsLoading ||
                nationalEventsError == null ||
                newerDirectFeeds.isNotEmpty)
              Text(
                hasWarningMarkers
                    ? 'Znaczniki ostrzeżeń są poza widocznym obszarem.'
                    : nationalEventsLoading
                    ? 'Pobieranie ostrzeżeń dla Polski…'
                    : (currentNationalSnapshot == null &&
                              nationalWarnings == null &&
                              newerDirectFeeds.isEmpty
                          ? 'Brak danych ostrzeżeń dla całej Polski.'
                          : 'Brak znaczników dla włączonych warstw.'),
                style: Theme.of(context).textTheme.bodySmall,
              ),
            if (hasWarningMarkers)
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  onPressed: focusWarningMarkers,
                  icon: const Icon(Icons.warning_amber_rounded),
                  label: const Text('Pokaż ostrzeżenia na mapie'),
                ),
              ),
          ],
          const SizedBox(height: 6),
          if (showEvents)
            Text(
              'Alerty: ${warningLayerStatus(imgw: false, hasMarkers: legendAlertsVisible)}',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          if (showImgw)
            Text(
              'IMGW: ${warningLayerStatus(imgw: true, hasMarkers: legendImgwVisible)}',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          if (showShelters && !shelterZoomVisible)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: focusShelters,
                icon: const Icon(Icons.zoom_in),
                label: const Text('Przybliż do schronień'),
              ),
            )
          else
            Text(
              !showShelters
                  ? 'Schronienia: warstwa wyłączona'
                  : loading && viewport == null
                  ? 'Ładowanie danych schronień…'
                  : viewport == null
                  ? 'Brak danych schronień dla tego obszaru.'
                  : !online
                  ? 'Schronienia: zapisana kopia offline'
                  : fresh
                  ? 'Schronienia: dane źródła aktualne'
                  : 'Schronienia: aktualność danych niepotwierdzona',
              style: Theme.of(context).textTheme.bodySmall,
            ),
        ],
        if (!widget.ukraine) ...[
          const SizedBox(height: 10),
          Card(
            margin: EdgeInsets.zero,
            clipBehavior: Clip.antiAlias,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SwitchListTile.adaptive(
                  secondary: const Icon(Icons.satellite_alt_outlined),
                  title: const Text('Zakłócenia GPS/GNSS'),
                  subtitle: const Text('Dane dobowe GPSJAM'),
                  value: showGpsInterference,
                  onChanged: (value) =>
                      unawaited(setGpsInterferenceVisible(value)),
                ),
                if (showGpsInterference) ...[
                  const Divider(),
                  if (gpsInterferenceLoading) const LinearProgressIndicator(),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(14, 12, 14, 8),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          gpsInterference == null
                              ? gpsInterferenceLoading
                                    ? 'Ładowanie dobowej mapy zakłóceń…'
                                    : 'Brak dobowych danych zakłóceń.'
                              : 'Dane dobowe: ${gpsInterference!.dataDate} UTC',
                          style: Theme.of(context).textTheme.labelLarge,
                        ),
                        const SizedBox(height: 8),
                        Wrap(
                          spacing: 12,
                          runSpacing: 6,
                          children: [
                            gpsLegend(const Color(0xff43a047), 'Niskie 0–2%'),
                            gpsLegend(
                              const Color(0xfffdd835),
                              'Średnie >2–10%',
                            ),
                            gpsLegend(const Color(0xffe53935), 'Wysokie >10%'),
                          ],
                        ),
                        const SizedBox(height: 8),
                        const Text(
                          'Mapa pokazuje obniżoną dokładność nawigacji zgłoszoną przez samoloty w ciągu doby. Przyczyna zakłóceń pozostaje nieustalona.',
                        ),
                        if (gpsInterferenceError != null)
                          Padding(
                            padding: const EdgeInsets.only(top: 6),
                            child: Text(
                              'Warstwa chwilowo niedostępna: $gpsInterferenceError',
                            ),
                          ),
                        Wrap(
                          spacing: 8,
                          children: [
                            TextButton.icon(
                              onPressed: gpsInterferenceLoading
                                  ? null
                                  : () => unawaited(
                                      refreshGpsInterferenceForCurrentViewport(),
                                    ),
                              icon: const Icon(Icons.refresh),
                              label: const Text('Odśwież'),
                            ),
                            TextButton(
                              onPressed: () =>
                                  widget.openLink('https://gpsjam.org/faq'),
                              child: const Text('GPSJAM'),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
        if (!widget.ukraine && showRadiation) ...[
          Text(
            currentRadiation == null
                ? message
                : RadiationData.parse(
                    currentRadiation,
                  ).measurementText(DateTime.now(), currentRadiationOnline),
          ),
          const Text(
            'Komunikaty PAA znajdziesz w zakładce Alerty. Brak punktów na mapie nie pozwala ocenić sytuacji radiacyjnej.',
          ),
          TextButton(
            onPressed: () =>
                widget.openLink('https://monitoring.paa.gov.pl/maps-portal/'),
            child: const Text('Oficjalna mapa PAA'),
          ),
        ],
        if (!widget.ukraine) ...[
          if (fallbackStyle)
            FilledButton.tonalIcon(
              onPressed: retryOnlineStyle,
              icon: const Icon(Icons.map_outlined),
              label: const Text('Ponów podkład mapy'),
            ),
          if (message.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(message),
            ),
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Row(
              children: [
                TextButton.icon(
                  onPressed: () {
                    if (showRadiation) {
                      unawaited(refreshRadiationSnapshot(force: true));
                    } else {
                      unawaited(refresh());
                    }
                  },
                  icon: const Icon(Icons.refresh),
                  label: const Text('Odśwież'),
                ),
              ],
            ),
          ),
        ],
        TextButton(
          onPressed: () => widget.openLink('https://openfreemap.org/'),
          child: const Text(
            'Mapa: OpenFreeMap • OpenMapTiles • © OpenStreetMap',
          ),
        ),
      ],
    );
  }
}
