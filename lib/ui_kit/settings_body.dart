import 'package:material_ui/material_ui.dart';

import '../core_app/app_services.dart';
import '../features/intelligence/ai_settings_card.dart';

/// Settings on one full-width page: AI and templates, and the speech model.
class SettingsBody extends StatelessWidget {
  const SettingsBody({super.key, required this.services});

  final AppServices services;

  @override
  Widget build(BuildContext context) {
    final left = AiSettingsCard(services.settings);
    final right = services.speechSettings(context);
    return LayoutBuilder(
      builder: (context, constraints) => SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(26, 18, 26, 24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Settings',
              style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 2),
            const Text(
              'Pick once. Everything after that runs by itself.',
              style: TextStyle(fontSize: 12.5, color: Color(0xFF6B7780)),
            ),
            const SizedBox(height: 14),
            constraints.maxWidth > 1000
                ? Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(child: left),
                      const SizedBox(width: 16),
                      Expanded(child: right),
                    ],
                  )
                : Column(children: [left, right]),
          ],
        ),
      ),
    );
  }
}
