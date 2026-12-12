import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../imgw_warning_areas.dart';
import '../model.dart';

class TerytAreaPreview extends StatelessWidget {
  const TerytAreaPreview({
    super.key,
    required this.codes,
    required this.builder,
  });

  final List<String> codes;
  final Widget Function(String) builder;

  @override
  Widget build(BuildContext context) => FutureBuilder<Map<String, String>>(
    future: TerytWarningScope.loadNames,
    builder: (context, snapshot) {
      final names = snapshot.data ?? const <String, String>{};
      final labels = [
        for (final code in codes.take(3)) _areaName(code, names),
        if (codes.length > 3) '+${codes.length - 3}',
      ];
      return builder(labels.join(', '));
    },
  );
}

String _areaName(String code, Map<String, String> names) =>
    names[code] ?? regions[code] ?? 'Kod TERYT $code';

class TerytWarningScope extends StatelessWidget {
  const TerytWarningScope({
    super.key,
    required this.codes,
    required this.sourceText,
    required this.region,
    this.latitude,
    this.longitude,
  }) : assert(codes.length > 0);

  final List<String> codes;
  final String sourceText;
  final String region;
  final double? latitude;
  final double? longitude;

  static final loadNames = rootBundle.loadStructuredData(
    'assets/poland_terc.json',
    (raw) async =>
        (jsonDecode(raw) as Map<String, dynamic>).cast<String, String>(),
  );

  String _regionName(String code) => regions[code] ?? 'Nieznane województwo';

  String _groupLabel(String code, List<String> areas) =>
      regions.containsKey(code) && areas.contains(code)
      ? '${_regionName(code)} · całe województwo'
      : '${_regionName(code)} (${areas.length})';

  String _preview(
    String regionCode,
    List<String> areas,
    Map<String, String> names,
  ) {
    final labels = areas
        .where((code) => code != regionCode || !regions.containsKey(code))
        .map((code) => _areaName(code, names))
        .toList();
    final remaining = labels.length - 3;
    return [...labels.take(3), if (remaining > 0) '+$remaining'].join(', ');
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<Map<String, String>>(
    future: loadNames,
    builder: (context, snapshot) {
      if (snapshot.connectionState == ConnectionState.waiting) {
        return const LinearProgressIndicator();
      }
      final names = snapshot.data ?? const <String, String>{};
      final grouped = <String, List<String>>{};
      for (final code in codes.toSet().toList()..sort()) {
        grouped.putIfAbsent(code.substring(0, 2), () => []).add(code);
      }
      final latitude = this.latitude;
      final longitude = this.longitude;
      final canCheckPosition =
          latitude != null &&
          longitude != null &&
          codes.any((code) => code.length == 2 || code.length == 4);
      return FutureBuilder<ImgwWarningAreas>(
        future: canCheckPosition ? ImgwWarningAreas.load : null,
        builder: (context, boundaries) {
          final localCode =
              latitude != null && longitude != null && names.isNotEmpty
              ? boundaries.data?.containingLocation(
                  latitude: latitude,
                  longitude: longitude,
                  codes: codes.where(names.containsKey),
                )
              : null;
          final preferredRegion = localCode?.substring(0, 2) ?? region;
          final firstRegion = grouped.containsKey(preferredRegion)
              ? preferredRegion
              : grouped.keys.first;
          final orderedRegions = [
            firstRegion,
            ...grouped.keys.where((code) => code != firstRegion),
          ];
          final firstAreas = grouped[firstRegion]!;
          final firstPreviewCodes = [
            ?localCode,
            ...firstAreas.where((code) => code != localCode),
          ];
          final preview = _preview(firstRegion, firstPreviewCodes, names);
          final otherRegions = grouped.length - 1;
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Card(
                margin: EdgeInsets.zero,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 14, 16, 0),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Obszar komunikatu',
                            style: Theme.of(context).textTheme.titleMedium,
                          ),
                          if (localCode != null)
                            const Padding(
                              padding: EdgeInsets.only(top: 6),
                              child: Text(
                                'Obejmuje Twoją zapisaną lokalizację',
                              ),
                            ),
                          const SizedBox(height: 8),
                          Text(_groupLabel(firstRegion, firstAreas)),
                          if (preview.isNotEmpty) Text(preview),
                          if (otherRegions > 0)
                            Text('Pozostałe województwa ($otherRegions)'),
                        ],
                      ),
                    ),
                    ExpansionTile(
                      title: const Text('Pokaż wszystkie obszary'),
                      childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                      expandedCrossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        for (final regionCode in orderedRegions)
                          Padding(
                            padding: const EdgeInsets.only(top: 8, bottom: 8),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  _groupLabel(regionCode, grouped[regionCode]!),
                                  style: Theme.of(context).textTheme.titleSmall,
                                ),
                                for (final code in grouped[regionCode]!)
                                  if (code != regionCode ||
                                      !regions.containsKey(code))
                                    Text(
                                      code.length == 7 &&
                                              names.containsKey(code)
                                          ? '${_areaName(code, names)} · ${_areaName(code.substring(0, 4), names)}'
                                          : _areaName(code, names),
                                    ),
                              ],
                            ),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
              ExpansionTile(
                title: const Text('Dane źródłowe'),
                childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                expandedAlignment: Alignment.centerLeft,
                children: [SelectableText(sourceText)],
              ),
            ],
          );
        },
      );
    },
  );
}
