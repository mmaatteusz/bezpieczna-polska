import 'package:bezpieczna_polska/neptun_history_replay.dart';
import 'package:bezpieczna_polska/neptun_warnings.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maplibre_gl/maplibre_gl.dart';

void main() {
  test('archival direction follows chronologically distinct observations', () {
    final earlier = DateTime.utc(2025, 1, 1);
    final later = earlier.add(const Duration(hours: 1));
    final from = NeptunHistoryObservation(const LatLng(0, 0), earlier, 20);
    final east = NeptunHistoryObservation(const LatLng(0, 1), later, 20);
    final west = NeptunHistoryObservation(const LatLng(0, -1), later, 20);
    final repeated = NeptunHistoryObservation(const LatLng(0, 0), later, 20);
    expect(east.directionFrom(from), closeTo(90, 0.001));
    expect(west.directionFrom(from), closeTo(270, 0.001));
    expect(repeated.directionFrom(from), isNull);
    expect(from.directionFrom(east), isNull);
  });

  test('empty official layer distinguishes cache and source freshness', () {
    String status(bool hasData, bool online, bool fresh) => neptunWarningStatus(
      hasData: hasData,
      online: online,
      fresh: fresh,
      active: 0,
    );
    expect(status(false, false, false), 'Brak aktualnych danych');
    expect(status(true, false, false), 'Ostatnia zapisana kopia');
    expect(status(true, true, false), 'Aktualność danych niepotwierdzona');
    expect(
      status(true, true, true),
      'Brak aktywnych ostrzeżeń w warstwie mapy',
    );
  });
}
