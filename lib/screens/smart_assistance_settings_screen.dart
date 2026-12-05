import 'package:flutter/material.dart';

import '../services/settings_service.dart';
import '../widgets/settings_widgets.dart';

class SmartAssistanceSettingsScreen extends StatelessWidget {
  const SmartAssistanceSettingsScreen({super.key, this.money = false});
  final bool money;
  @override
  Widget build(BuildContext context) {
    final s = SettingsService.instance;
    return ListenableBuilder(
      listenable: s,
      builder: (context, _) => SettingsScaffold(
        title: money ? 'Currency and Money Counting' : 'Clothing Assistant',
        subtitle: 'Voice feedback',
        body: ListView(
          children: [
            SettingsCard(
              child: SettingsToggle(
                title: money
                    ? 'Announce running total'
                    : 'Speak clothing results',
                description: money
                    ? 'Include the total after counting a banknote.'
                    : 'Read the garment type and colour aloud.',
                value: s.smart(
                  money ? SmartOption.countTotals : SmartOption.speakClothing,
                ),
                onChanged: (v) => s.setSmart(
                  money ? SmartOption.countTotals : SmartOption.speakClothing,
                  v,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
