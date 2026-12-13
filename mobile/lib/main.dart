import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:geocoding/geocoding.dart';
import 'package:geolocator/geolocator.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import 'model.dart';
import 'event_details.dart';
import 'source_status.dart';
import 'security_levels.dart';
import 'shelter_panel.dart';
import 'push_notifications.dart';
import 'offline_packages.dart';
import 'offline_repository.dart';
import 'offline_data_screen.dart';
import 'build_config.dart';
import 'privacy_screen.dart';
import 'app_version.dart';
import 'screens/dashboard_screen.dart';
import 'screens/alerts_screen.dart';
import 'screens/energy_screen.dart';
import 'screens/map_screen.dart';
import 'screens/more_screen.dart';
import 'ui/app_chrome.dart';
import 'ui/app_theme.dart';
import 'ui/brand_splash.dart';
import 'ui/first_launch_onboarding.dart';

String? localityRegionSeed(String currentRegion) =>
    currentRegion == 'PL' ? null : currentRegion;

typedef _ResolvedLocality = ({
  String label,
  double latitude,
  double longitude,
  String regionId,
});

Future<void> main() async {
  validateBuildConfiguration();
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const BootstrapApp());
}

class _BootstrapResult {
  final DataRepository repository;
  final PushManager pushManager;

  const _BootstrapResult(this.repository, this.pushManager);
}

class BootstrapApp extends StatefulWidget {
  const BootstrapApp({super.key});

  @override
  State<BootstrapApp> createState() => _BootstrapAppState();
}

class _BootstrapAppState extends State<BootstrapApp> {
  late Future<_BootstrapResult> _bootstrap = _initialize();
  bool _ready = false;

  Future<_BootstrapResult> _initialize() async {
    final repository = DataRepository(await SharedPreferences.getInstance());
    final pushAdapter = await safePushPlatformAdapter(
      FirebasePushPlatformAdapter.fromBuildConfiguration,
    );
    return _BootstrapResult(repository, PushManager(repository, pushAdapter));
  }

  void _markReady() {
    if (mounted && !_ready) setState(() => _ready = true);
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<_BootstrapResult>(
    future: _bootstrap,
    builder: (context, snapshot) {
      Widget? app;
      if (snapshot.hasData) {
        final result = snapshot.requireData;
        app = SafetyApp(
          repository: result.repository,
          pushManager: result.pushManager,
          firstLaunchOnboarding: true,
          onLaunchReady: _markReady,
        );
      } else if (snapshot.hasError) {
        app = MaterialApp(
          debugShowCheckedModeBanner: false,
          home: Scaffold(
            body: Center(
              child: FilledButton(
                onPressed: () => setState(() {
                  _ready = false;
                  _bootstrap = _initialize();
                }),
                child: const Text('Spróbuj ponownie uruchomić aplikację'),
              ),
            ),
          ),
        );
      }

      return BrandStartupCover(
        key: ObjectKey(_bootstrap),
        ready: _ready || snapshot.hasError,
        child: app,
      );
    },
  );
}

class SafetyApp extends StatefulWidget {
  final DataRepository repository;
  final PushManager? pushManager;
  final bool firstLaunchOnboarding;
  final VoidCallback? onLaunchReady;

  const SafetyApp({
    super.key,
    required this.repository,
    this.pushManager,
    this.firstLaunchOnboarding = false,
    this.onLaunchReady,
  });

  @override
  State<SafetyApp> createState() => _SafetyAppState();
}

class _SafetyAppState extends State<SafetyApp> {
  static const _firstLaunchLocationKey = 'first_launch_location_prompted_v2';
  static const _firstLaunchPushKey = 'first_launch_push_prompted_v2';
  static const _firstLaunchOnboardingKey =
      'first_launch_permission_onboarding_completed_v1';

  late bool _showFirstLaunchOnboarding;

  @override
  void initState() {
    super.initState();
    final prefs = widget.repository.prefs;
    final completed = prefs.getBool(_firstLaunchOnboardingKey) ?? false;
    final legacyHandled =
        (prefs.getBool(_firstLaunchLocationKey) ?? false) &&
        (prefs.getBool(_firstLaunchPushKey) ?? false);

    _showFirstLaunchOnboarding =
        widget.firstLaunchOnboarding && !completed && !legacyHandled;

    if (_showFirstLaunchOnboarding && widget.onLaunchReady != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) widget.onLaunchReady?.call();
      });
    }

    if (legacyHandled && !completed) {
      unawaited(prefs.setBool(_firstLaunchOnboardingKey, true));
    }
  }

  String? _regionFromPlacemark(Placemark placemark) {
    String normalize(String value) => value
        .toLowerCase()
        .replaceAll('województwo', '')
        .replaceAll('woj.', '')
        .replaceAll(RegExp(r'[^a-ząćęłńóśźż]'), '');
    final area = normalize(placemark.administrativeArea ?? '');
    if (area.isEmpty) return null;
    for (final entry in regions.entries.where((entry) => entry.key != 'PL')) {
      if (normalize(entry.value) == area) return entry.key;
    }
    return null;
  }

  Future<void> _requestOnboardingLocation() async {
    final prefs = widget.repository.prefs;
    try {
      var permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied) {
        permission = await Geolocator.requestPermission();
      }

      if (permission == LocationPermission.denied ||
          permission == LocationPermission.deniedForever) {
        return;
      }

      if (!await Geolocator.isLocationServiceEnabled()) return;

      final position = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.medium,
          timeLimit: Duration(seconds: 12),
        ),
      );
      final marks = await Geocoding().placemarkFromCoordinates(
        position.latitude,
        position.longitude,
        locale: const Locale('pl', 'PL'),
      );
      if (marks.isEmpty) return;

      final mark = marks.first;
      final regionId = _regionFromPlacemark(mark);
      if (regionId == null) return;

      final locality = (mark.locality ?? '').trim();
      final county = (mark.subAdministrativeArea ?? '').trim();
      final parts = <String>[
        if (locality.isNotEmpty) locality,
        if (county.isNotEmpty && county != locality) county,
      ];
      if (parts.isEmpty) return;

      final label = parts.toSet().join(', ');
      await widget.repository.setPrimaryLocation(
        label: label.length > 80 ? label.substring(0, 80) : label,
        latitude: position.latitude,
        longitude: position.longitude,
        regionId: regionId,
      );
      if (widget.pushManager != null) {
        unawaited(widget.pushManager!.syncCurrentPreferences());
      }
    } catch (_) {
      // The explicit first-run action must never block the rest of onboarding.
      // Location can still be configured manually from the dashboard later.
    } finally {
      await prefs.setBool(_firstLaunchLocationKey, true);
    }
  }

  Future<void> _requestOnboardingNotifications() async {
    final prefs = widget.repository.prefs;
    try {
      final pushManager = widget.pushManager;
      if (pushManager == null) return;
      await pushManager.initializeWithoutPrompt();
      await pushManager.enable();
    } catch (_) {
      // A Firebase/backend failure does not trap the user on first launch.
      // The settings screen remains available for a later retry.
    } finally {
      await prefs.setBool(_firstLaunchPushKey, true);
    }
  }

  Future<void> _finishFirstLaunchOnboarding() async {
    await widget.repository.prefs.setBool(_firstLaunchOnboardingKey, true);
    if (!mounted) return;
    setState(() => _showFirstLaunchOnboarding = false);
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Bezpieczna Polska',
    debugShowCheckedModeBanner: false,
    theme: buildSafetyTheme(Brightness.light),
    darkTheme: buildSafetyTheme(Brightness.dark),
    themeMode: widget.repository.dark ? ThemeMode.dark : ThemeMode.light,
    home: _showFirstLaunchOnboarding
        ? FirstLaunchPermissionOnboarding(
            notificationsAvailable:
                widget.pushManager?.adapter?.supported ?? false,
            onRequestLocation: _requestOnboardingLocation,
            onRequestNotifications: _requestOnboardingNotifications,
            onComplete: _finishFirstLaunchOnboarding,
          )
        : Home(
            repository: widget.repository,
            pushManager: widget.pushManager,
            onTheme: () => setState(() {}),
            onLaunchReady: widget.onLaunchReady,
          ),
  );
}

class Home extends StatefulWidget {
  final DataRepository repository;
  final PushManager? pushManager;
  final VoidCallback onTheme;
  final VoidCallback? onLaunchReady;
  const Home({
    super.key,
    required this.repository,
    this.pushManager,
    required this.onTheme,
    this.onLaunchReady,
  });
  @override
  State<Home> createState() => _HomeState();
}

class _HomeState extends State<Home> with WidgetsBindingObserver {
  int page = 0, generation = 0;
  int _alertsViewRevision = 0;
  bool _openAlertsNationwide = false;
  final Set<int> visitedPages = <int>{0};
  bool online = false, loading = false, backgroundSync = false;
  late String region;
  String? localityLabel;
  Snapshot? snapshot, nationalSnapshot;
  bool nationalOnline = false, nationalLoading = false;
  String? nationalError;
  AroundResult? localityAround;
  OfflineRegionPackage? offlinePackageData;
  String? error;
  static const _pendingPushEventKey = 'pending_push_event_v1';
  Timer? timer, refreshTimer;
  StreamSubscription<PushOpenRequest>? pushOpenSubscription;
  bool openingPushEvent = false;
  Map<String, int> seen = {};
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (widget.pushManager != null) {
      unawaited(widget.pushManager!.initializeWithoutPrompt());
      pushOpenSubscription = widget.pushManager!.adapter?.openRequests.listen((
        request,
      ) {
        if (mounted) unawaited(_openPushEvent(request.eventId));
      });
    }
    region = widget.repository.region;
    localityLabel = widget.repository.primaryLocationLabel;
    snapshot = widget.repository.cached(region);
    nationalSnapshot = widget.repository.cached('PL');
    unawaited(loadOffline());
    loadSeen();
    timer = Timer.periodic(const Duration(seconds: 30), (_) {
      if (mounted) setState(() {});
    });
    if (widget.repository.api.isNotEmpty) unawaited(startupSync());
    refreshTimer = Timer.periodic(const Duration(minutes: 1), (_) {
      if (mounted &&
          !loading &&
          widget.repository.api.isNotEmpty &&
          WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) {
        unawaited(_refreshVisibleData());
      }
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (snapshot != null || widget.repository.api.isEmpty) {
        widget.onLaunchReady?.call();
      }
      unawaited(_consumeInitialPushOpen());
    });
  }

  String get _seenKey => 'seen:${widget.repository.api}';

  Map<String, int> _readSeen(String key) {
    try {
      return Map<String, int>.from(
        jsonDecode(widget.repository.prefs.getString(key) ?? '{}') as Map,
      );
    } catch (_) {
      return {};
    }
  }

  void loadSeen() {
    seen = {..._readSeen('$_seenKey:$region'), ..._readSeen(_seenKey)};
  }

  Future<void> _saveSeen() async {
    try {
      await widget.repository.prefs.setString(_seenKey, jsonEncode(seen));
    } catch (_) {
      debugPrint('Nie udało się zapisać przeczytanych alertów.');
    }
  }

  @override
  void dispose() {
    timer?.cancel();
    refreshTimer?.cancel();
    unawaited(pushOpenSubscription?.cancel());
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed &&
        widget.repository.api.isNotEmpty) {
      unawaited(_refreshVisibleData());
    } else if (state == AppLifecycleState.resumed) {
      unawaited(_retryPendingPushOpen());
    }
  }

  Future<void> loadOffline() async {
    final target = region;
    final package = await widget.repository.offlinePackage(target);
    if (!mounted || target != region) return;
    Snapshot? fallback;
    if (!online && package != null) {
      final saved = package.snapshot;
      final current = snapshot;
      if (current == null ||
          DateTime.parse(
            saved['serverTime'] as String,
          ).isAfter(DateTime.parse(current.data['serverTime'] as String))) {
        try {
          fallback = Snapshot.parse(jsonEncode(saved));
        } catch (_) {
          // A package can pass integrity checks but lack a usable snapshot.
        }
      }
    }
    setState(() {
      offlinePackageData = package;
      snapshot = fallback ?? snapshot;
    });
    if (snapshot != null) widget.onLaunchReady?.call();
  }

  Future<void> refresh() async {
    final ticket = ++generation, target = region;
    setState(() {
      loading = true;
      error = null;
    });
    final nearby = refreshPrimaryLocation(target).then((result) {
      if (mounted && ticket == generation) {
        setState(() => localityAround = result);
      }
    });
    try {
      final s = await widget.repository.refresh(target);
      if (mounted && ticket == generation) {
        setState(() {
          snapshot = s;
          online = true;
        });
        widget.onLaunchReady?.call();
        unawaited(_retryPendingPushOpen());
      }
    } catch (failure) {
      if (mounted && ticket == generation) {
        setState(() {
          online = false;
          error = apiFailureMessage(
            failure is FormatException
                ? const ApiFailure(ApiFailureKind.invalidResponse)
                : failure,
          );
        });
        await loadOffline();
        if (mounted && ticket == generation) widget.onLaunchReady?.call();
      }
    } finally {
      await nearby;
      if (mounted && ticket == generation) setState(() => loading = false);
    }
  }

  Future<void> _refreshVisibleData() async {
    await Future.wait([
      refresh(),
      if (page == 2 && region != 'PL') _refreshNationalAlerts(),
    ]);
  }

  Future<void> _refreshNationalAlerts() async {
    final repository = widget.repository;
    if (nationalLoading || repository.api.isEmpty) return;
    final dataGeneration = repository.dataGeneration;
    bool sameBackend() =>
        mounted && dataGeneration == repository.dataGeneration;

    setState(() {
      nationalLoading = true;
      nationalError = null;
    });
    try {
      final result = await repository.refresh('PL');
      if (sameBackend()) {
        setState(() {
          nationalSnapshot = result;
          nationalOnline = true;
        });
      }
    } catch (failure) {
      if (sameBackend()) {
        setState(() {
          nationalOnline = false;
          nationalError = apiFailureMessage(
            failure is FormatException
                ? const ApiFailure(ApiFailureKind.invalidResponse)
                : failure,
          );
        });
      }
    } finally {
      if (sameBackend()) setState(() => nationalLoading = false);
    }
  }

  Future<void> startupSync() async {
    final repository = widget.repository;
    final api = repository.api, dataGeneration = repository.dataGeneration;
    if (backgroundSync || api.isEmpty) return;
    final target = region;
    setState(() => backgroundSync = true);
    final cachedNational = repository.cached('PL');
    if (cachedNational?.freshAt(DateTime.now()) != true) {
      unawaited(repository.officialMapWarnings.refresh());
    }

    bool sameConfiguration() =>
        mounted &&
        target == region &&
        dataGeneration == repository.dataGeneration;

    Future<void> ignoreFailure(Future<dynamic> Function() action) async {
      try {
        await action();
      } catch (_) {
        // The main snapshot error is already surfaced by refresh().
        // Secondary caches keep their previous LAST KNOWN GOOD copy.
      }
    }

    try {
      await Future.wait([
        refresh(),
        if (target != 'PL') _refreshNationalAlerts(),
        ignoreFailure(repository.refreshNeptun),
      ]);
      if (!sameConfiguration()) return;

      final existingPackage = await repository.offlinePackage(target);
      final shouldRefreshOffline =
          existingPackage == null ||
          DateTime.now().toUtc().difference(existingPackage.createdAt) >
              const Duration(hours: 6);

      if (sameConfiguration() && shouldRefreshOffline) {
        await ignoreFailure(() => repository.downloadOfflinePackage(target));
      }
      if (sameConfiguration()) await loadOffline();
    } finally {
      if (mounted) {
        setState(() => backgroundSync = false);
        if ((target != region || api != repository.api) &&
            repository.api.isNotEmpty) {
          unawaited(startupSync());
        }
      }
    }
  }

  Future<AroundResult?> refreshPrimaryLocation(String target) async {
    final latitude = widget.repository.primaryLocationLatitude;
    final longitude = widget.repository.primaryLocationLongitude;
    if (latitude == null ||
        longitude == null ||
        widget.repository.primaryLocationLabel == null) {
      return null;
    }

    AroundResult? result;
    try {
      result = await widget.repository.around(
        latitude,
        longitude,
        radiusKm: 20,
        regionId: target,
      );
    } catch (_) {
      try {
        result = await widget.repository.offlineAround(
          latitude,
          longitude,
          radiusKm: 20,
          regionId: target,
        );
      } catch (_) {
        return null;
      }
    }
    return result;
  }

  String? regionFromPlacemark(Placemark placemark) {
    String normalize(String value) => value
        .toLowerCase()
        .replaceAll('województwo', '')
        .replaceAll('woj.', '')
        .replaceAll(RegExp(r'[^a-ząćęłńóśźż]'), '');
    final area = normalize(placemark.administrativeArea ?? '');
    if (area.isEmpty) return null;
    for (final entry in regions.entries.where((e) => e.key != 'PL')) {
      if (normalize(entry.value) == area) return entry.key;
    }
    return null;
  }

  Future<_ResolvedLocality?> _localityFromGps() async {
    try {
      if (!await Geolocator.isLocationServiceEnabled()) return null;

      var permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied) {
        permission = await Geolocator.requestPermission();
      }
      if (permission == LocationPermission.denied ||
          permission == LocationPermission.deniedForever) {
        return null;
      }

      final position = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.medium,
          timeLimit: Duration(seconds: 12),
        ),
      );
      final marks = await Geocoding().placemarkFromCoordinates(
        position.latitude,
        position.longitude,
        locale: const Locale('pl', 'PL'),
      );
      if (marks.isEmpty) return null;

      final mark = marks.first;
      final regionId = regionFromPlacemark(mark);
      if (regionId == null) return null;

      final locality = (mark.locality ?? '').trim();
      final county = (mark.subAdministrativeArea ?? '').trim();
      final labelParts = <String>[
        if (locality.isNotEmpty) locality,
        if (county.isNotEmpty && county != locality) county,
      ];
      if (labelParts.isEmpty) return null;

      final label = labelParts.toSet().join(', ');
      return (
        label: label.length > 80 ? label.substring(0, 80) : label,
        latitude: position.latitude,
        longitude: position.longitude,
        regionId: regionId,
      );
    } catch (_) {
      return null;
    }
  }

  Future<void> _applyPrimaryLocation({
    required String label,
    required double latitude,
    required double longitude,
    required String regionId,
  }) async {
    ++generation;
    await widget.repository.setPrimaryLocation(
      label: label,
      latitude: latitude,
      longitude: longitude,
      regionId: regionId,
    );
    if (!mounted) return;
    setState(() {
      region = regionId;
      localityLabel = label;
      localityAround = null;
      snapshot = widget.repository.cached(regionId);
      offlinePackageData = null;
      online = false;
      loading = false;
      error = null;
      loadSeen();
    });
    await loadOffline();
    if (widget.pushManager != null) {
      unawaited(widget.pushManager!.syncCurrentPreferences());
    }
    if (widget.repository.api.isNotEmpty) unawaited(startupSync());
  }

  Future<void> chooseLocality() async {
    final gps = await _localityFromGps();
    if (!mounted) return;
    if (gps != null) {
      await _applyPrimaryLocation(
        label: gps.label,
        latitude: gps.latitude,
        longitude: gps.longitude,
        regionId: gps.regionId,
      );
      return;
    }

    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text(
          'Nie udało się ustalić lokalizacji z GPS. Ustaw miejscowość ręcznie.',
        ),
      ),
    );
    await chooseLocalityManually();
  }

  Future<void> chooseLocalityManually() async {
    var queryText = '';
    String? foundLabel;
    double? foundLatitude, foundLongitude;
    String? selectedRegion = localityRegionSeed(region);
    var searching = false;
    String? validation;

    final saved = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, update) => AlertDialog(
          title: const Text('Wybierz swoją okolicę'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text(
                  'Wpisz miasto lub wieś. Współrzędne są ustalane automatycznie i nie są pokazywane w interfejsie.',
                ),
                const SizedBox(height: 12),
                TextField(
                  autofocus: true,
                  onChanged: (value) => queryText = value,
                  textInputAction: TextInputAction.search,
                  decoration: const InputDecoration(
                    labelText: 'Miasto lub wieś',
                    hintText: 'np. Bydgoszcz albo Osielsko',
                    prefixIcon: Icon(Icons.search),
                    border: OutlineInputBorder(),
                  ),
                  onSubmitted: (_) {},
                ),
                const SizedBox(height: 10),
                FilledButton.tonalIcon(
                  onPressed: searching
                      ? null
                      : () async {
                          final query = queryText.trim();
                          if (query.length < 2) {
                            update(
                              () => validation = 'Wpisz nazwę miejscowości.',
                            );
                            return;
                          }
                          update(() {
                            searching = true;
                            validation = null;
                          });
                          try {
                            final geocoder = Geocoding();
                            final locations = await geocoder
                                .locationFromAddress(
                                  '$query, Polska',
                                  locale: const Locale('pl', 'PL'),
                                );
                            if (locations.isEmpty) {
                              throw const FormatException();
                            }
                            final point = locations.first;
                            var label = query;
                            try {
                              final marks = await geocoder
                                  .placemarkFromCoordinates(
                                    point.latitude,
                                    point.longitude,
                                    locale: const Locale('pl', 'PL'),
                                  );
                              if (marks.isNotEmpty) {
                                final mark = marks.first;
                                final parts = <String>[
                                  if ((mark.locality ?? '').trim().isNotEmpty)
                                    mark.locality!.trim(),
                                  if ((mark.subAdministrativeArea ?? '')
                                          .trim()
                                          .isNotEmpty &&
                                      mark.subAdministrativeArea!.trim() !=
                                          mark.locality?.trim())
                                    mark.subAdministrativeArea!.trim(),
                                ];
                                if (parts.isNotEmpty) {
                                  label = parts.toSet().join(', ');
                                }
                                selectedRegion =
                                    regionFromPlacemark(mark) ?? selectedRegion;
                              }
                            } catch (_) {}
                            update(() {
                              foundLabel = label.length > 80
                                  ? label.substring(0, 80)
                                  : label;
                              foundLatitude = point.latitude;
                              foundLongitude = point.longitude;
                              searching = false;
                            });
                          } catch (_) {
                            update(() {
                              searching = false;
                              validation =
                                  'Nie znaleziono miejscowości. Dopisz powiat lub województwo.';
                            });
                          }
                        },
                  icon: searching
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.travel_explore),
                  label: const Text('Znajdź'),
                ),
                if (foundLabel != null) ...[
                  const SizedBox(height: 12),
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.location_on_outlined),
                    title: Text(foundLabel!),
                    subtitle: Text(
                      selectedRegion == null
                          ? 'Wybierz województwo'
                          : regions[selectedRegion] ?? selectedRegion!,
                    ),
                  ),
                ],
                const SizedBox(height: 8),
                DropdownButtonFormField<String>(
                  key: ValueKey(selectedRegion),
                  initialValue: selectedRegion,
                  decoration: const InputDecoration(
                    labelText: 'Województwo',
                    border: OutlineInputBorder(),
                  ),
                  items: regions.entries
                      .where((e) => e.key != 'PL')
                      .map(
                        (e) => DropdownMenuItem(
                          value: e.key,
                          child: Text(e.value),
                        ),
                      )
                      .toList(),
                  onChanged: (value) {
                    if (value != null) {
                      update(() => selectedRegion = value);
                    }
                  },
                ),
                if (validation != null) ...[
                  const SizedBox(height: 8),
                  Text(validation!),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('Anuluj'),
            ),
            FilledButton(
              onPressed:
                  foundLabel == null ||
                      foundLatitude == null ||
                      foundLongitude == null ||
                      selectedRegion == null
                  ? null
                  : () => Navigator.pop(dialogContext, true),
              child: const Text('Ustaw lokalizację'),
            ),
          ],
        ),
      ),
    );

    if (saved == true &&
        foundLabel != null &&
        foundLatitude != null &&
        foundLongitude != null &&
        selectedRegion != null) {
      await _applyPrimaryLocation(
        label: foundLabel!,
        latitude: foundLatitude!,
        longitude: foundLongitude!,
        regionId: selectedRegion!,
      );
    }
  }

  List<SafetyEvent> get events => snapshot?.alertEvents ?? [];

  ({double latitude, double longitude})? get _localityCoordinates => switch ((
    widget.repository.primaryLocationLatitude,
    widget.repository.primaryLocationLongitude,
  )) {
    (final double latitude, final double longitude) => (
      latitude: latitude,
      longitude: longitude,
    ),
    _ => null,
  };

  Widget _buildAlerts() {
    final usingLocalSnapshot = region == 'PL';
    final nationwide = usingLocalSnapshot ? snapshot : nationalSnapshot;
    final displayed = nationwide ?? snapshot;
    final alertsOnline = usingLocalSnapshot ? online : nationalOnline;
    return AlertsScreen(
      key: ValueKey(_alertsViewRevision),
      events: displayed?.alertEvents ?? const [],
      initialRegion: _openAlertsNationwide
          ? 'PL'
          : widget.repository.alertsRegion,
      onRegionSelected: widget.repository.setAlertsRegion,
      scopeLabel: nationwide == null ? regions[displayed?.region] : null,
      checking:
          (usingLocalSnapshot ? loading : nationalLoading) &&
          nationwide == null,
      current:
          alertsOnline &&
          dashboardSourcesFresh(nationwide, 'PL', DateTime.now()),
      hasPartialData: alertsOnline && nationwide != null,
      hasSavedData: nationwide != null
          ? !alertsOnline
          : !online && displayed != null,
      historyLimited: displayed?.data['historyLimited'] == true,
      error: usingLocalSnapshot ? error : nationalError,
      onOpenEvent: details,
      onRefresh: usingLocalSnapshot ? refresh : _refreshNationalAlerts,
      readRevisions: seen,
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: SafetyAppBar(page: page, onSettings: settings),
    body: SafeArea(
      child: IndexedStack(
        index: page,
        children: [
          DashboardScreen(
            snapshot: snapshot,
            events: events,
            localityAround: localityAround,
            offlinePackage: offlinePackageData,
            online: online,
            loading: loading,
            backgroundSync: backgroundSync,
            region: region,
            localityLabel: localityLabel,
            localityCoordinates: _localityCoordinates,
            error: error,
            onRefresh: startupSync,
            onChooseLocality: chooseLocality,
            onOpenMap: () => _selectPage(1),
            onOpenShelters: _openShelters,
            onOpenSources: openSources,
            onOpenAlerts: () => _selectPage(2),
            onOpenNationalAlerts: () => _selectPage(2, nationwide: true),
            onOpenSecurityLevels: openSecurityLevels,
            onOpenEvent: details,
            readRevisions: seen,
          ),
          visitedPages.contains(1)
              ? SafetyMapScreen(
                  repository: widget.repository,
                  active: page == 1,
                  snapshot: snapshot,
                  nationalSnapshot: nationalSnapshot,
                  events: events,
                  online: online,
                  region: region,
                  onOpenEvent: details,
                  openLink: openLink,
                )
              : const SizedBox.shrink(),
          visitedPages.contains(2) ? _buildAlerts() : const SizedBox.shrink(),
          visitedPages.contains(3)
              ? EnergyScreen(
                  client: widget.repository.client,
                  active: page == 3,
                  openLink: openLink,
                )
              : const SizedBox.shrink(),
          visitedPages.contains(4)
              ? MoreScreen(
                  repository: widget.repository,
                  snapshot: snapshot,
                  online: online,
                  onOpenShelters: _openShelters,
                  openLink: openLink,
                  call112: call112,
                  pushManager: widget.pushManager,
                  onWatchedLocationsChanged:
                      widget.pushManager?.syncCurrentPreferences,
                )
              : const SizedBox.shrink(),
        ],
      ),
    ),
    bottomNavigationBar: SafetyTabBar(
      selectedIndex: page,
      onDestinationSelected: _selectPage,
    ),
  );

  void _selectPage(int index, {bool nationwide = false}) {
    final resetAlertsView = index == 2 && (nationwide || _openAlertsNationwide);
    if (index == page && visitedPages.contains(index) && !resetAlertsView) {
      return;
    }
    setState(() {
      if (resetAlertsView) {
        _openAlertsNationwide = nationwide;
        _alertsViewRevision++;
      }
      visitedPages.add(index);
      page = index;
    });
    if (index == 2 &&
        region != 'PL' &&
        (!nationalOnline ||
            nationalSnapshot?.freshAt(DateTime.now()) != true)) {
      unawaited(_refreshNationalAlerts());
    }
  }

  Future<void> call112() async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Otworzyć telefon z numerem 112?'),
        content: const Text('Połączenie wykonasz w aplikacji telefonu.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: const Text('Anuluj'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(c, true),
            child: const Text('Otwórz telefon'),
          ),
        ],
      ),
    );
    if (yes == true) {
      try {
        final ok = await launchUrl(Uri(scheme: 'tel', path: '112'));
        if (!ok) throw StateError('Dialer');
      } catch (_) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Otwórz telefon i wybierz 112.')),
          );
        }
      }
    }
  }

  Future<void> openLink(String url) async {
    final u = Uri.tryParse(url);
    if (u == null || u.scheme != 'https' || u.userInfo.isNotEmpty) return;
    try {
      if (!await launchUrl(u, mode: LaunchMode.externalApplication)) {
        throw StateError('Browser');
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Nie udało się otworzyć przeglądarki.')),
        );
      }
    }
  }

  void _openShelters() {
    final repository = widget.repository;
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => Scaffold(
          appBar: AppBar(title: const Text('Schronienia')),
          body: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              ShelterPanel(
                key: ValueKey(
                  '${repository.api}:$region:${repository.dataGeneration}',
                ),
                repository: repository,
                region: region,
                initial: snapshot?.shelters,
                online: online,
                openLink: openLink,
              ),
            ],
          ),
        ),
      ),
    );
  }

  void openSecurityLevels() {
    Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (_) => SecurityLevelsScreen(
          snapshot: snapshot,
          online: online,
          openSource: (url) => unawaited(openLink(url)),
        ),
      ),
    );
  }

  void openSources() {
    final raw = snapshot?.data['sources'];
    final sources = raw is List
        ? raw.whereType<Map>().map((s) => Map<String, dynamic>.from(s)).toList()
        : <Map<String, dynamic>>[];
    Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (_) => SourceStatusPage(sources: sources, openLink: openLink),
      ),
    );
  }

  SafetyEvent? _localPushEvent(String eventId) {
    final current = snapshot;
    if (current == null) return null;
    for (final event in current.alertEvents) {
      if (event.id == eventId ||
          event.reports.any((report) => report.id == eventId)) {
        return event;
      }
    }
    for (final event in current.events) {
      if (event.id == eventId) return event;
    }
    return null;
  }

  Future<void> _consumeInitialPushOpen() async {
    final initial = await widget.pushManager?.adapter?.takeInitialOpenRequest();
    if (!mounted) return;
    if (initial != null) {
      await _openPushEvent(initial.eventId);
    } else {
      await _retryPendingPushOpen();
    }
  }

  Future<void> _retryPendingPushOpen() async {
    if (openingPushEvent || !mounted) return;
    final eventId = widget.repository.prefs.getString(_pendingPushEventKey);
    if (eventId == null || eventId.isEmpty) return;
    await _openPushEvent(eventId, announceFailure: false);
  }

  Future<void> _openPushEvent(
    String eventId, {
    bool announceFailure = true,
  }) async {
    if (openingPushEvent || eventId.isEmpty || eventId.length > 150) return;
    openingPushEvent = true;
    await widget.repository.prefs.setString(_pendingPushEventKey, eventId);
    try {
      var event = _localPushEvent(eventId);
      if (event == null && widget.repository.api.isNotEmpty) {
        event = await widget.repository.eventById(eventId);
      }
      if (!mounted) return;
      if (event != null) {
        await widget.repository.prefs.remove(_pendingPushEventKey);
        details(event);
        return;
      }
      _selectPage(2);
      if (announceFailure) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Nie udało się jeszcze pobrać tego alertu. Aplikacja spróbuje ponownie po odzyskaniu połączenia.',
            ),
          ),
        );
      }
    } catch (_) {
      if (!mounted) return;
      _selectPage(2);
      if (announceFailure) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Alert jest zapisany do otwarcia. Spróbujemy ponownie po odzyskaniu internetu.',
            ),
          ),
        );
      }
    } finally {
      openingPushEvent = false;
    }
  }

  void details(SafetyEvent e) {
    final opened = {
      for (final report in e.reports)
        if (report.revision > (seen[report.id] ?? 0))
          report.id: report.revision,
    };
    if (opened.isNotEmpty) {
      setState(() => seen.addAll(opened));
      unawaited(_saveSeen());
    }
    Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (_) => EventDetailsPage(
          event: e,
          repository: widget.repository,
          openLink: openLink,
        ),
      ),
    );
  }

  Future<void> settings() async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (sheet) => StatefulBuilder(
        builder: (sheet, update) => SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    'Ustawienia',
                    style: Theme.of(sheet).textTheme.titleLarge,
                  ),
                  SwitchListTile(
                    title: const Text('Tryb ciemny'),
                    value: widget.repository.dark,
                    onChanged: (v) async {
                      await widget.repository.prefs.setBool('dark', v);
                      widget.onTheme();
                      update(() {});
                    },
                  ),
                  TextButton(
                    onPressed: () async {
                      ++generation;
                      await widget.repository.clearData();
                      if (mounted) {
                        setState(() {
                          snapshot = null;
                          nationalSnapshot = null;
                          nationalOnline = nationalLoading = false;
                          nationalError = null;
                          online = false;
                          loading = false;
                          seen = {};
                        });
                      }
                      if (sheet.mounted) Navigator.pop(sheet);
                    },
                    child: const Text(
                      'Usuń lekki cache (pakiety offline bez zmian)',
                    ),
                  ),
                  ListTile(
                    title: const Text('Dane offline'),
                    subtitle: const Text(
                      'Pobierz, odśwież lub usuń pakiety regionów',
                    ),
                    leading: const Icon(Icons.offline_pin_outlined),
                    onTap: () {
                      Navigator.pop(sheet);
                      Navigator.of(context)
                          .push(
                            MaterialPageRoute<void>(
                              builder: (_) => OfflineDataScreen(
                                repository: widget.repository,
                              ),
                            ),
                          )
                          .then((_) => loadOffline());
                    },
                  ),
                  if (widget.pushManager != null)
                    ListTile(
                      title: const Text('Powiadomienia i test push'),
                      subtitle: Text(
                        widget.pushManager!.state.registered
                            ? 'Kategorie alertów i test na tym urządzeniu'
                            : 'Zgoda systemowa, kategorie i test dostarczenia',
                      ),
                      leading: const Icon(Icons.notifications_outlined),
                      onTap: () {
                        Navigator.pop(sheet);
                        Navigator.of(context).push(
                          MaterialPageRoute<void>(
                            builder: (_) => NotificationSettingsScreen(
                              manager: widget.pushManager!,
                            ),
                          ),
                        );
                      },
                    ),
                  ListTile(
                    title: const Text('Polityka prywatności'),
                    subtitle: const Text('Lokalizacja, powiadomienia i dane'),
                    leading: const Icon(Icons.privacy_tip_outlined),
                    onTap: () {
                      Navigator.pop(sheet);
                      Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) => PrivacyScreen(openLink: openLink),
                        ),
                      );
                    },
                  ),
                  ListTile(
                    title: const Text('Diagnostyka źródeł'),
                    subtitle: const Text(
                      'Stan synchronizacji i szczegóły techniczne',
                    ),
                    leading: const Icon(Icons.hub_outlined),
                    onTap: () {
                      Navigator.pop(sheet);
                      openSources();
                    },
                  ),
                  if (widget.repository.developerSettingsEnabled)
                    ListTile(
                      title: const Text('Developer Settings'),
                      leading: const Icon(Icons.developer_mode),
                      onTap: () {
                        Navigator.pop(sheet);
                        unawaited(developerSettings());
                      },
                    ),
                  Text(
                    '$appVersionLabel • Pakiety offline • Powiadomienia i GPS za zgodą użytkownika',
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> developerSettings() async {
    if (!widget.repository.developerSettingsEnabled) return;
    var apiValue = widget.repository.developerApi;
    String? validation;
    await showDialog<void>(
      context: context,
      builder: (dialog) => StatefulBuilder(
        builder: (dialog, update) => AlertDialog(
          title: const Text('Developer Settings'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Adres z buildu: ${widget.repository.buildApi.isEmpty ? "brak" : widget.repository.buildApi}',
                ),
                const SizedBox(height: 12),
                TextFormField(
                  initialValue: apiValue,
                  onChanged: (value) => apiValue = value,
                  keyboardType: TextInputType.url,
                  autocorrect: false,
                  decoration: InputDecoration(
                    labelText: 'Backend URL (HTTPS)',
                    helperText: 'Puste pole przywraca konfigurację buildu.',
                    errorText: validation,
                    border: const OutlineInputBorder(),
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialog),
              child: const Text('Anuluj'),
            ),
            FilledButton(
              onPressed: () async {
                try {
                  ++generation;
                  await widget.repository.setDeveloperApi(apiValue);
                  if (dialog.mounted) Navigator.pop(dialog);
                  if (mounted) {
                    setState(() {
                      snapshot = widget.repository.cached(region);
                      nationalSnapshot = widget.repository.cached('PL');
                      nationalOnline = nationalLoading = false;
                      nationalError = null;
                      online = false;
                      loading = false;
                      loadSeen();
                    });
                    if (widget.repository.api.isNotEmpty) await startupSync();
                  }
                } catch (_) {
                  update(() => validation = 'Wymagany poprawny adres HTTPS.');
                }
              },
              child: const Text('Zapisz i połącz'),
            ),
          ],
        ),
      ),
    );
  }
}

String sourceStateLabel(String state) => switch (state) {
  'NOT_CONFIGURED' => 'Integracja oczekuje',
  'HEALTHY' => 'Dane aktualne',
  'BROKEN' => 'Błąd synchronizacji',
  'STALE' => 'STALE • dane nieaktualne',
  'DEGRADED' => 'Niepełne dane',
  _ => 'Brak aktualnego połączenia',
};
