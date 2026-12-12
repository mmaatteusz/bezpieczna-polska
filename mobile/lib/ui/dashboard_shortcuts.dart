import 'package:flutter/material.dart';

class DashboardShortcuts extends StatelessWidget {
  const DashboardShortcuts({
    super.key,
    required this.onMap,
    required this.onShelters,
    required this.onAlerts,
  });

  final VoidCallback? onMap;
  final VoidCallback? onShelters;
  final VoidCallback onAlerts;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final actions = [
      if (onMap case final open?)
        (Icons.map_outlined, 'Otwórz mapę', open, false),
      if (onShelters case final open?)
        (Icons.home_work_outlined, 'Schronienia', open, true),
      (Icons.notifications_none_rounded, 'Wszystkie alerty', onAlerts, false),
    ];

    return LayoutBuilder(
      builder: (context, constraints) {
        final labelSize = MediaQuery.textScalerOf(context).scale(12);
        final stacked = constraints.maxWidth / actions.length < 9 * labelSize;

        Widget button(int index) {
          final (icon, label, action, highlight) = actions[index];
          final color = highlight ? scheme.onPrimaryContainer : scheme.primary;
          final title = Text(
            label,
            textAlign: TextAlign.center,
            style:
                (stacked
                        ? theme.textTheme.labelLarge
                        : theme.textTheme.labelMedium)
                    ?.copyWith(color: color, fontWeight: FontWeight.w700),
          );
          return Material(
            color: highlight
                ? scheme.primaryContainer
                : scheme.surfaceContainerLowest,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
              side: highlight
                  ? BorderSide.none
                  : BorderSide(color: scheme.outlineVariant),
            ),
            clipBehavior: Clip.antiAlias,
            child: Semantics(
              button: true,
              child: InkWell(
                onTap: action,
                child: Padding(
                  padding: EdgeInsets.symmetric(
                    horizontal: stacked ? 14 : 4,
                    vertical: 12,
                  ),
                  child: stacked
                      ? Row(
                          children: [
                            Icon(icon, size: 24, color: color),
                            const SizedBox(width: 10),
                            Expanded(child: title),
                            Icon(Icons.chevron_right_rounded, color: color),
                          ],
                        )
                      : Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(icon, size: 23, color: color),
                            const SizedBox(height: 5),
                            title,
                          ],
                        ),
                ),
              ),
            ),
          );
        }

        if (stacked) {
          return Column(
            spacing: 8,
            children: [for (var i = 0; i < actions.length; i++) button(i)],
          );
        }
        return IntrinsicHeight(
          child: Row(
            spacing: 8,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (var i = 0; i < actions.length; i++)
                Expanded(child: button(i)),
            ],
          ),
        );
      },
    );
  }
}
