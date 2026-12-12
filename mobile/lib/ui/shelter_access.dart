import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../map_interaction.dart';
import '../shelters.dart';

/// The point can be read or copied without starting an external map.
class ShelterAccess extends StatelessWidget {
  const ShelterAccess({super.key, required this.point, required this.openLink});

  final ShelterPoint point;
  final void Function(String) openLink;

  Future<void> _copy(BuildContext context) async {
    final messenger = ScaffoldMessenger.of(context);
    var message = 'Skopiowano współrzędne punktu';
    try {
      await Clipboard.setData(ClipboardData(text: point.coordinates));
    } on PlatformException {
      message = 'Nie udało się skopiować współrzędnych';
    }
    if (!context.mounted) return;
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Współrzędne punktu', style: text.labelMedium),
                  Text(point.coordinates, style: text.bodyMedium),
                ],
              ),
            ),
            IconButton(
              tooltip: 'Kopiuj współrzędne punktu',
              onPressed: () => _copy(context),
              icon: const Icon(Icons.copy_outlined, size: 20),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Text('Trasa w Mapach Google', style: text.labelMedium),
        const SizedBox(height: 4),
        Wrap(
          spacing: 8,
          runSpacing: 6,
          children: [
            for (final walking in [true, false])
              OutlinedButton.icon(
                onPressed: () => openLink(
                  shelterNavigationUrl(
                    latitude: point.latitude,
                    longitude: point.longitude,
                    walking: walking,
                  ),
                ),
                icon: Icon(
                  walking
                      ? Icons.directions_walk
                      : Icons.directions_car_outlined,
                  size: 19,
                ),
                label: Text(walking ? 'Pieszo' : 'Autem'),
              ),
          ],
        ),
      ],
    );
  }
}
