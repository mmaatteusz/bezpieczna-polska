import 'package:bezpieczna_polska/event_details.dart';
import 'package:bezpieczna_polska/imgw_warning_areas.dart';
import 'package:bezpieczna_polska/model.dart';
import 'package:bezpieczna_polska/ui/teryt_warning_scope.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _scope = 'TERYT: 0201, 0403, 0403062, 0461, 0464, 0464, 0499, 08';

SafetyEvent _warning(String locationText) => SafetyEvent({
  'id': 'imgw-warning-test',
  'title': 'Ostrzeżenie IMGW',
  'description': 'Komunikat testowy',
  'eventType': 'WEATHER',
  'revision': 1,
  'regions': ['02', '04', '08'],
  'locationText': locationText,
  'validFrom': '2026-12-11T15:00:00Z',
  'validTo': '2026-12-12T07:00:00Z',
  'sources': [
    {
      'id': 'IMGW_METEO',
      'name': 'IMGW-PIB',
      'url': 'https://danepubliczne.imgw.pl',
      'tier': 1,
    },
  ],
});

Future<void> _openWarning(WidgetTester tester, String area) async {
  tester.view.physicalSize = const Size(640, 1400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  SharedPreferences.setMockInitialValues({
    'region': '04',
    'primary_location_label': 'Bydgoszcz',
    'primary_location_latitude': 53.1335,
    'primary_location_longitude': 17.9301,
  });
  final repository = DataRepository(
    await SharedPreferences.getInstance(),
    buildApi: '',
    client: MockClient((_) => throw StateError('Test ostrzeżenia offline')),
  );
  await tester.runAsync(() async {
    await TerytWarningScope.loadNames;
    await ImgwWarningAreas.load;
  });
  await tester.pumpWidget(
    MaterialApp(
      home: EventDetailsPage(
        event: _warning(area),
        repository: repository,
        openLink: (_) async {},
      ),
    ),
  );
  await tester.runAsync(() => Future<void>.delayed(Duration.zero));
  await tester.pump();
  await tester.runAsync(() => Future<void>.delayed(Duration.zero));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('Szczegóły alertu rozwijają grupy TERC i zachowują dane źródła', (
    tester,
  ) async {
    await _openWarning(tester, _scope);
    expect(find.text('Obejmuje Twoją zapisaną lokalizację'), findsOneWidget);
    expect(find.text('Kujawsko-pomorskie (5)'), findsOneWidget);
    expect(find.text('Pozostałe województwa (2)'), findsOneWidget);
    expect(find.text(_scope), findsNothing);

    await tester.tap(find.text('Pokaż wszystkie obszary'));
    await tester.pumpAndSettle();
    expect(find.text('Bydgoszcz'), findsOneWidget);
    expect(find.text('powiat bydgoski'), findsOneWidget);
    expect(find.text('Włocławek'), findsOneWidget);
    expect(
      find.text('gmina wiejska Osielsko · powiat bydgoski'),
      findsOneWidget,
    );
    expect(find.text('Kod TERYT 0499'), findsOneWidget);
    expect(find.text('powiat bolesławiecki'), findsOneWidget);
    expect(find.text('Lubuskie · całe województwo'), findsOneWidget);

    await tester.tap(find.text('Pokaż wszystkie obszary'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Dane źródłowe'));
    await tester.pumpAndSettle();
    expect(find.text(_scope), findsOneWidget);
  });

  testWidgets('Powiat bydgoski nie dopasowuje lokalizacji w Bydgoszczy', (
    tester,
  ) async {
    await _openWarning(tester, 'TERYT: 0403');
    expect(find.text('powiat bydgoski'), findsOneWidget);
    expect(find.text('Obejmuje Twoją zapisaną lokalizację'), findsNothing);
  });
}
