import 'package:bezpieczna_polska/model.dart';
import 'package:bezpieczna_polska/screens/investment_map.dart';
import 'package:bezpieczna_polska/screens/more_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('More offers investments without starting the map', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final repository = DataRepository(await SharedPreferences.getInstance());
    addTearDown(repository.client.close);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: MoreScreen(
            repository: repository,
            snapshot: null,
            online: false,
            region: '04',
            openLink: (_) async {},
            call112: () async {},
          ),
        ),
      ),
    );
    expect(find.text('Mapa inwestycji'), findsOneWidget);
    expect(find.byType(InvestmentMap), findsNothing);
    expect(find.text('Schronienia'), findsOneWidget);
  });
}
