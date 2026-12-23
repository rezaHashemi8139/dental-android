import 'package:material_ui/material_ui.dart';

import '../theme/app_theme.dart';
import 'common.dart';

/// Over every screen of the test build once it has the real client; with the fake one the demo bar is there.
class TestBuildBar extends StatelessWidget {
  const TestBuildBar({super.key});

  static const background = Color(0xFF8A3B00);

  @override
  Widget build(BuildContext context) => Material(
    color: background,
    child: SafeArea(
      bottom: false,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        child: Row(
          spacing: 8,
          children: [
            const Icon(Icons.science_outlined, size: 18, color: AppColors.onBrand),
            Expanded(
              child: Text(
                context.l.mobileTestBuildBanner,
                style: const TextStyle(fontSize: 12, height: 1.5, color: AppColors.onBrand),
              ),
            ),
          ],
        ),
      ),
    ),
  );
}
