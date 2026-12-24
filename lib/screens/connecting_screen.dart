import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../app_controller.dart';
import '../theme/app_theme.dart';
import '../widgets/common.dart';

/// After a long absence: the session goes on, and its conversation is read again (FR-19). Names nobody but the
/// colleague and the computer.
class ConnectingScreen extends StatefulWidget {
  const ConnectingScreen({super.key, required this.controller});

  final AppController controller;

  @override
  State<ConnectingScreen> createState() => _ConnectingScreenState();
}

class _ConnectingScreenState extends State<ConnectingScreen> {
  static const _hintAfter = Duration(seconds: 10);

  late final Timer _timer;
  bool _notFound = false;

  @override
  void initState() {
    super.initState();
    _timer = Timer(_hintAfter, () => setState(() => _notFound = true));
  }

  @override
  void dispose() {
    _timer.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final session = widget.controller.session;
    if (session == null) return const SizedBox.shrink();
    final l = context.l;
    final colors = AppColors.of(context);
    return Scaffold(
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 20, 20, 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 16,
            children: [
              Expanded(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.only(top: 52),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    spacing: 10,
                    children: [
                      Center(child: _Avatar(name: session.fullName)),
                      Text(
                        session.fullName,
                        textAlign: TextAlign.center,
                        style: const TextStyle(fontSize: 20, height: 1.5, fontWeight: FontWeight.w600),
                      ),
                      Semantics(
                        liveRegion: true,
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          spacing: 8,
                          children: [
                            SmallSpinner(color: colors.mutedForeground),
                            Flexible(
                              child: HostnameMessage(
                                (name) => l.mobileLinkConnecting(computer: name),
                                session.hostname,
                                style: TextStyle(fontSize: 15, height: 1.8, color: colors.mutedForeground),
                              ),
                            ),
                          ],
                        ),
                      ),
                      if (_notFound)
                        StatusLine(
                          tone: AlertTone.warn,
                          icon: Icons.wifi_off,
                          child: HostnameMessage(
                            (name) => l.mobileLinkUnreachable(computer: name),
                            session.hostname,
                            style: const TextStyle(fontSize: 14),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              OutlinedButton.icon(
                key: const Key('disconnect'),
                style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(48)),
                onPressed: widget.controller.disconnect,
                icon: const Icon(Icons.power_off_outlined, size: 18),
                label: Text(l.mobileAssistantDisconnect),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Avatar extends StatelessWidget {
  const _Avatar({required this.name});

  final String name;

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: CircleAvatar(
      radius: 28,
      backgroundColor: AppColors.brandEnd,
      foregroundColor: AppColors.onBrand,
      child: Text(
        name.characters.firstOrNull ?? '',
        style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w600),
      ),
    ),
  );
}
