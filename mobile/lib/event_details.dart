import 'package:flutter/material.dart';

import 'map_layers.dart' show mapEventTerytCodes;
import 'model.dart';
import 'ui/safety_event_card.dart';
import 'ui/teryt_warning_scope.dart';

class EventDetailsPage extends StatefulWidget {
  final SafetyEvent event;
  final DataRepository repository;
  final Future<void> Function(String) openLink;
  const EventDetailsPage({
    super.key,
    required this.event,
    required this.repository,
    required this.openLink,
  });

  @override
  State<EventDetailsPage> createState() => _EventDetailsPageState();
}

class _EventDetailsPageState extends State<EventDetailsPage> {
  late Future<List<Map<String, dynamic>>> timeline;

  @override
  void initState() {
    super.initState();
    timeline = _loadTimeline();
  }

  Future<List<Map<String, dynamic>>> _loadTimeline() async {
    if (widget.repository.api.isEmpty) return const [];
    return widget.repository.eventTimeline(
      widget.event.incidentId ?? widget.event.id,
      incident: widget.event.incidentId != null,
    );
  }

  String _validityEnd(SafetyEvent event) =>
      safetyEventHasOpenEndedValidity(event)
      ? 'Obowiązuje do odwołania'
      : 'Do: ${stamp(event.data['validTo'])}';

  String fieldLabel(String field) => switch (field) {
    'CREATED' => 'Utworzono zapis',
    'title' => 'Tytuł',
    'description' => 'Treść',
    'lifecycle' => 'Stan komunikatu',
    'verification' => 'Weryfikacja',
    'validFrom' => 'Ważny od',
    'validTo' => 'Ważny do',
    'correction' => 'Korekta / sprostowanie',
    'regions' => 'Obszar',
    _ => field,
  };

  String changeValue(String field, dynamic value) {
    if (value == null) return 'brak';
    if (field == 'validFrom' || field == 'validTo') return stamp(value);
    if (field == 'regions' && value is List) {
      return value.map((r) => regions[r] ?? r.toString()).join(', ');
    }
    if (field == 'lifecycle') {
      return switch (value) {
        'ACTIVE' => 'aktywne',
        'SCHEDULED' => 'zaplanowane',
        'ENDED' => 'zakończone',
        'CANCELLED' => 'odwołane',
        'EXPIRED' => 'termin minął',
        _ => value.toString(),
      };
    }
    if (field == 'verification') {
      return switch (value) {
        'CONFIRMED' => 'potwierdzone',
        'PROBABLE' => 'prawdopodobne',
        'UNVERIFIED' => 'niezweryfikowane',
        'REFUTED' => 'zdementowane',
        'DISPUTED' => 'sporne',
        _ => value.toString(),
      };
    }
    final text = value.toString().replaceAll(RegExp(r'\s+'), ' ').trim();
    return text.length > 220 ? '${text.substring(0, 220)}…' : text;
  }

  @override
  Widget build(BuildContext context) {
    final e = widget.event;
    final instructions = e.instructions;
    final teryt = mapEventTerytCodes(e);
    final repository = widget.repository;
    final theme = Theme.of(context);
    final visual = safetyEventAppearance(context, e);
    return Scaffold(
      appBar: AppBar(title: const Text('Szczegóły komunikatu')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(18, 18, 18, 26),
        children: [
          Row(
            children: [
              Icon(visual.icon, size: 20, color: visual.accent),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '${visual.label} · ${safetySourceLabel(e)}',
                  style: theme.textTheme.labelLarge?.copyWith(
                    color: visual.accent,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(e.title, style: theme.textTheme.headlineLarge),
          const SizedBox(height: 8),
          Text(
            '${e.badge} · ${e.provenance}',
            style: theme.textTheme.labelSmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          if (e.sourceSummary case final summary?)
            Text(summary, style: theme.textTheme.bodySmall),
          if (e.hasConflictingReports)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                'Źródła różnią się stanem lub obszarem. Sprawdź każdy komunikat źródłowy.',
                style: theme.textTheme.bodyMedium,
              ),
            ),
          if (instructions.isNotEmpty) ...[
            const SizedBox(height: 16),
            Card(
              color: visual.fill,
              margin: EdgeInsets.zero,
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Zalecenia z komunikatu',
                      style: theme.textTheme.titleMedium,
                    ),
                    for (final instruction in instructions)
                      Padding(
                        padding: const EdgeInsets.only(top: 9),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Icon(
                              Icons.arrow_right_rounded,
                              size: 18,
                              color: visual.accent,
                            ),
                            const SizedBox(width: 6),
                            Expanded(child: SelectableText(instruction)),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ],
          const SizedBox(height: 16),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Zalecenia źródła',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  const SizedBox(height: 8),
                  if (e.reports.every((report) => report.instructions.isEmpty))
                    const Text('Źródło nie podało zaleceń.'),
                  for (final report in e.reports)
                    if (report.instructions.isNotEmpty) ...[
                      if (e.reports.length > 1)
                        Text(
                          report.sources
                              .map((source) => source['name'])
                              .join(', '),
                        ),
                      for (final instruction in report.instructions)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 6),
                          child: SelectableText('• $instruction'),
                        ),
                    ],
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          SelectableText(e.description),
          const SizedBox(height: 20),
          if (e.data['correction'] != null)
            Card(
              child: ListTile(
                leading: const Icon(Icons.fact_check_outlined),
                title: const Text('Korekta / sprostowanie'),
                subtitle: Text(e.data['correction'] as String),
              ),
            ),
          Text(
            'Publikacja: ${e.data['publishedAt'] == null ? (e.data['publicationDate'] ?? 'Nie podano') : stamp(e.data['publishedAt'])}',
          ),
          if (teryt.isEmpty && e.data['locationText'] != null)
            Text('Obszar według źródła: ${e.data['locationText']}'),
          Text('Pobrano: ${stamp(e.data['retrievedAt'])}'),
          Text('Od: ${stamp(e.data['validFrom'])}'),
          Text(_validityEnd(e)),
          if (teryt.isNotEmpty) ...[
            const SizedBox(height: 12),
            TerytWarningScope(
              codes: teryt,
              sourceText: e.data['locationText'] as String,
              region: repository.region,
              latitude: e.hasConflictingReports
                  ? null
                  : repository.primaryLocationLatitude,
              longitude: e.hasConflictingReports
                  ? null
                  : repository.primaryLocationLongitude,
            ),
          ],
          Text('Wersja: ${e.revision}'),
          const SizedBox(height: 12),
          if (e.sources.any(
            (s) => s['id'] == 'IMGW_METEO' || s['id'] == 'IMGW_HYDRO',
          ))
            const Padding(
              padding: EdgeInsets.only(bottom: 12),
              child: Text(
                'Źródłem pochodzenia danych jest Instytut Meteorologii i Gospodarki Wodnej – Państwowy Instytut Badawczy. Dane Instytutu Meteorologii i Gospodarki Wodnej – Państwowego Instytutu Badawczego zostały przetworzone.',
              ),
            ),
          ...e.sources.map(
            (s) => OutlinedButton.icon(
              onPressed: () => widget.openLink(s['url'] as String),
              icon: const Icon(Icons.open_in_new),
              label: Text(s['name'] as String),
            ),
          ),
          if (e.reports.length > 1) ...[
            const SizedBox(height: 16),
            const Text('Komunikaty źródłowe'),
            ...e.reports.map((report) {
              final reportTeryt = mapEventTerytCodes(report);
              return Card(
                child: ExpansionTile(
                  title: Text(report.sources.map((s) => s['name']).join(', ')),
                  subtitle: Text(
                    '${report.badge} • Publikacja: ${stamp(report.data['publishedAt'])}',
                  ),
                  childrenPadding: const EdgeInsets.all(16),
                  children: [
                    Text(report.title),
                    SelectableText(report.description),
                    if (reportTeryt.isEmpty)
                      Text(
                        'Obszar: ${report.data['locationText'] ?? report.areas.map((r) => regions[r] ?? r).join(', ')}',
                      ),
                    Text(
                      'Od: ${stamp(report.data['validFrom'])} • ${_validityEnd(report)}',
                    ),
                    if (reportTeryt.isNotEmpty)
                      TerytWarningScope(
                        codes: reportTeryt,
                        sourceText: report.data['locationText'] as String,
                        region: repository.region,
                      ),
                    if (report.data['correction'] != null)
                      Text('Sprostowanie: ${report.data['correction']}'),
                    ...report.sources.map(
                      (s) => TextButton(
                        onPressed: () => widget.openLink(s['url'] as String),
                        child: Text(s['name'] as String),
                      ),
                    ),
                  ],
                ),
              );
            }),
          ],
          const SizedBox(height: 20),
          Text(
            'Historia komunikatu',
            style: Theme.of(context).textTheme.titleLarge,
          ),
          const SizedBox(height: 8),
          FutureBuilder<List<Map<String, dynamic>>>(
            future: timeline,
            builder: (context, snapshot) {
              if (snapshot.connectionState == ConnectionState.waiting) {
                return const LinearProgressIndicator();
              }
              if (snapshot.hasError) {
                return Card(
                  child: ListTile(
                    leading: const Icon(Icons.history_toggle_off),
                    title: const Text('Historia chwilowo niedostępna'),
                    subtitle: Text(apiFailureMessage(snapshot.error!)),
                    trailing: IconButton(
                      tooltip: 'Ponów',
                      onPressed: () =>
                          setState(() => timeline = _loadTimeline()),
                      icon: const Icon(Icons.refresh),
                    ),
                  ),
                );
              }
              final rows = snapshot.data ?? const [];
              if (rows.isEmpty) {
                return const Text(
                  'Brak dodatkowych zapisanych rewizji tego komunikatu.',
                );
              }
              return Column(
                children: rows.reversed.map((row) {
                  final payload = Map<String, dynamic>.from(
                    row['payload'] as Map,
                  );
                  final revision = payload['revision'];
                  final lifecycle =
                      payload['lifecycle'] as String? ?? 'UNKNOWN';
                  final verification =
                      payload['verification'] as String? ?? 'UNVERIFIED';
                  final correction = payload['correction'] as String?;
                  final changes = (row['changes'] as List? ?? const [])
                      .whereType<Map>()
                      .map((raw) => Map<String, dynamic>.from(raw))
                      .toList();
                  return Card(
                    child: ExpansionTile(
                      leading: Icon(
                        correction != null || verification == 'REFUTED'
                            ? Icons.fact_check_outlined
                            : Icons.history,
                      ),
                      title: Text(
                        '${(payload['sources'] as List).map((s) => (s as Map)['name']).join(', ')} • Wersja $revision • $lifecycle',
                      ),
                      subtitle: Text(
                        '${stamp(row['recorded_at'])} • ${row['actor'] ?? 'system'}\n${row['reason']}',
                      ),
                      childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
                      children: [
                        if (changes.isEmpty)
                          const Align(
                            alignment: Alignment.centerLeft,
                            child: Text('Brak opisanych zmian pól.'),
                          ),
                        ...changes.map((change) {
                          final field = change['field']?.toString() ?? 'zmiana';
                          if (field == 'CREATED') {
                            return ListTile(
                              dense: true,
                              contentPadding: EdgeInsets.zero,
                              leading: const Icon(
                                Icons.add_circle_outline,
                                size: 20,
                              ),
                              title: Text(fieldLabel(field)),
                            );
                          }
                          return ListTile(
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            leading: const Icon(Icons.compare_arrows, size: 20),
                            title: Text(fieldLabel(field)),
                            subtitle: Text(
                              '${changeValue(field, change['from'])}\n→ ${changeValue(field, change['to'])}',
                            ),
                          );
                        }),
                        if (correction != null)
                          Align(
                            alignment: Alignment.centerLeft,
                            child: Text(
                              'Korekta: $correction',
                              style: Theme.of(context).textTheme.bodyMedium
                                  ?.copyWith(fontWeight: FontWeight.w700),
                            ),
                          ),
                      ],
                    ),
                  );
                }).toList(),
              );
            },
          ),
        ],
      ),
    );
  }
}
