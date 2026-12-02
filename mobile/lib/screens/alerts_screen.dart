import 'package:flutter/material.dart';

import '../map_layers.dart';
import '../model.dart';
import '../ui/safety_event_card.dart';

const _multiRegionKey = '__MULTI_REGION__';
const _otherRegionKey = '__OTHER_REGION__';
const _recentKey = '__RECENT__';

class AlertsScreen extends StatefulWidget {
  final List<SafetyEvent> events;
  final bool checking, current, hasPartialData, hasSavedData, historyLimited;
  final String? error, scopeLabel;
  final String? initialRegion;
  final Future<void> Function(String)? onRegionSelected;
  final void Function(SafetyEvent) onOpenEvent;
  final Future<void> Function() onRefresh;
  final Map<String, int> readRevisions;

  const AlertsScreen({
    super.key,
    required this.events,
    this.checking = false,
    this.current = true,
    this.hasPartialData = false,
    this.hasSavedData = false,
    this.historyLimited = false,
    this.error,
    this.scopeLabel,
    this.initialRegion,
    this.onRegionSelected,
    required this.onOpenEvent,
    required this.onRefresh,
    this.readRevisions = const {},
  });

  @override
  State<AlertsScreen> createState() => _AlertsScreenState();
}

class _AlertDisplayItem {
  final SafetyEvent event;
  final List<String> areas;
  final ({String label, DateTime time})? news;

  const _AlertDisplayItem({
    required this.event,
    required this.areas,
    required this.news,
  });
}

typedef _NoticeGroupKey = ({String topic, String scope, bool historical});

final _weatherTopicPatterns = <RegExp, String>{
  RegExp(
    r'^opady marznące(?:\s*(?:[/.]\s*\d|[-–—]?\s*stopień\s+\d))?(?:\s*\(\d+ powiat(?:y|ów)?\))?$',
  ): 'Opady marznące',
  RegExp(
    r'^silny mróz(?:\s*(?:[/.]\s*\d|[-–—]?\s*stopień\s+\d))?(?:\s*\(\d+ powiat(?:y|ów)?\))?$',
  ): 'Silny mróz',
  RegExp(r'^(?:ostrzeżenie hydrologiczne\s*:\s*)?susza hydrologiczna\b'):
      'Susza hydrologiczna',
  RegExp(r'^gwałtowne wzrosty stanów wody\b'): 'Gwałtowne wzrosty stanów wody',
};
final _imgwWarningLevel = RegExp(r'^(.+?)\s+[-–—]\s*stopień\s+[1-3]$');

({String key, String? label}) _alertTopic(SafetyEvent event) {
  final title = event.title
      .toLowerCase()
      .replaceAll(RegExp(r'["„“”«»!]'), '')
      .replaceAllMapped(
        RegExp(r'\bpm\s*(10|2[.,]5)\b'),
        (match) => 'pm${match[1]!.replaceAll('.', ',')}',
      )
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim()
      .replaceFirst(RegExp(r'\.+$'), '');
  final fromImgw = event.sources.any(
    (source) => const {'IMGW_METEO', 'IMGW_HYDRO'}.contains(source['id']),
  );
  final subject = fromImgw
      ? title.replaceFirst(RegExp(r'^imgw\s*:\s*'), '')
      : title;
  for (final entry in _weatherTopicPatterns.entries) {
    if (entry.key.hasMatch(subject)) {
      return (key: entry.value.toLowerCase(), label: entry.value);
    }
  }
  if ((fromImgw ? _imgwWarningLevel.firstMatch(subject) : null)
      case final match?) {
    final topic = match[1]!;
    return (
      key: 'WEATHER:$topic',
      label: topic[0].toUpperCase() + topic.substring(1),
    );
  }
  return (key: '${event.data['eventType'] ?? 'OTHER'}:$subject', label: null);
}

class _AlertRegionSection {
  final String key;
  final String title;
  final String? subtitle;
  final List<_AlertDisplayItem> items;

  const _AlertRegionSection({
    required this.key,
    required this.title,
    required this.subtitle,
    required this.items,
  });
}

List<String> alertRegionCodesForDisplay(Iterable<String> rawAreas) {
  final values = <String>{};
  for (final code in rawAreas) {
    if (code == 'PL' || regions.containsKey(code)) values.add(code);
  }
  final result = values.toList()
    ..sort((a, b) {
      if (a == 'PL') return -1;
      if (b == 'PL') return 1;
      return (regions[a] ?? a).compareTo(regions[b] ?? b);
    });
  return result;
}

String alertRegionBucketForDisplay(Iterable<String> rawAreas) {
  final areas = alertRegionCodesForDisplay(rawAreas);
  if (areas.contains('PL')) return 'PL';
  final provinceCodes = areas.where((code) => code != 'PL').toList();
  if (provinceCodes.length == 1) return provinceCodes.single;
  if (provinceCodes.length > 1) return _multiRegionKey;
  return _otherRegionKey;
}

class _AlertsScreenState extends State<AlertsScreen> {
  final _search = TextEditingController();
  final _expandedProvinces = <String>{};
  final _expandedNoticeGroups = <_NoticeGroupKey>{};
  late String? _selectedRegion = regions.containsKey(widget.initialRegion)
      ? widget.initialRegion
      : null;
  String get query => _search.text;

  Future<void> _selectRegion(String code) async {
    if (_selectedRegion != code) {
      FocusScope.of(context).unfocus();
      setState(() {
        _selectedRegion = code;
        _expandedProvinces.clear();
        _expandedNoticeGroups.clear();
      });
      await widget.onRegionSelected?.call(code);
    }
  }

  Map<String, int>? _activeWarningCounts() {
    if (!widget.current || widget.checking) return null;
    final now = DateTime.now();
    final warnings = deduplicateSafetyEventsForDisplay(
      widget.events.where(
        (event) =>
            mapEventIsLive(event, now) &&
            safetyEventPriority(event, now) <
                SafetyVisualLevel.information.index,
      ),
    );
    final counts = <String, int>{'PL': warnings.length};
    var nationwide = 0;
    for (final event in warnings) {
      final areas = _safeAreas(event);
      if (areas.contains('PL')) {
        nationwide++;
        continue;
      }
      for (final area in areas) {
        counts.update(area, (count) => count + 1, ifAbsent: () => 1);
      }
    }
    for (final code in regions.keys.where((code) => code != 'PL')) {
      counts.update(
        code,
        (count) => count + nationwide,
        ifAbsent: () => nationwide,
      );
    }
    return counts;
  }

  Widget _regionPicker(BuildContext context, ValueChanged<String> onSelect) {
    final theme = Theme.of(context);
    final counts = _activeWarningCounts();
    return ListView(
      key: const PageStorageKey('alerts-region-picker'),
      primary: false,
      padding: const EdgeInsets.fromLTRB(18, 12, 18, 24),
      children: [
        Text('Wybierz województwo', style: theme.textTheme.headlineSmall),
        const SizedBox(height: 12),
        if (widget.checking) const LinearProgressIndicator(),
        if (counts != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(
              'Liczba aktywnych ostrzeżeń',
              style: theme.textTheme.bodySmall,
            ),
          ),
        for (final entry in regions.entries)
          ListTile(
            key: ValueKey('alerts-pick-${entry.key}'),
            selected: _selectedRegion == entry.key,
            leading: Icon(
              entry.key == 'PL' ? Icons.public : Icons.place_outlined,
            ),
            title: Text(entry.value),
            trailing: counts == null
                ? null
                : Text(
                    '${counts[entry.key] ?? 0}',
                    semanticsLabel:
                        'Aktywne ostrzeżenia: ${counts[entry.key] ?? 0}',
                  ),
            onTap: () => onSelect(entry.key),
          ),
      ],
    );
  }

  Future<void> _changeRegion() async {
    final region = await showModalBottomSheet<String>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (context) => FractionallySizedBox(
        heightFactor: 0.85,
        child: SafeArea(
          top: false,
          child: _regionPicker(
            context,
            (value) => Navigator.pop(context, value),
          ),
        ),
      ),
    );
    if (mounted && region != null) await _selectRegion(region);
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  String lifecycle = 'Aktywne';
  String category = 'Wszystkie';

  String _categoryOf(SafetyEvent event) {
    final type = event.data['eventType']?.toString();
    if (event.sources.any(
          (s) => s['id'] == 'IMGW_METEO' || s['id'] == 'IMGW_HYDRO',
        ) ||
        type == 'WEATHER') {
      return 'Pogoda';
    }
    if (type == 'CYBER') return 'Cyber';
    if (type == 'BORDER') return 'Granica';
    if ([
      'FIRE',
      'EXPLOSION',
      'HAZMAT',
      'RESCUE',
      'PUBLIC_SAFETY',
      'EVACUATION',
    ].contains(type)) {
      return 'Bezpieczeństwo';
    }
    return 'Inne';
  }

  List<String> _safeAreas(SafetyEvent event) {
    final raw = event.data['regions'];
    if (raw is! List) return const <String>[];
    return alertRegionCodesForDisplay(raw.whereType<String>());
  }

  bool _matchesTextAndCategory(SafetyEvent event) {
    if (category != 'Wszystkie' && _categoryOf(event) != category) {
      return false;
    }
    final needle = query.trim().toLowerCase();
    if (needle.isEmpty) return true;

    final areaText = _safeAreas(
      event,
    ).map((code) => regions[code] ?? code).join(' ');
    final text =
        '${event.title} ${event.description} ${safetySourceLabel(event)} $areaText'
            .toLowerCase();
    return text.contains(needle);
  }

  bool _matchesLifecycle(SafetyEvent event, DateTime now) =>
      switch (lifecycle) {
        'Aktywne' =>
          safetyEventIsActive(event, now) ||
              mapRsoNoticeIsLive(event, now) ||
              (event.data['messageContext'] == 'ACTUAL' &&
                  event.data['isDemo'] != true &&
                  _isUpcoming(event, now)),
        'Zakończone' => safetyEventIsHistorical(event, now),
        _ => true,
      };

  int _sortItems(_AlertDisplayItem a, _AlertDisplayItem b) {
    final severity = safetyEventPriority(
      a.event,
    ).compareTo(safetyEventPriority(b.event));
    if (severity != 0) return severity;
    if (a.news != null && b.news != null) {
      return b.news!.time.compareTo(a.news!.time);
    }
    return safetyEventTime(b.event).compareTo(safetyEventTime(a.event));
  }

  List<_AlertDisplayItem> _displayItems(DateTime now) {
    final newsByEvent = <SafetyEvent, ({String label, DateTime time})>{};
    final filtered = <SafetyEvent>[];
    for (final event in widget.events.where(_matchesTextAndCategory)) {
      if (_selectedRegion != 'PL') {
        final areas = _safeAreas(event);
        if (!areas.contains(_selectedRegion) && !areas.contains('PL')) {
          continue;
        }
      }
      final news = safetyEventNews(event, widget.readRevisions, now);
      if (_matchesLifecycle(event, now) ||
          (lifecycle == 'Aktywne' && news != null)) {
        filtered.add(event);
        if (news != null) newsByEvent[event] = news;
      }
    }

    return deduplicateSafetyEventsForDisplay(filtered)
        .map(
          (event) => _AlertDisplayItem(
            event: event,
            areas: _safeAreas(event),
            news: newsByEvent[event],
          ),
        )
        .toList();
  }

  String _scopeFor(_AlertDisplayItem item) {
    final scope = alertRegionBucketForDisplay(item.areas);
    return scope == _multiRegionKey && _selectedRegion != 'PL'
        ? _selectedRegion!
        : scope;
  }

  List<_AlertRegionSection> _regionSections(
    List<_AlertDisplayItem> items,
    DateTime now,
  ) {
    final buckets = <String, List<_AlertDisplayItem>>{};
    final recentGroups = {
      for (final item in items)
        if (item.news != null) ?_noticeGroupKey(item, now),
    };

    for (final item in items) {
      final key =
          item.news != null || recentGroups.contains(_noticeGroupKey(item, now))
          ? _recentKey
          : _scopeFor(item);
      buckets.putIfAbsent(key, () => <_AlertDisplayItem>[]).add(item);
    }
    for (final bucket in buckets.values) {
      bucket.sort(_sortItems);
    }

    final sections = <_AlertRegionSection>[];

    void addSection(String key, String title, [String? subtitle]) {
      final bucket = buckets[key];
      if (bucket == null || bucket.isEmpty) return;
      sections.add(
        _AlertRegionSection(
          key: key,
          title: title,
          subtitle: subtitle,
          items: bucket,
        ),
      );
    }

    addSection(_recentKey, 'Nowe komunikaty');
    addSection('PL', 'Cała Polska');

    final provinceKeys =
        buckets.keys
            .where((key) => regions.containsKey(key) && key != 'PL')
            .toList()
          ..sort((a, b) => (regions[a] ?? a).compareTo(regions[b] ?? b));
    for (final key in provinceKeys) {
      addSection(key, regions[key]!);
    }

    addSection(_multiRegionKey, 'Kilka województw');
    addSection(
      _otherRegionKey,
      'Obszar nieustalony',
      'Źródło nie przypisało komunikatu do konkretnego województwa.',
    );

    return sections;
  }

  List<WidgetBuilder> _sectionEntries(
    _AlertRegionSection section,
    DateTime now,
  ) {
    final collapsible =
        _selectedRegion == 'PL' &&
        query.trim().isEmpty &&
        section.key != 'PL' &&
        regions.containsKey(section.key);
    final expanded = _expandedProvinces.contains(section.key);
    if (collapsible) {
      return [
        (context) => ListTile(
          key: ValueKey('alert-region-${section.key}'),
          title: Text(section.title),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                '${section.items.length}',
                semanticsLabel: 'Liczba komunikatów: ${section.items.length}',
              ),
              const SizedBox(width: 8),
              Icon(expanded ? Icons.expand_less : Icons.expand_more),
            ],
          ),
          onTap: () => setState(() {
            if (expanded) {
              _expandedProvinces.remove(section.key);
            } else {
              _expandedProvinces.add(section.key);
            }
          }),
        ),
        if (expanded) ..._noticeEntries(section, now),
      ];
    }
    final entries = <WidgetBuilder>[
      (context) => Padding(
        key: ValueKey('alert-region-${section.key}'),
        padding: const EdgeInsets.only(top: 17, bottom: 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    section.title,
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  '${section.items.length}',
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                  semanticsLabel: 'Liczba komunikatów: ${section.items.length}',
                ),
              ],
            ),
            if (section.subtitle != null) ...[
              const SizedBox(height: 4),
              Text(
                section.subtitle!,
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
          ],
        ),
      ),
    ];

    entries.addAll(_noticeEntries(section, now));
    return entries;
  }

  bool _isUpcoming(SafetyEvent event, DateTime now) {
    if (safetyEventIsHistorical(event, now)) return false;
    final start = DateTime.tryParse(event.data['validFrom']?.toString() ?? '');
    return event.data['lifecycle'] == 'SCHEDULED' ||
        start?.isAfter(now) == true;
  }

  _NoticeGroupKey? _noticeGroupKey(_AlertDisplayItem item, DateTime now) {
    final event = item.event;
    if (event.isRcb ||
        event.isRcbCancellationFromRso ||
        RegExp(
          r'^alert[\s-]+rcb[!.\s]*$',
          caseSensitive: false,
        ).hasMatch(event.title) ||
        event.data['verification'] == 'REFUTED' ||
        const {'EXERCISE', 'TEST'}.contains(event.data['messageContext'])) {
      return null;
    }
    return (
      topic: _alertTopic(event).key,
      scope: _scopeFor(item),
      historical: safetyEventIsHistorical(event, now),
    );
  }

  Iterable<WidgetBuilder> _noticeEntries(
    _AlertRegionSection section,
    DateTime now,
  ) sync* {
    final groups = <Object, List<_AlertDisplayItem>>{};
    for (final item in section.items) {
      final key = _noticeGroupKey(item, now) ?? item;
      groups.putIfAbsent(key, () => []).add(item);
    }

    for (final entry in groups.entries) {
      final group = entry.value;
      final key = entry.key;
      if (group.length == 1 || key is! _NoticeGroupKey) {
        yield _cardEntry(section, group.single);
        continue;
      }

      final expanded = _expandedNoticeGroups.contains(key);
      final event = group.first.event;
      final mixedPriority = group.any(
        (item) =>
            safetyVisualLevel(item.event, now) != safetyVisualLevel(event, now),
      );
      final timeLabels = {
        for (final item in group) safetyEventTimeLabel(item.event, now),
      };
      final starts = {for (final item in group) item.event.data['validFrom']};
      final upcoming = group
          .where((item) => _isUpcoming(item.event, now))
          .length;
      final period = switch (upcoming) {
        _ when key.historical => 'Zakończone',
        _ when upcoming == group.length => 'Nadchodzące · sprawdź terminy',
        > 0 => 'Różne terminy · Nadchodzące: $upcoming',
        _ when timeLabels.length == 1 && starts.length == 1 =>
          timeLabels.single,
        _ => 'Różne terminy',
      };
      yield (context) {
        final visual = safetyEventAppearance(context, event);
        final label = _alertTopic(event).label ?? event.title;
        return Card(
          key: ValueKey(key),
          margin: const EdgeInsets.only(bottom: 10),
          color: visual.fill,
          clipBehavior: Clip.antiAlias,
          child: Semantics(
            expanded: expanded,
            child: ListTile(
              leading: Icon(visual.icon, color: visual.accent),
              title: Text(label),
              subtitle: Text(
                '${mixedPriority ? 'Najwyższa ważność: ' : ''}'
                '${visual.label} · Komunikaty: ${group.length}\n$period',
              ),
              trailing: Icon(expanded ? Icons.expand_less : Icons.expand_more),
              onTap: () => setState(() {
                if (expanded) {
                  _expandedNoticeGroups.remove(key);
                } else {
                  _expandedNoticeGroups.add(key);
                }
              }),
            ),
          ),
        );
      };
      if (expanded) {
        for (final item in group) {
          yield _cardEntry(section, item, compact: false);
        }
      }
    }
  }

  WidgetBuilder _cardEntry(
    _AlertRegionSection section,
    _AlertDisplayItem item, {
    bool compact = true,
  }) =>
      (context) => SafetyEventCard(
        key: ValueKey('alert-card-${section.key}-${item.event.id}'),
        event: item.event,
        compact: compact,
        areaOverride: item.areas,
        newsLabel: item.news?.label,
        onTap: () => widget.onOpenEvent(item.event),
      );

  Widget _filters(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      child: ExpansionTile(
        key: const PageStorageKey('alert-filters'),
        tilePadding: const EdgeInsets.symmetric(horizontal: 14),
        leading: const Icon(Icons.tune_rounded),
        title: const Text('Filtry i wyszukiwanie'),
        subtitle: Text(
          [
            if (widget.scopeLabel case final label?) 'Dostępne dane: $label',
            lifecycle,
            if (category != 'Wszystkie') category,
            if (query.trim().isNotEmpty) '„${query.trim()}”',
          ].join(' · '),
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
        ),
        shape: const Border(),
        collapsedShape: const Border(),
        childrenPadding: const EdgeInsets.fromLTRB(14, 0, 14, 14),
        children: [
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TextField(
                key: const PageStorageKey('alerts-search'),
                controller: _search,
                textInputAction: TextInputAction.search,
                decoration: InputDecoration(
                  labelText: 'Szukaj w alertach',
                  prefixIcon: const Icon(Icons.search_rounded),
                  suffixIcon: query.isEmpty
                      ? null
                      : IconButton(
                          tooltip: 'Wyczyść wyszukiwanie',
                          onPressed: () => setState(_search.clear),
                          icon: const Icon(Icons.close_rounded),
                        ),
                ),
                onChanged: (_) => setState(() {}),
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 7,
                children: [
                  for (final value in const [
                    'Aktywne',
                    'Wszystkie',
                    'Zakończone',
                  ])
                    ChoiceChip(
                      label: Text(value),
                      selected: lifecycle == value,
                      showCheckmark: false,
                      selectedColor: theme.colorScheme.primaryContainer,
                      onSelected: (_) => setState(() => lifecycle = value),
                    ),
                ],
              ),
              const SizedBox(height: 8),
              const Divider(),
              const SizedBox(height: 8),
              Text('Kategoria', style: theme.textTheme.labelLarge),
              Wrap(
                spacing: 7,
                children: [
                  for (final value in const [
                    'Wszystkie',
                    'Pogoda',
                    'Bezpieczeństwo',
                    'Cyber',
                    'Granica',
                    'Inne',
                  ])
                    FilterChip(
                      label: Text(value),
                      selected: category == value,
                      onSelected: (_) => setState(() => category = value),
                    ),
                ],
              ),
            ],
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Center(
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 720),
      child: _selectedRegion == null
          ? _regionPicker(context, _selectRegion)
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(18, 8, 18, 4),
                  child: OutlinedButton.icon(
                    key: const ValueKey('alerts-change-region'),
                    onPressed: _changeRegion,
                    icon: const Icon(Icons.expand_more),
                    iconAlignment: IconAlignment.end,
                    label: Text(regions[_selectedRegion]!),
                  ),
                ),
                Expanded(child: _buildAlertsList(context)),
              ],
            ),
    ),
  );

  Widget _buildAlertsList(BuildContext context) {
    final now = DateTime.now();
    final items = _displayItems(now);
    final sections = _regionSections(items, now);
    final theme = Theme.of(context);
    final affectedProvinces = {
      for (final item in items)
        ...item.areas.where(
          (code) => code != 'PL' && regions.containsKey(code),
        ),
    };

    final entries = <WidgetBuilder>[
      if (!widget.checking && !widget.current)
        (context) => Card(
          child: ListTile(
            leading: Icon(
              widget.hasPartialData
                  ? Icons.info_outline
                  : Icons.cloud_off_outlined,
            ),
            title: Text(
              widget.hasPartialData
                  ? 'Aktualność części źródeł niepotwierdzona'
                  : 'Nie można sprawdzić aktualnych alertów',
            ),
            subtitle: Text(
              [
                if (widget.error != null) widget.error!,
                if (widget.hasSavedData) 'Wyświetlasz ostatni zapis.',
                if (widget.hasPartialData && items.isNotEmpty)
                  'Poniżej są dostępne komunikaty.',
                if (widget.error == null &&
                    !widget.hasSavedData &&
                    !widget.hasPartialData)
                  'Bieżące dane źródeł są niekompletne lub niedostępne.',
                if (widget.hasPartialData && items.isEmpty)
                  'Nie udało się potwierdzić, czy lista jest kompletna.',
              ].join(' '),
            ),
            trailing: IconButton(
              tooltip: 'Odśwież alerty',
              onPressed: widget.onRefresh,
              icon: const Icon(Icons.refresh),
            ),
          ),
        ),
      if (widget.checking) (_) => const LinearProgressIndicator(),
      if (widget.historyLimited && lifecycle != 'Aktywne')
        (_) => const Padding(
          padding: EdgeInsets.symmetric(vertical: 8),
          child: Text(
            'Widok krajowy zawiera ograniczoną historię komunikatów.',
          ),
        ),
      _filters,
      if (items.isNotEmpty)
        (context) => Padding(
          padding: const EdgeInsets.only(top: 16, bottom: 12),
          child: Text(
            'Komunikaty: ${items.length}'
            '${affectedProvinces.isEmpty ? '' : ' · Województwa: ${affectedProvinces.length}'}',
            style: theme.textTheme.labelLarge?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ),
    ];

    if (items.isEmpty && widget.current && !widget.checking) {
      entries.add(
        (context) => const Padding(
          padding: EdgeInsets.only(top: 14),
          child: Card(
            margin: EdgeInsets.zero,
            child: ListTile(
              contentPadding: EdgeInsets.symmetric(horizontal: 14, vertical: 8),
              leading: Icon(Icons.notifications_none_rounded),
              title: Text('Brak alertów dla wybranego widoku'),
              subtitle: Text('Zmień obszar, filtry albo wyszukiwane hasło.'),
            ),
          ),
        ),
      );
    } else {
      for (final section in sections) {
        entries.addAll(_sectionEntries(section, now));
      }
    }

    return RefreshIndicator(
      onRefresh: widget.onRefresh,
      child: ListView.builder(
        key: PageStorageKey('alerts-by-region-$_selectedRegion'),
        physics: const AlwaysScrollableScrollPhysics(),
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        padding: const EdgeInsets.fromLTRB(18, 10, 18, 24),
        itemCount: entries.length,
        itemBuilder: (context, index) => entries[index](context),
      ),
    );
  }
}
