import 'package:material_ui/material_ui.dart';

import '../core_app/app_services.dart';
import '../features/intelligence/ai_settings_card.dart';
import '../features/personalization/personalization_view.dart';

/// Settings on one full-width page: AI and templates, speech model, and the
/// words and styles, side by side when there is room.
class SettingsBody extends StatelessWidget {
  const SettingsBody({super.key, required this.services});

  final AppServices services;

  @override
  Widget build(BuildContext context) {
    final left = Column(
      children: [
        AiSettingsCard(services.settings),
        services.speechSettings(context),
      ],
    );
    final right = PersonalizationView(controller: services.personalization);
    return LayoutBuilder(
      builder: (context, constraints) => SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: constraints.maxWidth > 1000
            ? Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(child: left),
                  const SizedBox(width: 16),
                  Expanded(child: right),
                ],
              )
            : Column(children: [left, right]),
      ),
    );
  }
}
