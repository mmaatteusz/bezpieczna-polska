import 'package:bezpieczna_polska/investments.dart';
import 'package:bezpieczna_polska/screens/investment_map.dart';
import 'package:flutter_test/flutter_test.dart';

BuildingCase sample(double x) =>
    BuildingCase('Sieć', '123', '', '', '', '', 'XXVI', '', [
      [
        [
          [x, 53.0],
          [x + 0.0001, 53.0],
          [x, 53.0001],
          [x, 53.0],
        ],
      ],
    ]);

void main() {
  test('Nearby markers split when zooming in and retain all cases', () {
    final a = sample(18), b = sample(18.001);
    expect(clusterCases([a, b], 14).single.rows, [a, b]);
    expect(clusterCases([a, b], 17), hasLength(2));
  });
  test('Cases on one parcel remain accessible at maximum zoom', () {
    final rows = [sample(18), sample(18), sample(18.04)];
    final groups = clusterCases(rows, 21);
    expect(groups, hasLength(2));
    expect(groups.first.rows, rows.take(2));
    expect(clusterCases([], 14), isEmpty);
  });
}
