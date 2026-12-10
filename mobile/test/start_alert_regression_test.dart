import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:bezpieczna_polska/model.dart';
import 'package:bezpieczna_polska/screens/alerts_screen.dart';
import 'package:bezpieczna_polska/ui/safety_event_card.dart';

SafetyEvent warning({
  required String id,
  String title = 'Silne burze',
  String description = 'Możliwe silne porywy wiatru i intensywne opady.',
  String validTo = '2026-09-26T18:00:00Z',
  List<String> regions = const ['04'],
  String sourceId = 'RSO',
  String sourceName = 'Regionalny System Ostrzegania',
}) => SafetyEvent({
  'id': id,
  'title': title,
  'description': description,
  'revision': 1,
  'regions': regions,
  'sources': [
    {
      'id': sourceId,
      'name': sourceName,
      'url': 'https://example.org/warning',
      'tier': 1,
    },
  ],
  'lifecycle': 'ACTIVE',
  'messageContext': 'ACTUAL',
  'verification': 'CONFIRMED',
  'severity': 'HIGH',
  'officialWarning': true,
  'validFrom': '2026-09-25T12:00:00Z',
  'validTo': validTo,
  'publishedAt': '2026-09-25T11:55:00Z',
});

void main() {
  testWidgets('similar RSO notices expand to their original reports', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final notices = [
      for (final (index, title) in [
        'Uwaga SMOG',
        'UWAGA "SMOG"',
        'UWAGA SMOG !!!',
        'UWAGA SMOG !!!',
      ].indexed)
        warning(
          id: 'notice-$index',
          title: title,
          description: 'Treść komunikatu $index',
          validTo: '2099-12-31T23:59:00Z',
        )..data.addAll({'severity': 'NORMAL', 'officialWarning': false}),
      warning(
        id: 'another-date',
        title: 'Uwaga SMOG',
        validTo: '2099-12-30T23:59:00Z',
      )..data.addAll({'severity': 'NORMAL', 'officialWarning': false}),
      warning(
        id: 'high-warning',
        title: 'Uwaga SMOG',
        validTo: '2099-12-31T23:59:00Z',
      ),
    ];
    String? opened;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AlertsScreen(
            initialRegion: '04',
            events: notices,
            onOpenEvent: (event) => opened = event.id,
            onRefresh: () async {},
          ),
        ),
      ),
    );

    final group = find.textContaining('Komunikaty: 6\nRóżne terminy');
    final second = find.byKey(const ValueKey('alert-card-04-notice-1'));
    expect(group, findsOneWidget);
    expect(find.byType(SafetyEventCard), findsNothing);
    expect(second, findsNothing);
    await tester.tap(group);
    await tester.pumpAndSettle();
    expect(find.byType(SafetyEventCard), findsNWidgets(6));
    expect(find.text('Treść komunikatu 1'), findsOneWidget);
    await tester.tap(second);
    expect(opened, 'notice-1');
  });

  testWidgets('weather groups preserve sources, coverage and validity', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final warnings = [
      warning(
        id: 'rso-1',
        title: 'Opady marznące/1',
        validTo: '2099-12-29T23:59:00Z',
      ),
      warning(
        id: 'rso-2',
        title: 'Opady marznące/1 (13 powiatów)',
        validTo: '2099-12-30T23:59:00Z',
      ),
      warning(
        id: 'imgw-1',
        title: 'IMGW: Opady marznące — stopień 1',
        validTo: '2099-12-31T23:59:00Z',
        sourceId: 'IMGW_METEO',
        sourceName: 'IMGW-PIB',
        regions: ['04', '14'],
      ),
      warning(
          id: 'imgw-future',
          title: 'IMGW: Opady marznące — stopień 1',
          validTo: '2099-12-31T23:59:00Z',
          sourceId: 'IMGW_METEO',
        )
        ..data.addAll({
          'lifecycle': 'SCHEDULED',
          'validFrom': '2099-12-31T12:00:00Z',
        }),
    ];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AlertsScreen(
            initialRegion: '04',
            events: warnings,
            onOpenEvent: (_) {},
            onRefresh: () async {},
          ),
        ),
      ),
    );
    final group = find.textContaining(
      'Wysokie · Komunikaty: 4\nRóżne terminy · Nadchodzące: 1',
    );
    final upcoming = find.byKey(const ValueKey('alert-card-04-imgw-future'));
    expect(group, findsOneWidget);
    expect(find.text('Opady marznące'), findsOneWidget);
    expect(upcoming, findsNothing);
    await tester.tap(group);
    await tester.pumpAndSettle();
    expect(upcoming, findsOneWidget);
    expect(find.byKey(const ValueKey('alert-card-04-imgw-1')), findsOneWidget);
    expect(find.text('Kujawsko-pomorskie, Mazowieckie'), findsOneWidget);
    expect(find.text('IMGW-PIB'), findsOneWidget);
  });

  testWidgets('Alerts shows unavailability before using a saved empty result', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AlertsScreen(
            initialRegion: 'PL',
            events: const [],
            current: false,
            hasSavedData: true,
            error: apiFailureMessage(const ApiFailure(ApiFailureKind.timeout)),
            onOpenEvent: (_) {},
            onRefresh: () async {},
          ),
        ),
      ),
    );
    expect(find.text('Nie można sprawdzić aktualnych alertów'), findsOneWidget);
    expect(
      find.textContaining('Serwer nie odpowiedział na czas.'),
      findsOneWidget,
    );
    expect(find.textContaining('Wyświetlasz ostatni zapis.'), findsOneWidget);
    expect(find.text('Brak alertów dla wybranego widoku'), findsNothing);
  });

  test('Alerts assigns single-region warnings to their voivodeship', () {
    expect(alertRegionBucketForDisplay(const ['04']), '04');
    expect(alertRegionBucketForDisplay(const ['14']), '14');
    expect(
      alertRegionCodesForDisplay(const ['14', '04', '14', 'UNKNOWN']),
      const ['04', '14'],
    );
  });

  test('Alerts keeps multi-region warnings in one shared bucket', () {
    final first = alertRegionBucketForDisplay(const ['04', '14']);
    final second = alertRegionBucketForDisplay(const ['14', '04', '30']);

    expect(first, second);
    expect(first, isNot('04'));
    expect(first, isNot('14'));
    expect(first, isNot('PL'));
  });

  test(
    'RCB highlights publication and content revisions rather than retrieval',
    () {
      final now = DateTime(2026, 11, 20, 14);
      final event = warning(id: 'rcb', sourceId: 'RCB');
      event.data.addAll({
        'lifecycle': 'UNKNOWN',
        'publishedAt': null,
        'publicationDate': '2026-11-20',
        'validTo': null,
        'retrievedAt': now.toIso8601String(),
      });
      expect(safetyEventTimeLabel(event, now), 'Publikacja 20.11.2026');
      expect(safetyEventNews(event, {}, now)?.label, 'Nowe');
      expect(safetyEventNews(event, {'rcb': 1}, now), isNull);

      event.data['publicationDate'] = '2026-11-17';
      expect(safetyEventNews(event, {}, now), isNull);
      event.data['revision'] = 2;
      expect(safetyEventNews(event, {'rcb': 1}, now)?.label, 'Aktualizacja');
      expect(safetyEventNews(event, {'rcb': 2}, now), isNull);
      event.data['lifecycle'] = 'CANCELLED';
      expect(safetyEventNews(event, {'rcb': 1}, now), isNull);
    },
  );

  test(
    'an RCB cancellation copied by RSO is historical before its display end',
    () {
      final event = warning(
        id: 'rsocancel',
        title: 'ALERT RCB / SPO-13',
        description: 'UWAGA! Odwołano zagrożenie atakiem z powietrza.',
        validTo: '2099-01-01T00:00:00Z',
      );
      expect(event.badge, 'ZAKOŃCZONE');
      expect(safetyEventIsHistorical(event), isTrue);
      expect(safetyEventIsActive(event), isFalse);

      event.data['description'] =
          'UWAGA! Oczekuj informacji o odwołaniu zagrożenia.';
      expect(safetyEventIsActive(event), isTrue);
    },
  );

  testWidgets(
    'new RCB alert across provinces appears once and stays listed after opening',
    (tester) async {
      tester.view.physicalSize = const Size(390, 1200);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final current = warning(
        id: 'new-rcb',
        title: 'Nowy alert RCB',
        validTo: '2099-01-01T00:00:00Z',
        regions: const ['06', '18'],
        sourceId: 'RCB',
      );
      current.data['publishedAt'] = DateTime.now()
          .subtract(const Duration(minutes: 10))
          .toIso8601String();
      final older = warning(
        id: 'old-rcb',
        title: 'Starszy alert RCB',
        validTo: '2099-01-01T00:00:00Z',
        regions: const ['06', '18'],
        sourceId: 'RCB',
      );
      final read = <String, int>{};
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, state) => AlertsScreen(
                initialRegion: 'PL',
                events: [older, current],
                readRevisions: read,
                onOpenEvent: (e) => state(() => read[e.id] = e.revision),
                onRefresh: () async {},
              ),
            ),
          ),
        ),
      );

      expect(find.text('Nowe komunikaty'), findsOneWidget);
      expect(find.text('Nowy alert RCB'), findsOneWidget);
      expect(find.textContaining('Nowe ·'), findsOneWidget);
      expect(
        tester.getTopLeft(find.text('Nowy alert RCB')).dy,
        lessThan(tester.getTopLeft(find.text('Starszy alert RCB')).dy),
      );
      await tester.tap(find.text('Nowy alert RCB'));
      await tester.pumpAndSettle();
      expect(find.text('Nowe komunikaty'), findsNothing);
      expect(find.text('Nowy alert RCB'), findsOneWidget);
      expect(find.text('Kilka województw'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Alerts renders voivodeship sections without duplicating multi-region cards',
    (tester) async {
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 1;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final events = [
        warning(
          id: 'kp',
          title: 'Alert kujawsko-pomorski',
          validTo: '2099-01-01T00:00:00Z',
          regions: const ['04'],
        ),
        warning(
          id: 'maz',
          title: 'Alert mazowiecki',
          validTo: '2099-01-01T00:00:00Z',
          regions: const ['14'],
        ),
        warning(
          id: 'multi',
          title: 'Alert wieloregionalny',
          validTo: '2099-01-01T00:00:00Z',
          regions: const ['04', '14', '30'],
        ),
      ];

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: AlertsScreen(
              events: events,
              onOpenEvent: (_) {},
              onRefresh: () async {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final nationwide = find.byKey(const ValueKey('alerts-pick-PL'));
      expect(tester.widget<ListTile>(nationwide).trailing, isA<Text>());
      expect((tester.widget<ListTile>(nationwide).trailing! as Text).data, '3');
      final kujawsko = find.byKey(const ValueKey('alerts-pick-04'));
      expect((tester.widget<ListTile>(kujawsko).trailing! as Text).data, '2');
      await tester.tap(nationwide);
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('alert-region-04')), findsOneWidget);
      expect(find.byKey(const ValueKey('alert-region-14')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('alert-region-__MULTI_REGION__')),
        findsOneWidget,
      );
      expect(find.text('Alert kujawsko-pomorski'), findsNothing);
      expect(find.text('Alert mazowiecki'), findsNothing);
      await tester.tap(find.byKey(const ValueKey('alert-region-04')));
      await tester.tap(find.byKey(const ValueKey('alert-region-14')));
      await tester.pumpAndSettle();
      expect(find.text('Alert kujawsko-pomorski'), findsOneWidget);
      expect(find.text('Alert mazowiecki'), findsOneWidget);
      expect(find.text('Alert wieloregionalny'), findsOneWidget);
      expect(find.byType(ErrorWidget), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  test('Start display collapses semantic duplicates with different ids', () {
    final duplicates = List.generate(
      5,
      (index) => warning(id: 'warning-$index'),
    );

    final result = deduplicateSafetyEventsForDisplay(duplicates);

    expect(result, hasLength(1));
    expect(result.single.id, 'warning-0');
  });

  test('Start display keeps genuinely different warnings', () {
    final result = deduplicateSafetyEventsForDisplay([
      warning(id: 'warning-1'),
      warning(
        id: 'warning-2',
        title: 'Silny wiatr',
        description: 'Możliwe porywy przekraczające 90 km/h.',
      ),
    ]);

    expect(result, hasLength(2));
  });

  test('Start groups overlapping IMGW hydro warnings with the same hazard', () {
    final result = groupSafetyEventsForDashboard([
      warning(
        id: 'hydro-1',
        title: 'IMGW: Susza hydrologiczna',
        description: 'Niskie przepływy na odcinku Wisły.',
        validTo: '99999-12-31T23:59:59Z',
        regions: const ['04'],
        sourceId: 'IMGW_HYDRO',
        sourceName: 'IMGW-PIB — ostrzeżenia hydrologiczne',
      ),
      warning(
        id: 'hydro-2',
        title: 'IMGW: Susza hydrologiczna',
        description: 'Niskie przepływy w zlewni Wisły.',
        validTo: '99999-12-31T23:59:59Z',
        regions: const ['04', '14'],
        sourceId: 'IMGW_HYDRO',
        sourceName: 'IMGW-PIB — ostrzeżenia hydrologiczne',
      ),
      warning(
        id: 'hydro-3',
        title: 'IMGW: Susza hydrologiczna',
        description: 'Niskie przepływy w zlewni Wełny.',
        validTo: '99999-12-31T23:59:59Z',
        regions: const ['04', '30'],
        sourceId: 'IMGW_HYDRO',
        sourceName: 'IMGW-PIB — ostrzeżenia hydrologiczne',
      ),
    ]);

    expect(result, hasLength(1));
    expect(result.single.count, 3);
    expect(result.single.areas, ['04', '14', '30']);
    expect(result.single.primary.id, 'hydro-1');
  });

  test('Start does not group same IMGW title for disjoint regions', () {
    final result = groupSafetyEventsForDashboard([
      warning(
        id: 'hydro-1',
        title: 'IMGW: Susza hydrologiczna',
        validTo: '99999-12-31T23:59:59Z',
        regions: const ['04'],
        sourceId: 'IMGW_HYDRO',
        sourceName: 'IMGW-PIB — ostrzeżenia hydrologiczne',
      ),
      warning(
        id: 'hydro-2',
        title: 'IMGW: Susza hydrologiczna',
        description: 'Inna zlewnia.',
        validTo: '99999-12-31T23:59:59Z',
        regions: const ['18'],
        sourceId: 'IMGW_HYDRO',
        sourceName: 'IMGW-PIB — ostrzeżenia hydrologiczne',
      ),
    ]);

    expect(result, hasLength(2));
  });

  test(
    'Start keeps non-IMGW warnings separate unless they are exact duplicates',
    () {
      final result = groupSafetyEventsForDashboard([
        warning(
          id: 'rso-1',
          title: 'Ostrzeżenie',
          description: 'Pierwszy komunikat.',
        ),
        warning(
          id: 'rso-2',
          title: 'Ostrzeżenie',
          description: 'Drugi komunikat.',
        ),
      ]);

      expect(result, hasLength(2));
    },
  );

  test('far-future sentinel validity is treated as open ended', () {
    final event = warning(id: 'sentinel', validTo: '99999-12-31T23:59:59Z');

    expect(safetyEventHasOpenEndedValidity(event), isTrue);
    expect(
      safetyEventTimeLabel(event, DateTime.utc(2026, 9, 25)),
      'Obowiązuje do odwołania',
    );
  });

  test('fractional seconds in validity time keep the real end date', () {
    final event = warning(
      id: 'fractional-end',
      validTo: '2026-09-26T18:00:00.456789Z',
    );

    expect(safetyEventHasOpenEndedValidity(event), isFalse);
    expect(
      safetyEventTimeLabel(event, DateTime.utc(2026, 9, 25)),
      startsWith('Ważne do '),
    );
  });

  testWidgets('search stays applied when alert filters are collapsed', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AlertsScreen(
            initialRegion: '04',
            events: [
              warning(id: 'storm', validTo: '2099-09-26T18:00:00Z'),
              warning(
                id: 'heat',
                title: 'Upał',
                validTo: '2099-09-26T18:00:00Z',
              ),
            ],
            onOpenEvent: (_) {},
            onRefresh: () async {},
          ),
        ),
      ),
    );
    final filters = find.text('Filtry i wyszukiwanie');
    await tester.tap(filters);
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'silne burze');
    await tester.tap(filters);
    await tester.pumpAndSettle();

    expect(find.text('Silne burze'), findsOneWidget);
    expect(find.text('Upał'), findsNothing);

    await tester.tap(filters);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Wyczyść wyszukiwanie'));
    await tester.tap(filters);
    await tester.pumpAndSettle();
    expect(find.text('Upał'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('warning card never exposes technical year 99999', (
    tester,
  ) async {
    final event = warning(
      id: 'sentinel-card',
      validTo: '99999-12-31T23:59:59Z',
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SafetyEventCard(event: event, onTap: () {}),
        ),
      ),
    );

    expect(find.text('Obowiązuje do odwołania'), findsOneWidget);
    expect(find.textContaining('99999'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('malformed alert card falls back instead of red ErrorWidget', (
    tester,
  ) async {
    final event = warning(
      id: 'malformed-card',
      validTo: '2099-01-01T00:00:00Z',
    );
    event.data['regions'] = null;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SafetyEventCard(event: event, onTap: () {}),
        ),
      ),
    );

    expect(
      find.text('Nie udało się wyświetlić szczegółów komunikatu'),
      findsOneWidget,
    );
    expect(find.byType(ErrorWidget), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Alerts keeps long scrolling lists stable', (tester) async {
    final events = List.generate(
      80,
      (index) => warning(
        id: 'scroll-$index',
        title: 'Alert przewijania $index',
        description: 'Treść testowa $index',
        validTo: '2099-01-01T00:00:00Z',
      ),
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AlertsScreen(
            initialRegion: '04',
            events: events,
            onOpenEvent: (_) {},
            onRefresh: () async {},
          ),
        ),
      ),
    );

    final list = find.byType(ListView);
    expect(list, findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('Alert przewijania 79'),
      500,
      scrollable: find.descendant(of: list, matching: find.byType(Scrollable)),
    );
    await tester.pumpAndSettle();

    expect(find.text('Alert przewijania 79'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('alerts-change-region')).hitTestable(),
      findsOneWidget,
    );
    expect(find.byType(ErrorWidget), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
