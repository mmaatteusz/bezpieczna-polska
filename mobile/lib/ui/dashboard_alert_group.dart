import 'package:flutter/material.dart';

import '../model.dart';
import 'safety_event_card.dart';

/// Open precisely the reports represented by the tapped summary. The Alerts
/// tab can have a different province, category or date filter saved.
Future<SafetyEvent?> showDashboardAlertGroup(
  BuildContext context,
  SafetyEventDisplayGroup group,
) => showModalBottomSheet<SafetyEvent>(
  context: context,
  useSafeArea: true,
  isScrollControlled: true,
  builder: (context) => FractionallySizedBox(
    heightFactor: 0.85,
    child: SafeArea(
      top: false,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 0, 6, 8),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    'Komunikaty IMGW (${group.count})',
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                ),
                const CloseButton(),
              ],
            ),
          ),
          Expanded(
            child: ListView.builder(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              itemCount: group.events.length,
              itemBuilder: (context, index) {
                final event = group.events[index];
                return SafetyEventCard(
                  key: ValueKey(event.id),
                  event: event,
                  onTap: () => Navigator.pop(context, event),
                );
              },
            ),
          ),
        ],
      ),
    ),
  ),
);
