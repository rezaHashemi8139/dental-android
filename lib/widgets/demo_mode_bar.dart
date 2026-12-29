import 'package:flutter/services.dart' show SystemUiOverlayStyle;
import 'package:material_ui/material_ui.dart';

import 'common.dart';

/// Over every screen while the phone is connected to a computer in demo mode, so nobody takes its clinic for a real one.
class DemoModeBar extends StatelessWidget {
  const DemoModeBar({super.key});

  static const background = Color(0xFFFFD230);
  static const _foreground = Colors.black;

  @override
  Widget build(BuildContext context) => AnnotatedRegion(
    // Dark icons in Android's status bar, which has this background too.
    value: SystemUiOverlayStyle.dark.copyWith(statusBarColor: Colors.transparent),
    child: Material(
      color: background,
      child: SafeArea(
        bottom: false,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 2),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            spacing: 4,
            children: [
              const Icon(Icons.science_outlined, size: 14, color: _foreground),
              Text(
                context.l.mobileDemoModeBanner,
                style: const TextStyle(fontSize: 12, height: 1.3, fontWeight: FontWeight.w600, color: _foreground),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}
