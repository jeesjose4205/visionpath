import 'package:flutter/material.dart';

import 'settings_button.dart';
import 'sound_mode_button.dart';

class ScanningHeader extends StatelessWidget {
  const ScanningHeader({super.key, required this.compact});
  final bool compact;
  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.fromLTRB(
        compact ? 12 : 18,
        compact ? 8 : 14,
        compact ? 12 : 18,
        4,
      ),
      child: Row(
        children: <Widget>[
          Expanded(
            child: Semantics(
              header: true,
              label: 'VisionPath AI',
              child: Text.rich(
                TextSpan(
                  children: [
                    TextSpan(
                      text: 'VisionPath ',
                      style: TextStyle(
                        fontSize: compact ? 20 : 22,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 0.2,
                        color: const Color(0xFF182230),
                      ),
                    ),
                    TextSpan(
                      text: 'AI',
                      style: TextStyle(
                        fontSize: compact ? 20 : 22,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 0.2,
                        color: const Color(0xFF1769E0),
                      ),
                    ),
                  ],
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ),
          const SizedBox(width: 12),
          SoundModeButton(),
          const SizedBox(width: 10),
          const SettingsButton(),
        ],
      ),
    );
  }
}
