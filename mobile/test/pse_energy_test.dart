import 'dart:convert';

import 'package:bezpieczna_polska/pse_energy.dart';
import 'package:bezpieczna_polska/screens/energy_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

const _flows = {
  'SE': 200,
  'LT': 50,
  'DE': 1500,
  'UA': -200,
  'CZ': -800,
  'SK': 0,
};

Map<String, dynamic> _payload(
  DateTime time, {
  Map<String, int> flows = _flows,
}) => {
  'status': '0',
  'timestamp': time.millisecondsSinceEpoch,
  'data': {
    'podsumowanie': {
      'generacja': 24000,
      'zapotrzebowanie': 24750,
      'cieplne': 17500,
      'ladowewiatrowe': 5000,
      'morskiewiatrowe': 750,
      'wiatrowe': 5750,
      'PV': 550,
      'wodne': 200,
    },
    'przesyly': [
      for (final entry in flows.entries)
        {'id': entry.key, 'wartosc': entry.value, 'wartosc_plan': 7777},
    ],
  },
};

void main() {
  final now = DateTime.utc(2026, 12, 10, 7);

  test(
    'uses measured MW and avoids counting the aggregate wind field twice',
    () {
      final reading = PseEnergyReading.parse(_payload(now), now: now);
      expect(reading.measuredAt, now);
      expect(reading.generationMw, 24000);
      expect(reading.demandMw, 24750);
      expect(reading.mix[GenerationSource.onshore], 5000);
      expect(reading.mix[GenerationSource.offshore], 750);
      expect(reading.mix[GenerationSource.otherRenewable], isNull);
      expect(reading.flows[EnergyNeighbour.germany], 1500);
      expect(reading.flows[EnergyNeighbour.ukraine], -200);
      expect(reading.flows[EnergyNeighbour.slovakia], 0);
      expect(reading.importedMw, 1750);
      expect(reading.exportedMw, 1000);
    },
  );

  test('partial and old readings cannot imply a full fresh balance', () {
    final old = now.subtract(const Duration(minutes: 6));
    final reading = PseEnergyReading.parse(
      _payload(old, flows: {'CZ': -800, 'SK': 0}),
      now: now,
    );
    expect(reading.flows[EnergyNeighbour.germany], isNull);
    expect(reading.importedMw, isNull);
    expect(reading.exportedMw, isNull);
    expect(reading.isFreshAt(now), isFalse);
    expect(
      () => PseEnergyReading.parse({'status': '1'}, now: now),
      throwsFormatException,
    );
    expect(
      () => PseEnergyReading.parse(
        _payload(now.add(const Duration(minutes: 3))),
        now: now,
      ),
      throwsFormatException,
    );
  });

  testWidgets(
    'loads on entry and keeps the last reading after an upstream failure',
    (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      var requests = 0;
      final client = MockClient((request) async {
        expect(
          request.url.toString(),
          'https://www.pse.pl/transmissionMapService',
        );
        expect(request.method, 'GET');
        if (++requests > 1) return http.Response('', 503);
        return http.Response(jsonEncode(_payload(DateTime.now())), 200);
      });
      addTearDown(client.close);
      Future<void> show({required bool active}) => tester.pumpWidget(
        MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: const TextScaler.linear(2)),
            child: child!,
          ),
          home: Scaffold(
            body: EnergyScreen(
              client: client,
              active: active,
              openLink: (_) async {},
            ),
          ),
        ),
      );
      await show(active: false);
      await tester.pumpAndSettle();
      expect(requests, 0);
      await show(active: true);
      await tester.pumpAndSettle();
      expect(requests, 1);
      expect(find.text('24\u202f000 MW'), findsOneWidget);
      await tester.tap(find.byTooltip('Odśwież dane PSE'));
      await tester.pumpAndSettle();
      expect(requests, 2);
      expect(
        find.text('Brak nowego odczytu. Wyświetlamy ostatnie dane.'),
        findsOneWidget,
      );
      await tester.scrollUntilVisible(find.text('24\u202f000 MW'), 100);
      await tester.scrollUntilVisible(find.text('Saldo · import'), 140);
      expect(find.text('750 MW'), findsWidgets);
      await tester.scrollUntilVisible(find.text('Niemcy · Import'), 180);
      expect(find.text('Ukraina · Eksport'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );
}
