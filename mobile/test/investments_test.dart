import 'package:bezpieczna_polska/investments.dart';
import 'package:flutter_test/flutter_test.dart';

const member = '''<gml:featureMember><ms:pozwolenia_2026>
<ms:msGeometry><gml:Polygon srsName="EPSG:2180"><gml:outerBoundaryIs>
<gml:LinearRing><gml:coordinates>435915.855743,585029.787104 435909.474827,585003.018975 435908.784657,585000.119995 435915.855743,585029.787104</gml:coordinates></gml:LinearRing>
</gml:outerBoundaryIs></gml:Polygon></ms:msGeometry>
<ms:miasto>Bydgoszcz</ms:miasto><ms:kategoria_txt>XXVI</ms:kategoria_txt>
<ms:nazwa_zam_budowlanego>Sieć</ms:nazwa_zam_budowlanego>
</ms:pozwolenia_2026></gml:featureMember>''';
String page(String data) =>
    '<wfs:FeatureCollection xmlns:wfs="urn:wfs" xmlns:gml="urn:gml" xmlns:ms="urn:ms">$data</wfs:FeatureCollection>';

void main() {
  test('Nested polygons inherit the projection from MultiPolygon', () {
    final data = member
        .replaceFirst(
          '<gml:Polygon srsName="EPSG:2180">',
          '<gml:MultiPolygon srsName="EPSG:2180"><gml:polygonMember><gml:Polygon>',
        )
        .replaceFirst(
          '</gml:Polygon>',
          '</gml:Polygon></gml:polygonMember></gml:MultiPolygon>',
        );
    expect(parseRegistry(page(data)).records.single.place, 'Bydgoszcz');
  });
  test('Query uses longitude first and requests overflow sentinel', () {
    final params = registryQuery(2026, [
      17.9,
      53.1,
      18.1,
      53.2,
    ]).queryParameters;
    expect(params['BBOX'], '17.9,53.1,18.1,53.2,EPSG:4326');
    expect(params['MAXFEATURES'], '151');
  });
  test('PUWG 1992 to GeoJSON, verified against PROJ', () {
    final row = parseRegistry(page(member)).records.single;
    final point = row.polygons.first.first.first;
    expect(point[0], closeTo(18.041986796, 0.000001));
    expect(point[1], closeTo(53.126725077, 0.000001));
    expect(row.label, 'Brak statusu');
    expect(row.group, 'Sieci');
  });
  test('Distinguishes empty WFS from failure and unknown projection', () {
    expect(
      parseRegistry(
        page('<gml:boundedBy><gml:null>missing</gml:null></gml:boundedBy>'),
      ).records,
      isEmpty,
    );
    expect(
      () => parseRegistry('<ServiceExceptionReport/>'),
      throwsFormatException,
    );
    expect(
      () => parseRegistry(page(member.replaceAll('2180', '9999'))),
      throwsFormatException,
    );
  });
  test('Reports partial results', () {
    final data = parseRegistry(page(member * 151));
    expect(data.truncated, isTrue);
    expect(data.records, hasLength(150));
  });
}
