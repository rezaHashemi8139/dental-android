import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../app_controller.dart';
import '../bridge/fake_bridge_client.dart';
import '../l10n/generated/app_localizations.dart';
import '../l10n/message_lookup.g.dart';
import '../theme/app_theme.dart';
import '../widgets/common.dart';

/// The label of a state in the demo list; null for a key that does not exist (`test/screens_test.dart`).
String? demoLabel(AppLocalizations l, String group, String name) => lookupMessage(l, 'mobile.demo.$group.$name');

/// A bar over every screen while the fake client is in use, so nobody takes it for a real connection. Its
/// button lists the states that can be played on the current screen.
class DemoBar extends StatelessWidget {
  const DemoBar({super.key, required this.controller, required this.fake, required this.navigator});

  final AppController controller;
  final FakeBridgeClient fake;

  /// The bar sits above the navigator, so it opens its sheet through this key.
  final GlobalKey<NavigatorState> navigator;

  static const background = Color(0xFF6D1B7B);

  @override
  Widget build(BuildContext context) {
    final l = context.l;
    return Material(
      color: background,
      child: SafeArea(
        bottom: false,
        child: Padding(
          padding: const EdgeInsetsDirectional.only(start: 12, end: 4),
          child: Row(
            children: [
              const Icon(Icons.science_outlined, size: 18, color: AppColors.onBrand),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  l.mobileDemoBanner,
                  style: const TextStyle(fontSize: 12, height: 1.5, color: AppColors.onBrand),
                ),
              ),
              TextButton(
                key: const Key('demoStates'),
                style: TextButton.styleFrom(foregroundColor: AppColors.onBrand),
                onPressed: () => showModalBottomSheet<void>(
                  context: navigator.currentContext!,
                  isScrollControlled: true,
                  useSafeArea: true,
                  builder: (_) => _DemoSheet(controller: controller, fake: fake),
                ),
                child: Text(l.mobileDemoOpen),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _DemoSheet extends StatelessWidget {
  const _DemoSheet({required this.controller, required this.fake});

  final AppController controller;
  final FakeBridgeClient fake;

  @override
  Widget build(BuildContext context) {
    final l = context.l;
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(l.mobileDemoTitle, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
          ...switch (controller.screen) {
            AppScreen.connect => [
              const SizedBox(height: 8),
              Text(l.mobileDemoHint(username: FakeBridgeClient.username, password: FakeBridgeClient.wrongPassword)),
              _group(context, 'search', DemoSearch.values, _search),
              _group(context, 'login', DemoLogin.values, _login),
            ],
            AppScreen.qrList || AppScreen.cameraDenied => [_group(context, 'search', DemoSearch.values, _search)],
            AppScreen.scanner => [
              _group(context, 'scan', DemoScan.values, (scan, _) => controller.submitScan(scan.name)),
            ],
            AppScreen.assistant => [_group(context, 'turn', DemoTurn.values, _turn), _link(context)],
            AppScreen.connecting => [_link(context)],
            AppScreen.chats => [_group(context, 'chats', DemoChats.values, _chats), _link(context)],
          },
        ],
      ),
    );
  }

  Widget _link(BuildContext context) => _group(context, 'link', DemoLink.values, (link, _) => fake.playLink(link));

  void _chats(DemoChats chats, String _) {
    fake.nextChats = chats;
    unawaited(controller.loadChats());
  }

  void _search(DemoSearch search, String _) {
    fake.search = search;
    unawaited(controller.searchAgain());
  }

  void _login(DemoLogin login, String _) {
    fake.nextLogin = login;
    unawaited(controller.login(FakeBridgeClient.username, ''));
  }

  void _turn(DemoTurn turn, String label) {
    fake.nextTurn = turn;
    unawaited(controller.send(label));
  }

  Widget _group<T extends Enum>(
    BuildContext context,
    String group,
    List<T> values,
    void Function(T value, String label) play,
  ) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      const SizedBox(height: 16),
      Text(demoLabel(context.l, group, 'title') ?? group, style: const TextStyle(fontWeight: FontWeight.w600)),
      const SizedBox(height: 4),
      Wrap(
        spacing: 8,
        runSpacing: 4,
        children: [
          for (final value in values)
            OutlinedButton(
              key: Key('demo.$group.${value.name}'),
              onPressed: () {
                Navigator.of(context).pop();
                play(value, demoLabel(context.l, group, value.name) ?? value.name);
              },
              child: Text(demoLabel(context.l, group, value.name) ?? value.name),
            ),
        ],
      ),
    ],
  );
}
