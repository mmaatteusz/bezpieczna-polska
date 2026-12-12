import 'package:bezpieczna_polska/model.dart';
import 'package:bezpieczna_polska/screens/alerts_screen.dart';
import 'package:bezpieczna_polska/screens/dashboard_screen.dart';
import 'package:bezpieczna_polska/ui/safety_event_card.dart';
import 'package:bezpieczna_polska/ui/teryt_warning_scope.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'dashboard_situation_test.dart' show around, snapshot;
import 'start_alert_regression_test.dart' show warning;

SafetyEvent _ice(String id, String codes) => warning(
  id: id,
  title: 'IMGW: Oblodzenie — stopień 1',
  description: 'Treść testowa',
  sourceId: 'IMGW_METEO',
  sourceName: 'IMGW',
  validTo: '2099-12-01T10:00:00Z',
)..data['locationText'] = 'TERYT: $codes';

Future<void> _settleAreaNames(WidgetTester tester) async {
  await tester.pumpAndSettle();
  await tester.runAsync(() => Future<void>.delayed(Duration.zero));
  await tester.pumpAndSettle();
}

void main() {
  test(
    'equal text and dates do not erase different counties or instructions',
    () {
      final city = _ice('city', '0461');
      final county = _ice('county', '0403');
      final otherAdvice = _ice('other', '0461')
        ..data['instructions'] = ['Dodatkowe zalecenie'];
      final items = deduplicateSafetyEventsForDisplay([
        city,
        county,
        otherAdvice,
        _ice('copy', '0461'),
        _ice('shared', '0403, 0461'),
        _ice('reordered', '0461, 0403, 0461'),
      ]);
      expect(items.map((e) => e.id), ['city', 'county', 'other', 'shared']);
      expect(groupSafetyEventsForDashboard(items).single.count, 4);
    },
  );

  test('hydrological warnings for distinct basins keep the location text', () {
    SafetyEvent basin(String id, String area) =>
        warning(id: id, sourceId: 'IMGW_HYDRO', title: 'Wezbranie')
          ..data['locationText'] = area;
    final items = groupSafetyEventsForDashboard([
      basin('a', 'Zlewnia Brdy'),
      basin('b', 'Zlewnia Drwęcy'),
      basin('c', ' ZLEWNIA  BRDY '),
    ]);
    expect(items.single.events.map((e) => e.id), ['a', 'b']);
  });

  testWidgets(
    'a Start group opens its own reports without switching to the Alerts tab',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.runAsync(() async {
        await TerytWarningScope.loadNames;
      });
      final now = DateTime.now();
      final items = [_ice('city', '0461'), _ice('county', '0403')];
      String? opened;
      var alertTabOpens = 0;
      Future<void> start(List<SafetyEvent> events) => tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: DashboardScreen(
              snapshot: snapshot(now),
              events: events,
              localityAround: around(now, events: events),
              offlinePackage: null,
              online: true,
              loading: false,
              backgroundSync: false,
              region: '04',
              localityLabel: 'Bydgoszcz',
              error: null,
              onRefresh: () async {},
              onChooseLocality: () {},
              onOpenAlerts: () => alertTabOpens++,
              onOpenSecurityLevels: () {},
              onOpenEvent: (e) => opened = e.id,
            ),
          ),
        ),
      );
      await start([...items, _ice('duplicate', '0461')]);
      expect(find.text('Aktywne komunikaty: 2'), findsOneWidget);
      final group = find.text('Komunikaty w grupie: 2');
      expect(group, findsOneWidget);
      await tester.ensureVisible(group);
      await tester.pumpAndSettle();
      await tester.tap(group);
      await _settleAreaNames(tester);
      expect(opened, isNull);
      expect(alertTabOpens, 0);
      expect(find.byType(SafetyEventCard), findsNWidgets(2));
      expect(
        find.descendant(
          of: find.byType(SafetyEventCard),
          matching: find.text('Bydgoszcz'),
        ),
        findsOneWidget,
      );
      final county = find.text('powiat bydgoski');
      await tester.ensureVisible(county);
      await tester.pumpAndSettle();
      await tester.tap(county);
      await tester.pumpAndSettle();
      expect(opened, 'county');
      expect(find.byType(SafetyEventCard), findsNothing);
      expect(alertTabOpens, 0);
      await start([items.last]);
      await _settleAreaNames(tester);
      expect(group, findsNothing);
      expect(county, findsOneWidget);
      expect(find.text('Aktywne komunikaty: 1'), findsOneWidget);
      await start([
        ...items,
        for (final title in ['Wiatr', 'Mgła', 'Deszcz'])
          _ice(title, '0461')..data['title'] = title,
      ]);
      await _settleAreaNames(tester);
      expect(find.text('Aktywne komunikaty: 5'), findsOneWidget);
      final all = find.text('Zobacz wszystkie (5)');
      await tester.scrollUntilVisible(
        all,
        160,
        scrollable: find.byType(Scrollable).first,
      );
      expect(all, findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Alerts shows area names with an explicit fallback for unknown codes',
    (tester) async {
      await tester.runAsync(() async {
        await TerytWarningScope.loadNames;
      });
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: AlertsScreen(
              initialRegion: '04',
              events: [_ice('county', '0403, 0499')],
              onOpenEvent: (_) {},
              onRefresh: () async {},
            ),
          ),
        ),
      );
      await _settleAreaNames(tester);
      expect(find.text('powiat bydgoski, Kod TERYT 0499'), findsOneWidget);
    },
  );
}
