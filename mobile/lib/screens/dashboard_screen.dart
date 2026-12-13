import 'package:flutter/material.dart';

import '../imgw_warning_areas.dart';
import '../map_layers.dart';
import '../model.dart';
import '../offline_packages.dart';
import '../security_levels.dart';
import '../ui/dashboard_shortcuts.dart';
import '../ui/province_outline.dart';
import '../ui/dashboard_alert_group.dart';
import '../ui/safety_event_card.dart';
import '../ui/teryt_warning_scope.dart';

// A successful HTTP response does not establish freshness of upstream feeds.
bool dashboardSourcesFresh(
  Snapshot? snapshot,
  String region,
  DateTime now, {
  bool national = false,
}) {
  if (snapshot == null || !snapshot.freshAt(now, national: national)) {
    return false;
  }
  final sources = (snapshot.data['sources'] as List).where((raw) {
    final source = raw as Map;
    return source['enabled'] != false &&
        source['sourceClass'] == 'STATUS' &&
        (source['regionId'] == null ||
            region == 'PL' ||
            source['regionId'] == region);
  }).toList();
  return sources.isNotEmpty &&
      sources.every((raw) {
        final source = raw as Map;
        final last = DateTime.tryParse(source['lastSuccess']?.toString() ?? '');
        final maxAge = source['maxAgeSeconds'];
        return (source['healthStatus'] ?? source['state']) == 'HEALTHY' &&
            last != null &&
            maxAge is num &&
            maxAge > 0 &&
            !last.isAfter(now.add(const Duration(seconds: 30))) &&
            now.difference(last).inMilliseconds < maxAge * 1000;
      });
}

bool dashboardAroundFresh(AroundResult? around, DateTime now) {
  if (around == null || around.data['offlineSnapshotTimestamp'] != null) {
    return false;
  }
  final time = DateTime.tryParse(around.data['serverTime']?.toString() ?? '');
  return time != null &&
      !time.isAfter(now.add(const Duration(seconds: 30))) &&
      now.difference(time) < const Duration(minutes: 1);
}

class DashboardScreen extends StatelessWidget {
  final Snapshot? snapshot;
  final List<SafetyEvent> events;
  final AroundResult? localityAround;
  final OfflineRegionPackage? offlinePackage;
  final bool online;
  final bool loading;
  final bool backgroundSync;
  final String region;
  final String? localityLabel;
  final ({double latitude, double longitude})? localityCoordinates;
  final String? error;
  final Future<void> Function() onRefresh;
  final VoidCallback onChooseLocality;
  final VoidCallback onOpenAlerts;
  final VoidCallback? onOpenNationalAlerts;
  final VoidCallback? onOpenMap;
  final VoidCallback? onOpenShelters;
  final VoidCallback? onOpenSources;
  final VoidCallback onOpenSecurityLevels;
  final void Function(SafetyEvent) onOpenEvent;
  final Map<String, int> readRevisions;

  const DashboardScreen({
    super.key,
    required this.snapshot,
    required this.events,
    required this.localityAround,
    required this.offlinePackage,
    required this.online,
    required this.loading,
    required this.backgroundSync,
    required this.region,
    required this.localityLabel,
    this.localityCoordinates,
    required this.error,
    required this.onRefresh,
    required this.onChooseLocality,
    required this.onOpenAlerts,
    this.onOpenNationalAlerts,
    this.onOpenMap,
    this.onOpenShelters,
    this.onOpenSources,
    required this.onOpenSecurityLevels,
    required this.onOpenEvent,
    this.readRevisions = const {},
  });

  String _freshnessLabel({
    required bool sourcesFresh,
    required bool aroundFresh,
    required bool imgwScopeUnresolved,
  }) {
    if (loading) return 'Aktualizacja…';
    if (!online && snapshot != null) return 'Ostatni zapis';
    if (backgroundSync) return 'Aktualizacja…';
    if (!online) return 'Dane bieżące niedostępne';
    if (snapshot == null) return 'Łączenie…';
    if (!sourcesFresh) {
      return 'Ograniczone dane źródeł';
    }
    if (localityLabel != null && !aroundFresh) {
      return 'Brak świeżych danych okolicy';
    }
    if (imgwScopeUnresolved) return 'Nie ustalono zasięgu ostrzeżeń IMGW';
    return 'Źródła ostrzeżeń aktualne';
  }

  Widget _alertSummary(
    BuildContext context,
    SafetyEventDisplayGroup group,
    DateTime now, {
    bool upcoming = false,
  }) {
    final event = group.primary;
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final visual = safetyEventAppearance(context, event);
    final rsoNotice = mapRsoNoticeIsLive(event, now);
    final news = safetyEventNews(event, readRevisions, now);
    final codes = group.count == 1
        ? mapEventTerytCodes(event)
        : const <String>[];
    final firstInstruction = event.instructions.firstOrNull;
    final instruction =
        group.events.every(
          (e) => e.instructions.firstOrNull == firstInstruction,
        )
        ? firstInstruction
        : null;
    final differentStarts =
        upcoming &&
        group.events.any((e) => e.data['validFrom'] != event.data['validFrom']);
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      color: visual.fill,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () async {
          if (group.count == 1) {
            onOpenEvent(event);
            return;
          }
          final selected = await showDashboardAlertGroup(context, group);
          if (context.mounted && selected != null) onOpenEvent(selected);
        },
        child: Ink(
          decoration: BoxDecoration(
            border: Border(left: BorderSide(color: visual.accent, width: 3)),
          ),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 12, 11, 12),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        [
                          if (news != null) news.label,
                          if (rsoNotice) ...[
                            'Komunikat RSO',
                            if (event.data['verification'] == 'UNVERIFIED')
                              'Niezweryfikowany',
                          ] else ...[
                            upcoming ? 'Zapowiedziane' : visual.label,
                            safetySourceLabel(event),
                          ],
                        ].join(' · '),
                        style: text.labelMedium?.copyWith(color: visual.accent),
                      ),
                      const SizedBox(height: 4),
                      Text(event.title, style: text.titleMedium),
                      if (codes.isNotEmpty) ...[
                        const SizedBox(height: 4),
                        TerytAreaPreview(
                          codes: codes,
                          builder: (area) => Text(
                            area,
                            style: text.bodyMedium,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
                      const SizedBox(height: 4),
                      Text(
                        differentStarts
                            ? 'Różne terminy rozpoczęcia · sprawdź komunikaty'
                            : upcoming
                            ? 'Od ${stamp(event.data['validFrom'])} do ${stamp(event.data['validTo'])}'
                            : safetyEventTimeLabel(event, now),
                        style: text.bodySmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                      if (instruction != null) ...[
                        const SizedBox(height: 8),
                        Text(
                          instruction,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: text.bodyMedium?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                      if (group.count > 1)
                        Text(
                          'Komunikaty w grupie: ${group.count}',
                          style: text.bodySmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Icon(
                  Icons.chevron_right_rounded,
                  color: scheme.onSurfaceVariant,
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
    final now = DateTime.now();
    final imgwWarnings = (snapshot?.events ?? events).where((event) {
      return event.sources.any((source) => source['id'] == 'IMGW_METEO') &&
          event.data['officialWarning'] == true &&
          event.data['verification'] == 'CONFIRMED' &&
          event.data['isDemo'] != true &&
          event.data['messageContext'] == 'ACTUAL' &&
          !safetyEventIsHistorical(event, now);
    });
    bool startsLater(SafetyEvent event) =>
        DateTime.tryParse(
          event.data['validFrom']?.toString() ?? '',
        )?.isAfter(now) ==
        true;
    final upcoming = groupSafetyEventsForDashboard(
      imgwWarnings.where(
        (event) => event.areas.contains(region) && startsLater(event),
      ),
    );
    final point = localityLabel == null ? null : localityCoordinates;
    final candidates = {
      if (point != null)
        for (final event in imgwWarnings)
          if (event.data['areaPrecision'] == 'PROVINCE_SUBSET' &&
              safetyEventIsSignificant(event, now) &&
              !startsLater(event))
            event: mapEventTerytCodes(event),
    };
    return FutureBuilder<ImgwWarningAreas>(
      future: candidates.isEmpty ? null : ImgwWarningAreas.load,
      builder: (context, areas) {
        final matching = point == null
            ? const <String>{}
            : areas.data?.withinRadius(
                    latitude: point.latitude,
                    longitude: point.longitude,
                    radiusKm: 20,
                    codes: candidates.values.expand((codes) => codes),
                  ) ??
                  const <String>{};
        return _buildDashboard(
          context,
          now,
          [
            for (final entry in candidates.entries)
              if (entry.value.any(matching.contains)) entry.key,
          ],
          upcoming,
          candidates.isNotEmpty && areas.data == null,
        );
      },
    );
  }

  Widget _buildDashboard(
    BuildContext context,
    DateTime now,
    List<SafetyEvent> localImgw,
    List<SafetyEventDisplayGroup> upcoming,
    bool imgwScopeUnresolved,
  ) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final national = snapshot?.data['nationalStatus'];
    final nationalFresh =
        online &&
        (national?['hazardLevel'] == 'NO_ACTIVE_WARNINGS'
            ? dashboardSourcesFresh(snapshot, 'PL', now, national: true)
            : snapshot?.freshAt(now, national: true) ?? false);
    final sourcesFresh = dashboardSourcesFresh(snapshot, region, now);
    final aroundFresh = online && dashboardAroundFresh(localityAround, now);
    final localFresh = aroundFresh && sourcesFresh && !imgwScopeUnresolved;
    final hasLocality = localityLabel != null;
    final selectedEvents = hasLocality
        ? [
            ...?localityAround?.nearbyEvents.map((item) => item.event),
            ...?localityAround?.regionalEvents,
            ...localImgw,
          ]
        : events;
    final activeEvents =
        deduplicateSafetyEventsForDisplay(
          selectedEvents.where((event) => safetyEventIsSignificant(event, now)),
        )..sort((a, b) {
          final severity = safetyEventPriority(
            a,
            now,
          ).compareTo(safetyEventPriority(b, now));
          if (severity != 0) return severity;
          return safetyEventTime(b).compareTo(safetyEventTime(a));
        });
    final active = groupSafetyEventsForDashboard(activeEvents);
    final notices = groupSafetyEventsForDashboard([
      for (final item in localityAround?.nearbyEvents ?? <NearbySafetyEvent>[])
        if (mapRsoNoticeIsLive(item.event, now)) item.event,
    ]);
    // A current local warning still matters when another feed is down.
    // An empty /around result, on the other hand, needs fresh sources.
    final showLocalStatus =
        localFresh ||
        (aroundFresh && (active.isNotEmpty || notices.isNotEmpty));
    final visibleNotices = notices.take(
      active.length >= 3 ? 0 : 3 - active.length,
    );
    final visibleUpcoming = upcoming.take(
      (3 - active.length - notices.length).clamp(0, 3),
    );
    // The three-card limit applies to groups. Counts refer to distinct reports.
    final noticeCount = notices.fold<int>(0, (sum, group) => sum + group.count);
    final totalReports =
        activeEvents.length +
        noticeCount +
        upcoming.fold<int>(0, (sum, group) => sum + group.count);
    final local = {
      'hazardLevel': activeEvents.isEmpty
          ? (notices.isEmpty ? 'NO_LOCAL_REPORTS' : 'LOCAL_NOTICES')
          : activeEvents.any((e) => e.data['severity'] == 'CRITICAL')
          ? 'ACTIVE_DANGER'
          : 'CAUTION',
      'displayText': activeEvents.isEmpty
          ? (notices.isEmpty
                ? 'W dostępnych danych nie ma aktywnych ostrzeżeń ani zlokalizowanych komunikatów RSO.'
                : 'Komunikaty RSO w promieniu 20 km: $noticeCount')
          : 'Aktywne komunikaty: ${activeEvents.length}',
    };
    final snapshotTime = stamp(snapshot?.data['serverTime']);
    final urgentNational =
        nationalFresh &&
        national is Map &&
        national['hazardLevel'] == 'ACTIVE_DANGER';

    BuildContext? threatsSectionContext;
    void scrollToThreats() {
      final target = threatsSectionContext;
      if (target == null) return;
      Scrollable.ensureVisible(
        target,
        duration: MediaQuery.disableAnimationsOf(context)
            ? Duration.zero
            : const Duration(milliseconds: 300),
        alignment: 0.06,
      );
    }

    Widget nationalStatus() => Card(
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      child: _StatusBand(
        scope: 'Polska',
        status: national,
        fresh: nationalFresh,
        checking: loading && !nationalFresh,
        saved: !online && offlinePackage != null,
        onTap: onOpenNationalAlerts ?? onOpenAlerts,
      ),
    );

    return Center(
      child: SizedBox(
        width: 720,
        height: double.infinity,
        child: RefreshIndicator(
          onRefresh: onRefresh,
          child: _DashboardBody(
            children: [
              if (!hasLocality) ...[
                const SizedBox(height: 8),
                Text('Sytuacja teraz', style: text.titleLarge),
                const SizedBox(height: 12),
              ],
              Card(
                margin: EdgeInsets.zero,
                clipBehavior: Clip.antiAlias,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _LocalityHeader(
                      locality: localityLabel,
                      region: region,
                      onChoose: onChooseLocality,
                      onStatus: hasLocality ? scrollToThreats : null,
                    ),
                    if (hasLocality)
                      _StatusBand(
                        status: local,
                        fresh: showLocalStatus,
                        checking: loading && !showLocalStatus,
                        saved: false,
                        onTap: scrollToThreats,
                      ),
                    const Divider(),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(15, 4, 5, 4),
                      child: Row(
                        children: [
                          Icon(
                            online ? Icons.schedule : Icons.cloud_off_outlined,
                            size: 18,
                            color: scheme.onSurfaceVariant,
                          ),
                          const SizedBox(width: 9),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  _freshnessLabel(
                                    sourcesFresh: sourcesFresh,
                                    aroundFresh: aroundFresh,
                                    imgwScopeUnresolved: imgwScopeUnresolved,
                                  ),
                                  style: text.labelLarge,
                                ),
                                if (snapshotTime != 'Nie podano')
                                  Text(
                                    'Ostatni odczyt · $snapshotTime',
                                    style: text.bodySmall?.copyWith(
                                      color: scheme.onSurfaceVariant,
                                    ),
                                  ),
                              ],
                            ),
                          ),
                          IconButton(
                            tooltip: 'Odśwież dane',
                            onPressed: loading || backgroundSync
                                ? null
                                : onRefresh,
                            icon: const Icon(Icons.refresh_rounded),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              if (!online && snapshot != null) ...[
                const SizedBox(height: 10),
                _InfoBanner(
                  icon: Icons.offline_pin_outlined,
                  text: offlinePackage != null && !loading
                      ? 'Tryb offline: ostatnie zapisane dane. Mogły pojawić się nowsze ostrzeżenia.'
                      : 'Wyświetlasz ostatnie zapisane dane. Mogły pojawić się nowsze ostrzeżenia.',
                ),
              ],
              if (error != null) ...[
                const SizedBox(height: 10),
                _InfoBanner(icon: Icons.cloud_off_outlined, text: error!),
              ],
              if (urgentNational) ...[
                const SizedBox(height: 12),
                nationalStatus(),
              ],
              if (hasLocality) ...[
                const SizedBox(height: 20),
                Builder(
                  builder: (sectionContext) {
                    threatsSectionContext = sectionContext;
                    return Text('Istotne zagrożenia', style: text.titleLarge);
                  },
                ),
                const SizedBox(height: 10),
                if (active.isNotEmpty)
                  ...active
                      .take(3)
                      .map((group) => _alertSummary(context, group, now))
                else if (notices.isEmpty)
                  _InfoBanner(
                    icon: localFresh
                        ? Icons.notifications_none_rounded
                        : Icons.location_searching,
                    text: localFresh
                        ? 'Brak istotnych aktywnych komunikatów w tym zakresie.'
                        : loading
                        ? 'Sprawdzamy okolicę.'
                        : 'Brak bieżącej oceny okolicy.',
                  ),
                if (visibleNotices.isNotEmpty) ...[
                  if (active.isEmpty && localFresh)
                    const _InfoBanner(
                      icon: Icons.notifications_none_rounded,
                      text:
                          'Brak istotnych aktywnych ostrzeżeń w dostępnych danych.',
                    ),
                  const SizedBox(height: 10),
                  Text('Komunikaty z okolicy', style: text.titleMedium),
                  const SizedBox(height: 6),
                  ...visibleNotices.map(
                    (group) => _alertSummary(context, group, now),
                  ),
                ],
                if (visibleUpcoming.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  Text('Zapowiedziane w województwie', style: text.titleMedium),
                  const SizedBox(height: 6),
                  ...visibleUpcoming.map(
                    (group) =>
                        _alertSummary(context, group, now, upcoming: true),
                  ),
                ],
                if (active.length + notices.length + upcoming.length > 3)
                  TextButton(
                    onPressed: onOpenAlerts,
                    child: Text('Zobacz wszystkie ($totalReports)'),
                  ),
              ],
              const SizedBox(height: 12),
              DashboardShortcuts(
                onMap: onOpenMap,
                onShelters: onOpenShelters,
                onAlerts: onOpenAlerts,
              ),
              const SizedBox(height: 14),
              const Divider(),
              ExpansionTile(
                key: const PageStorageKey('dashboard-national'),
                tilePadding: EdgeInsets.zero,
                leading: const Icon(Icons.public_outlined),
                title: const Text('Sytuacja w kraju'),
                children: [
                  if (!urgentNational) nationalStatus(),
                  const SizedBox(height: 8),
                  SecurityLevelsSummaryCard(
                    snapshot: snapshot,
                    online: online,
                    onTap: onOpenSecurityLevels,
                  ),
                  const SizedBox(height: 8),
                ],
              ),
              const Divider(),
              ExpansionTile(
                key: const PageStorageKey('dashboard-coverage'),
                tilePadding: EdgeInsets.zero,
                leading: const Icon(Icons.info_outline),
                title: const Text('Zakres i aktualność danych'),
                children: [
                  const Padding(
                    padding: EdgeInsets.only(bottom: 12),
                    child: Text(
                      'Sprawdzamy zdarzenia z geometrią w promieniu 20 km oraz komunikaty dla województwa i kraju. Część źródeł nie podaje dokładnego miejsca. Brak komunikatów nie jest gwarancją bezpieczeństwa. Zalecenia znajdziesz w szczegółach alertu.',
                    ),
                  ),
                  if (onOpenSources != null && snapshot != null && online)
                    TextButton.icon(
                      onPressed: onOpenSources,
                      icon: const Icon(Icons.fact_check_outlined),
                      label: const Text('Sprawdź źródła danych'),
                    ),
                  if (localityAround != null)
                    Text(
                      'Odczyt okolicy: ${stamp(localityAround!.data['serverTime'])}',
                    ),
                  const SizedBox(height: 8),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// There are at most three event summaries. Keep the scroll target mounted
// even when a large text scale pushes it far below the initial viewport.
class _DashboardBody extends StatelessWidget {
  const _DashboardBody({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) => SingleChildScrollView(
    key: const PageStorageKey('dashboard'),
    physics: const AlwaysScrollableScrollPhysics(),
    padding: const EdgeInsets.fromLTRB(18, 10, 18, 24),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: children,
    ),
  );
}

class _LocalityHeader extends StatelessWidget {
  final String? locality;
  final String region;
  final VoidCallback onChoose;
  final VoidCallback? onStatus;

  const _LocalityHeader({
    required this.locality,
    required this.region,
    required this.onChoose,
    required this.onStatus,
  });

  @override
  Widget build(BuildContext context) {
    const ink = Color(0xFF183449);
    const muted = Color(0xFFC0D7E3);
    const paper = Color(0xFFFFFAF2);
    final text = Theme.of(context).textTheme;
    final province = locality == null || region == 'PL'
        ? null
        : regions[region];
    return Ink(
      color: ink,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(17, 10, 14, 2),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final showMap =
                constraints.maxWidth >= 290 &&
                MediaQuery.textScalerOf(context).scale(14) <= 19;
            return Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      InkWell(
                        onTap: onStatus,
                        borderRadius: BorderRadius.circular(6),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 3),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Wrap(
                                spacing: 8,
                                runSpacing: 4,
                                crossAxisAlignment: WrapCrossAlignment.center,
                                children: [
                                  Text(
                                    'Twoja okolica',
                                    style: text.labelLarge?.copyWith(
                                      color: muted,
                                    ),
                                  ),
                                  if (locality != null)
                                    DecoratedBox(
                                      decoration: BoxDecoration(
                                        color: const Color(0xFF2C5067),
                                        borderRadius: BorderRadius.circular(6),
                                      ),
                                      child: Padding(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 7,
                                          vertical: 2,
                                        ),
                                        child: Text(
                                          '20 km',
                                          semanticsLabel:
                                              'Promień 20 kilometrów',
                                          style: text.labelMedium?.copyWith(
                                            color: paper,
                                          ),
                                        ),
                                      ),
                                    ),
                                ],
                              ),
                              const SizedBox(height: 5),
                              Text(
                                locality ?? 'Wybierz miejscowość',
                                style: text.headlineLarge?.copyWith(
                                  color: paper,
                                ),
                              ),
                              if (locality != null) ...[
                                const SizedBox(height: 5),
                                if (province != null)
                                  Text(
                                    province.toLowerCase(),
                                    style: text.bodySmall?.copyWith(
                                      color: muted,
                                    ),
                                  ),
                              ],
                            ],
                          ),
                        ),
                      ),
                      TextButton.icon(
                        onPressed: onChoose,
                        style: TextButton.styleFrom(
                          padding: const EdgeInsets.only(right: 6),
                          foregroundColor: paper,
                          alignment: Alignment.centerLeft,
                          minimumSize: const Size(0, 48),
                        ),
                        icon: Icon(
                          locality == null
                              ? Icons.place_outlined
                              : Icons.edit_location_alt_outlined,
                          size: 18,
                        ),
                        label: Text(
                          locality == null
                              ? 'Ustaw lokalizację'
                              : 'Zmień miejscowość',
                        ),
                      ),
                    ],
                  ),
                ),
                if (showMap) ...[
                  const SizedBox(width: 8),
                  ProvinceOutline(
                    region: locality == null ? null : region,
                    size: const Size(108, 99),
                  ),
                ],
              ],
            );
          },
        ),
      ),
    );
  }
}

class _StatusBand extends StatelessWidget {
  final String? scope;
  final dynamic status;
  final bool fresh;
  final bool checking;
  final bool saved;
  final VoidCallback onTap;

  const _StatusBand({
    this.scope,
    required this.status,
    required this.fresh,
    required this.checking,
    required this.saved,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final level = fresh && status is Map ? status['hazardLevel'] : null;
    final (
      String word,
      IconData icon,
      Color fill,
      Color accent,
    ) = switch (level) {
      _ when checking => (
        'SPRAWDZAMY SYTUACJĘ',
        Icons.sync_rounded,
        scheme.surfaceContainerHigh,
        scheme.onSurface,
      ),
      'ACTIVE_DANGER' => (
        'POWAŻNE ZAGROŻENIE',
        Icons.report_rounded,
        scheme.errorContainer,
        scheme.onErrorContainer,
      ),
      'CAUTION' => (
        'OSTRZEŻENIA',
        Icons.warning_amber_rounded,
        scheme.tertiaryContainer,
        scheme.onTertiaryContainer,
      ),
      'NO_ACTIVE_WARNINGS' => (
        'BRAK AKTYWNYCH OSTRZEŻEŃ',
        Icons.verified_user_outlined,
        scheme.surfaceContainerLowest,
        scheme.onSurface,
      ),
      'LOCAL_NOTICES' => (
        'KOMUNIKATY Z OKOLICY',
        Icons.info_outline,
        scheme.surfaceContainerLowest,
        scheme.onSurface,
      ),
      'NO_LOCAL_REPORTS' => (
        'BRAK KOMUNIKATÓW W DOSTĘPNYCH DANYCH',
        Icons.notifications_none_rounded,
        scheme.surfaceContainerLowest,
        scheme.onSurface,
      ),
      _ => (
        fresh ? 'BRAK PEWNEJ OCENY' : 'BRAK ŚWIEŻEJ OCENY',
        fresh ? Icons.help_outline_rounded : Icons.cloud_off_outlined,
        scheme.surfaceContainerHigh,
        scheme.onSurface,
      ),
    };
    final sourceDetail = status is Map
        ? status['displayText']?.toString()
        : null;
    final detail = checking
        ? 'Pobieramy najnowsze dane o ostrzeżeniach.'
        : fresh
        ? sourceDetail ?? 'Brak dodatkowych informacji'
        : saved && sourceDetail != null
        ? 'Ostatnia zapisana ocena: $sourceDetail'
        : 'Nie ma wystarczająco świeżych danych, aby ocenić sytuację.';
    return Ink(
      color: fill,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(15, 12, 12, 12),
          child: Row(
            children: [
              if (checking && !MediaQuery.disableAnimationsOf(context))
                SizedBox.square(
                  dimension: 24,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: accent,
                  ),
                )
              else
                Icon(icon, size: 24, color: accent),
              const SizedBox(width: 11),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (scope != null) ...[
                      Text(
                        scope!,
                        style: text.labelLarge?.copyWith(color: accent),
                      ),
                      const SizedBox(height: 3),
                    ],
                    Semantics(
                      liveRegion: checking,
                      child: Text(
                        word,
                        style: text.titleSmall?.copyWith(
                          color: accent,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      detail,
                      style: text.bodySmall?.copyWith(color: accent),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Icon(Icons.chevron_right_rounded, color: accent),
            ],
          ),
        ),
      ),
    );
  }
}

class _InfoBanner extends StatelessWidget {
  final IconData icon;
  final String text;
  const _InfoBanner({required this.icon, required this.text});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(icon, size: 20, color: scheme.onSurfaceVariant),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                text,
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
