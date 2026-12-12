import 'dart:async';

import 'package:flutter/material.dart';
import 'package:geolocator/geolocator.dart';

import 'model.dart';
import 'offline_repository.dart';
import 'shelters.dart';
import 'ui/shelter_access.dart';

class ShelterPanel extends StatefulWidget {
  final DataRepository repository;
  final String region;
  final ShelterPage? initial;
  final bool online;
  final Future<void> Function(String) openLink;
  const ShelterPanel({
    super.key,
    required this.repository,
    required this.region,
    required this.initial,
    required this.online,
    required this.openLink,
  });
  @override
  State<ShelterPanel> createState() => _ShelterPanelState();
}

class _ShelterPanelState extends State<ShelterPanel> {
  final search = TextEditingController();
  ShelterPage? page;
  bool loading = false, connected = false, nearestLoading = false;
  String? message, nearestMessage;
  NearestSheltersResult? nearest;
  Map<String, String?> directions = const {};
  late bool offlineOnly;
  int request = 0;

  String get _regionName => regions[widget.region] ?? widget.region;
  String get _missingPackage =>
      'Brak pakietu offline dla obszaru „$_regionName”. Pobierz go w ustawieniach danych offline.';

  Future<({T value, bool offline})?> _search<T extends Object>(
    Future<T> Function() online,
    Future<T?> Function() offline,
  ) async {
    if (offlineOnly) {
      final result = await offline();
      return result == null ? null : (value: result, offline: true);
    }
    try {
      return (value: await online(), offline: false);
    } catch (_) {
      final result = await offline();
      if (result == null) rethrow;
      return (value: result, offline: true);
    }
  }

  void _setOfflineOnly(bool value) {
    setState(() {
      offlineOnly = value;
      page = value
          ? null
          : widget.initial ?? widget.repository.cachedShelters(widget.region);
      nearest = null;
      nearestMessage = null;
      message = null;
      directions = const {};
      connected = !value && widget.initial != null && widget.online;
    });
    if (value) unawaited(load());
  }

  @override
  void initState() {
    super.initState();
    offlineOnly = widget.repository.api.isEmpty;
    page = widget.online
        ? widget.initial ?? widget.repository.cachedShelters(widget.region)
        : widget.repository.cachedShelters(widget.region) ?? widget.initial;
    search.text = page?.query ?? '';
    connected = widget.initial != null && widget.online;
  }

  @override
  void didUpdateWidget(covariant ShelterPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!offlineOnly &&
        page?.query.isEmpty != false &&
        (page?.offset ?? 0) == 0 &&
        !loading &&
        widget.online &&
        widget.initial?.data['serverTime'] !=
            oldWidget.initial?.data['serverTime'] &&
        widget.initial != null) {
      page = widget.initial;
      connected = widget.online;
    }
    if (!widget.online) {
      connected = false;
    }
  }

  @override
  void dispose() {
    search.dispose();
    super.dispose();
  }

  Future<void> load({int offset = 0}) async {
    final ticket = ++request;
    final query = offset == 0 ? search.text.trim() : page?.query ?? '';
    setState(() {
      loading = true;
      message = null;
    });
    try {
      var versionChanged = false;
      final match = await _search<ShelterPage>(
        () async {
          try {
            return await widget.repository.refreshShelters(
              widget.region,
              query: query,
              offset: offset,
              version: offset == 0 ? null : page?.version,
            );
          } on ShelterVersionChanged {
            versionChanged = true;
            return widget.repository.refreshShelters(
              widget.region,
              query: query,
            );
          }
        },
        () => widget.repository.offlineShelterPage(
          widget.region,
          query: query,
          offset: offset,
          limit: page?.limit ?? 50,
        ),
      );
      if (!mounted || ticket != request) return;
      setState(() {
        page = match?.value;
        connected = match?.offline == false;
        if (match == null) {
          message = _missingPackage;
        } else if (match.offline) {
          message =
              'Pakiet offline · $_regionName · ${stamp(match.value.data['serverTime'])}';
        } else if (versionChanged) {
          message = 'PSP zaktualizowała zbiór. Pokazano pierwszą stronę.';
        }
      });
    } catch (error) {
      if (mounted && ticket == request) {
        setState(() {
          connected = false;
          message = apiFailureMessage(error);
        });
      }
    } finally {
      if (mounted && ticket == request) {
        setState(() => loading = false);
      }
    }
  }

  Future<void> locateNearest() async {
    if (nearestLoading) return;
    setState(() {
      nearestLoading = true;
      nearest = null;
      directions = const {};
      nearestMessage = null;
    });
    try {
      if (!await Geolocator.isLocationServiceEnabled()) {
        if (mounted) {
          setState(
            () => nearestMessage =
                'Włącz lokalizację w telefonie, aby znaleźć najbliższy punkt.',
          );
        }
        return;
      }
      var permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied) {
        permission = await Geolocator.requestPermission();
      }
      if (permission == LocationPermission.denied) {
        if (mounted) {
          setState(
            () => nearestMessage =
                'Bez zgody na lokalizację nie można policzyć odległości. Możesz nadal wyszukiwać po adresie.',
          );
        }
        return;
      }
      if (permission == LocationPermission.deniedForever) {
        if (mounted) {
          setState(
            () => nearestMessage =
                'Dostęp do lokalizacji jest zablokowany w ustawieniach Androida. Możesz nadal wyszukiwać po adresie.',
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
      if (!mounted) return;
      final match = await _search<NearestSheltersResult>(
        () => widget.repository.nearestShelters(
          position.latitude,
          position.longitude,
        ),
        () => widget.repository.offlineNearestShelters(
          position.latitude,
          position.longitude,
          regionId: widget.region,
        ),
      );
      if (!mounted) return;
      if (match == null) {
        setState(() => nearestMessage = _missingPackage);
        return;
      }
      final result = match.value;
      final state = result.health?['healthStatus'] ?? result.health?['state'];
      setState(() {
        nearest = result;
        directions = {
          for (final item in result.items)
            item.point.id: item.distanceMeters <= position.accuracy
                ? null
                : item.directionFrom(position.latitude, position.longitude),
        };
        final details = [
          if (match.offline)
            'Tylko punkty z pakietu „$_regionName” z ${stamp(result.serverTime.toIso8601String())}. Aktualność niepotwierdzona.'
          else if (state != 'HEALTHY')
            'Aktualność wykazu nie jest potwierdzona.',
          if (result.items.isEmpty) 'Brak punktów w dostępnych danych.',
        ].join(' ');
        nearestMessage = details.isEmpty ? null : details;
      });
    } on TimeoutException {
      if (mounted) {
        setState(
          () => nearestMessage =
              'Nie udało się ustalić lokalizacji w wymaganym czasie. Spróbuj ponownie na zewnątrz lub wyszukaj adres ręcznie.',
        );
      }
    } catch (error) {
      if (mounted) {
        setState(() => nearestMessage = apiFailureMessage(error));
      }
    } finally {
      if (mounted) setState(() => nearestLoading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = page, h = page?.health;
    final fresh = connected && (p?.freshAt(DateTime.now()) ?? false);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          'Punkty schronienia PSP',
          style: Theme.of(context).textTheme.titleLarge,
        ),
        const SizedBox(height: 12),
        const Text(
          'Wpis w wykazie nie potwierdza klasy schronu ani możliwości wejścia w tej chwili. Klasy ochrony, pojemności i dostępności dla osób z niepełnosprawnościami nie podano.',
        ),
        const SizedBox(height: 8),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Szukaj tylko w pakiecie offline'),
          subtitle: Text(
            offlineOnly
                ? 'Pakiet „$_regionName”. W tym trybie wyszukiwarka nie wysyła adresu ani pozycji GPS na serwer.'
                : 'Wyszukiwanie wysyła na serwer pozycję GPS lub wpisany adres. Po błędzie spróbujemy użyć kopii z telefonu.',
          ),
          value: offlineOnly,
          onChanged: loading || nearestLoading || widget.repository.api.isEmpty
              ? null
              : _setOfflineOnly,
        ),
        const SizedBox(height: 8),
        FilledButton.tonalIcon(
          onPressed: nearestLoading ? null : locateNearest,
          icon: nearestLoading
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.near_me_outlined),
          label: const Text('Znajdź najbliższe schronienie'),
        ),
        const Text('GPS działa na żądanie. Możesz też wyszukać adres poniżej.'),
        if (nearestMessage != null)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(nearestMessage!),
          ),
        if (nearest != null && nearest!.items.isNotEmpty) ...[
          const SizedBox(height: 8),
          const Text(
            'Odległość i kierunek od pozycji GPS w chwili wyszukiwania. Linia prosta nie uwzględnia dróg ani przeszkód.',
          ),
          for (final item in nearest!.items)
            _ShelterCard(
              point: item.point,
              nearest: item,
              direction: directions[item.point.id],
              openLink: widget.openLink,
            ),
        ],
        const SizedBox(height: 16),
        TextField(
          controller: search,
          maxLength: 120,
          decoration: const InputDecoration(
            labelText: 'Adres lub gmina',
            prefixIcon: Icon(Icons.search),
          ),
          onSubmitted: loading ? null : (_) => load(),
        ),
        FilledButton.icon(
          onPressed: loading ? null : () => load(),
          icon: const Icon(Icons.search),
          label: const Text('Szukaj punktów'),
        ),
        if (loading) const LinearProgressIndicator(),
        if (message != null)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: Text(message!),
          ),
        if (p == null || p.version == null) ...[
          if (!loading && message == null) ...[
            const SizedBox(height: 16),
            const Text('Brak zweryfikowanego pakietu schronienia'),
            const Text('Brak danych nie oznacza braku punktów w okolicy.'),
          ],
        ] else ...[
          const SizedBox(height: 16),
          Text(
            fresh
                ? 'Źródło zsynchronizowane'
                : 'Kopia zapisana — aktualność niepotwierdzona',
          ),
          Text('Ostatnia poprawna synchronizacja: ${stamp(h?["lastSuccess"])}'),
          Text('Dane PSP z: ${h?["dataDate"] ?? "Nie podano"}'),
          Text(
            'Wyniki: ${p.total} • ${regions[widget.region] ?? widget.region}',
          ),
          if (p.query.isNotEmpty) Text('Wyszukiwanie: ${p.query}'),
          if (p.items.isEmpty)
            const Text('Brak wyników dla wybranego zapytania.'),
          for (final point in p.items)
            _ShelterCard(point: point, openLink: widget.openLink),
          if (p.items.isNotEmpty)
            Text(
              'Pozycje ${p.offset + 1}–${p.offset + p.items.length} z ${p.total}',
            ),
          Wrap(
            spacing: 12,
            children: [
              if (p.offset > 0)
                OutlinedButton(
                  onPressed: loading
                      ? null
                      : () => load(
                          offset: (p.offset - p.limit).clamp(0, p.total),
                        ),
                  child: const Text('Poprzednie'),
                ),
              if (p.hasMore)
                OutlinedButton(
                  onPressed: loading
                      ? null
                      : () => load(offset: p.offset + p.limit),
                  child: const Text('Następne'),
                ),
            ],
          ),
        ],
        const SizedBox(height: 16),
        const Text(
          'Po pobraniu pakietu regionu możesz bez internetu przeszukiwać lokalny katalog i znaleźć najbliższe zapisane punkty. Aplikacja zawsze pokazuje czas zapisania danych.',
        ),
        const SizedBox(height: 12),
        const Text(
          'Źródło: Komenda Główna PSP / dane.gov.pl • CC BY 4.0. Dane przefiltrowano i ujednolicono.',
        ),
        TextButton(
          onPressed: () => widget.openLink(
            'https://dane.gov.pl/pl/dataset/28058,punkty-schronienia-w-polsce',
          ),
          child: const Text('Zbiór danych i licencja'),
        ),
        OutlinedButton.icon(
          onPressed: () => widget.openLink('https://gdziesieukryc.pl/'),
          icon: const Icon(Icons.open_in_new),
          label: const Text('Otwórz serwis PSP'),
        ),
      ],
    );
  }
}

class _ShelterCard extends StatelessWidget {
  const _ShelterCard({
    required this.point,
    required this.openLink,
    this.nearest,
    this.direction,
  });

  final ShelterPoint point;
  final void Function(String) openLink;
  final NearestShelter? nearest;
  final String? direction;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final access = ShelterAccess(point: point, openLink: openLink);
    return Card(
      margin: const EdgeInsets.symmetric(vertical: 6),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (nearest != null) ...[
              Text(
                [
                  '${nearest!.distanceLabel} w linii prostej',
                  ?direction,
                ].join(' · '),
                style: theme.textTheme.labelLarge?.copyWith(
                  color: theme.colorScheme.primary,
                ),
              ),
              const SizedBox(height: 6),
            ],
            Text(point.address, style: theme.textTheme.titleMedium),
            Text('${point.data["municipality"]} • ${point.data["county"]}'),
            const SizedBox(height: 8),
            Text(point.availability),
            if (point.data["sourceType"] != null)
              Text('Rodzaj wg PSP: ${point.data["sourceType"]}'),
            if (nearest == null)
              ExpansionTile(
                key: ValueKey(point.id),
                tilePadding: EdgeInsets.zero,
                title: const Text('Współrzędne i trasa'),
                children: [access],
              )
            else ...[
              const SizedBox(height: 12),
              access,
            ],
          ],
        ),
      ),
    );
  }
}
