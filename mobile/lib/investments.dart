import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:xml/xml.dart';
import 'package:proj4dart/proj4dart.dart' as proj;

const investmentLimit = 150;
const _crs = 'EPSG:4326';

Uri registryQuery(int year, List<double> bounds) {
  return Uri.https(
    'mapy.geoportal.gov.pl',
    '/wss/ext/GlownyUrzadNadzoruBudowlanego/RWDZ-WFS',
    {
      'SERVICE': 'WFS',
      'REQUEST': 'GetFeature',
      'VERSION': '1.0.0',
      'TYPENAME': 'pozwolenia_$year',
      'SRSNAME': _crs,
      'BBOX': '${bounds.join(',')},$_crs',
      'MAXFEATURES': '${investmentLimit + 1}',
    },
  );
}

Future<RegistryPage> loadRegistry(int year, List<double> bounds) async {
  final client = http.Client();
  try {
    Future<RegistryPage> read() async {
      final result = await client.send(
        http.Request('GET', registryQuery(year, bounds)),
      );
      if (result.statusCode != 200) throw const FormatException('WFS');
      final bytes = <int>[];
      await for (final chunk in result.stream) {
        if (bytes.length + chunk.length > 4000000) {
          throw const FormatException('Limit WFS');
        }
        bytes.addAll(chunk);
      }
      return compute(parseRegistry, utf8.decode(bytes));
    }

    return await read().timeout(const Duration(seconds: 20));
  } finally {
    client.close();
  }
}

class RegistryPage {
  final List<BuildingCase> records;
  final bool truncated;
  final int skipped;
  RegistryPage(this.records, this.truncated, this.skipped);
}

class BuildingCase {
  final String name, number, date, place, parcel, status, category, authority;
  final List<List<List<List<double>>>> polygons;
  BuildingCase(
    this.name,
    this.number,
    this.date,
    this.place,
    this.parcel,
    this.status,
    this.category,
    this.authority,
    this.polygons,
  );
  String get label => status.isEmpty ? 'Brak statusu' : status;
  String get group => switch (category) {
    'I' || 'XIII' => 'Mieszkania',
    'XXVI' => 'Sieci',
    'XXV' || 'XXVIII' => 'Transport',
    'XVIII' => 'Przemysł',
    _ => 'Inne',
  };
  String get searchText =>
      '$name $place $number $parcel $authority'.toLowerCase();
}

// GUGiK may return PUWG 1992 even when EPSG:4326 is requested.
final _puwg = proj.Projection.parse(
  '+proj=tmerc +lat_0=0 +lon_0=19 +k=0.9993 +x_0=500000 +y_0=-5300000 +ellps=GRS80 +units=m +no_defs',
);
List<double> _point(String pair, String crs) {
  final xy = pair.split(',');
  if (xy.length != 2) throw const FormatException();
  var p = proj.Point(x: double.parse(xy.first), y: double.parse(xy.last));
  if (crs == 'EPSG:2180') {
    p = _puwg.transform(proj.Projection.WGS84, p);
  } else if (crs != _crs) {
    throw const FormatException();
  }
  if (!(p.x >= 13 && p.x <= 25 && p.y >= 48 && p.y <= 56)) {
    throw const FormatException();
  }
  return [p.x, p.y];
}

RegistryPage parseRegistry(String xml) {
  if (xml.contains('<!DOCTYPE')) throw const FormatException();
  final root = XmlDocument.parse(xml).rootElement;
  if (root.name.local != 'FeatureCollection') throw const FormatException();
  final members = root
      .findElements('featureMember', namespaceUri: '*')
      .toList();
  if (members.isEmpty &&
      !root.descendants.whereType<XmlElement>().any(
        (e) => e.name.local == 'null' || e.name.local == 'Null',
      )) {
    throw const FormatException('Unexpected WFS response');
  }
  final rows = <BuildingCase>[];
  var skipped = 0;
  for (final member in members.take(investmentLimit)) {
    try {
      final item = member.childElements.first;
      String field(String key) =>
          item.getElement(key, namespaceUri: '*')?.innerText.trim() ?? '';
      final geometry = item.getElement('msGeometry', namespaceUri: '*');
      if (geometry == null) throw const FormatException();
      final polygons = geometry
          .findAllElements('Polygon', namespaceUri: '*')
          .map((polygon) {
            final crs =
                polygon.getAttribute('srsName') ??
                geometry
                    .getElement('MultiPolygon', namespaceUri: '*')
                    ?.getAttribute('srsName') ??
                '';
            final rings = polygon
                .findAllElements('coordinates', namespaceUri: '*')
                .map((ring) {
                  final points = ring.innerText
                      .trim()
                      .split(RegExp(r'\s+'))
                      .map((v) => _point(v, crs))
                      .toList();
                  if (points.length < 4 ||
                      !listEquals(points.first, points.last)) {
                    throw const FormatException();
                  }
                  return points;
                })
                .toList();
            if (rings.isEmpty) throw const FormatException();
            return rings;
          })
          .toList();
      if (polygons.isEmpty) throw const FormatException();
      final system = field('numer_ewidencyjny_system');
      final name = field('nazwa_zam_budowlanego');
      rows.add(
        BuildingCase(
          name.isEmpty ? 'Sprawa budowlana' : name,
          system.isEmpty ? field('numer_ewidencyjny_urzad') : system,
          field('data_wplywu_wniosku_do_urzedu').split(' ').first,
          [
            field('miasto'),
            field('cecha'),
            field('ulica_dalej'),
            field('ulica'),
            field('nr_domu'),
          ].where((s) => s.isNotEmpty).join(' '),
          [
            field('jednostki_numer'),
            field('obreb_numer'),
            field('numer_dzialki'),
          ].where((s) => s.isNotEmpty).join('.'),
          field('stan'),
          field('kategoria_txt'),
          field('nazwa_organu'),
          polygons,
        ),
      );
    } on FormatException {
      skipped++;
    }
  }
  if (rows.isEmpty && skipped > 0) {
    throw const FormatException('No supported geometry');
  }
  rows.sort((a, b) => b.date.compareTo(a.date));
  return RegistryPage(rows, members.length > investmentLimit, skipped);
}
