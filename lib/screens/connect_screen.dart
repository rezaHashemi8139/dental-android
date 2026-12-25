import 'package:material_ui/material_ui.dart';

import '../app_controller.dart';
import '../bridge/bridge_client.dart';
import '../l10n/generated/app_localizations.dart';
import '../theme/app_theme.dart';
import '../widgets/common.dart';

/// Method a, and the way to method b (Flow A; FR-2..FR-9). Fields start empty; nothing is pre-filled.
class ConnectScreen extends StatefulWidget {
  const ConnectScreen({super.key, required this.controller, this.qrLogin = true});

  final AppController controller;

  /// False in the test build, which has no scanner: neither the button nor a text that points to it.
  final bool qrLogin;

  @override
  State<ConnectScreen> createState() => _ConnectScreenState();
}

class _ConnectScreenState extends State<ConnectScreen> {
  late final _username = TextEditingController(text: widget.controller.username);
  final _password = TextEditingController();
  final _passwordFocus = FocusNode();
  bool _showPassword = false;

  late int _longAbsences = _controller.longAbsences;

  AppController get _controller => widget.controller;

  @override
  void initState() {
    super.initState();
    _controller.addListener(_forgetPassword);
  }

  /// A typed, unsent password does not outlive 2 minutes in the background.
  void _forgetPassword() {
    if (_controller.longAbsences == _longAbsences) return;
    _longAbsences = _controller.longAbsences;
    _password.clear();
    setState(() => _showPassword = false);
  }

  @override
  void dispose() {
    _controller.removeListener(_forgetPassword);
    _username.dispose();
    _password.dispose();
    _passwordFocus.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_username.text.trim().isEmpty || _password.text.isEmpty) return;
    final password = _password.text;
    await _controller.login(_username.text.trim(), password);
    if (!mounted) return;
    // FR-8: the password is never kept after the attempt.
    _password.clear();
    if (_controller.refusal?.reason == RefusalReason.wrongPassword) _passwordFocus.requestFocus();
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l;
    final colors = AppColors.of(context);
    final controller = _controller;
    final signingIn = controller.signingIn;
    final busy = signingIn || controller.requestingQr;
    final blocked = controller.blockedByDiscovery;
    final wrongPassword = controller.refusal?.reason == RefusalReason.wrongPassword;
    return Scaffold(
      body: SafeArea(
        child: AutofillGroup(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 20, 20, 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Column(
                  children: [
                    const SizedBox(height: 8),
                    const AppLogo(),
                    const SizedBox(height: 8),
                    Text(l.assistantTitle, style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w700)),
                    Text(l.mobileConnectSubtitle, style: TextStyle(fontSize: 15, color: colors.mutedForeground)),
                  ],
                ),
                const SizedBox(height: 16),
                if (controller.endReason case final reason?) ...[
                  _EndReasonLine(reason: reason),
                  const SizedBox(height: 16),
                ],
                if (controller.loginFirst) ...[
                  AlertBox(tone: AlertTone.info, icon: Icons.info_outline, title: l.mobileConnectLoginFirst),
                  const SizedBox(height: 16),
                ],
                ..._discoveryLine(context),
                if (controller.refusal case final refusal? when _showsRefusal(refusal)) ...[
                  _RefusalBox(refusal: refusal, qrLogin: widget.qrLogin && controller.mayUseQr),
                  const SizedBox(height: 14),
                ],
                Text(l.authFieldsUsername, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w500)),
                const SizedBox(height: 6),
                TextField(
                  key: const Key('username'),
                  controller: _username,
                  enabled: !busy,
                  textDirection: TextDirection.ltr,
                  textAlign: TextAlign.end,
                  autocorrect: false,
                  enableSuggestions: false,
                  enableIMEPersonalizedLearning: false,
                  textCapitalization: TextCapitalization.none,
                  keyboardType: TextInputType.visiblePassword,
                  autofillHints: const [AutofillHints.username],
                  textInputAction: TextInputAction.next,
                  style: const TextStyle(fontSize: 16, fontFamily: latinFont),
                  onSubmitted: (_) => _passwordFocus.requestFocus(),
                ),
                const SizedBox(height: 14),
                Text(l.authFieldsPassword, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w500)),
                const SizedBox(height: 6),
                TextField(
                  key: const Key('password'),
                  controller: _password,
                  focusNode: _passwordFocus,
                  enabled: !busy,
                  obscureText: !_showPassword,
                  textDirection: TextDirection.ltr,
                  textAlign: TextAlign.end,
                  autocorrect: false,
                  enableSuggestions: false,
                  enableIMEPersonalizedLearning: false,
                  autofillHints: const [AutofillHints.password],
                  textInputAction: TextInputAction.done,
                  style: const TextStyle(fontSize: 16, fontFamily: latinFont),
                  onSubmitted: (_) => blocked ? null : _submit(),
                  decoration: InputDecoration(
                    errorText: wrongPassword ? l.mobileErrorsWrongPassword : null,
                    suffixIcon: IconButton(
                      onPressed: busy ? null : () => setState(() => _showPassword = !_showPassword),
                      tooltip: _showPassword ? l.mobileConnectHidePassword : l.mobileConnectShowPassword,
                      icon: Icon(_showPassword ? Icons.visibility_off_outlined : Icons.visibility_outlined),
                    ),
                  ),
                ),
                const SizedBox(height: 14),
                SizedBox(
                  height: 48,
                  child: FilledButton(
                    key: const Key('login'),
                    onPressed: busy || blocked ? null : _submit,
                    child: signingIn
                        ? Row(
                            mainAxisSize: MainAxisSize.min,
                            spacing: 8,
                            children: [
                              const SizedBox.square(
                                dimension: 18,
                                child: CircularProgressIndicator(strokeWidth: 2, color: AppColors.onBrand),
                              ),
                              Text(l.authLoginWorking),
                            ],
                          )
                        : Text(l.authLoginSubmit, style: const TextStyle(fontSize: 16)),
                  ),
                ),
                if (widget.qrLogin) ..._qrLogin(context, enabled: !busy && !blocked),
                const SizedBox(height: 20),
                for (final (icon, text) in [
                  (Icons.info_outline, l.mobileConnectKept),
                  (Icons.lock_outline, l.mobileConnectFooter),
                ])
                  Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Padding(
                          padding: const EdgeInsets.only(top: 4),
                          child: Icon(icon, size: 15, color: colors.mutedForeground),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(text, style: TextStyle(fontSize: 13, height: 1.7, color: colors.mutedForeground)),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// A wrong password shows at its field. Another version shows once: by the search, when it found the same.
  bool _showsRefusal(Refused refusal) => switch (refusal.reason) {
    RefusalReason.wrongPassword => false,
    RefusalReason.otherVersion => _controller.discovery.status != DiscoveryStatus.otherVersion,
    _ => true,
  };

  List<Widget> _qrLogin(BuildContext context, {required bool enabled}) {
    final l = context.l;
    final colors = AppColors.of(context);
    return [
      const SizedBox(height: 14),
      Row(
        children: [
          Expanded(child: Divider(color: colors.border)),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Text(l.mobileConnectOr, style: TextStyle(fontSize: 13, color: colors.mutedForeground)),
          ),
          Expanded(child: Divider(color: colors.border)),
        ],
      ),
      const SizedBox(height: 14),
      SizedBox(
        height: 48,
        child: OutlinedButton.icon(
          key: const Key('qrLogin'),
          onPressed: enabled ? _controller.startQr : null,
          icon: const Icon(Icons.qr_code_2),
          label: Text(l.mobileConnectQrLogin, style: const TextStyle(fontSize: 16)),
        ),
      ),
    ];
  }

  List<Widget> _discoveryLine(BuildContext context) {
    final l = context.l;
    final colors = AppColors.of(context);
    final searchAgain = SearchAgainButton(onPressed: _controller.searchAgain);
    final line = switch (_controller.discovery.status) {
      DiscoveryStatus.searching => Semantics(
        liveRegion: true,
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          spacing: 8,
          children: [
            SizedBox.square(
              dimension: 16,
              child: CircularProgressIndicator(strokeWidth: 2, color: colors.mutedForeground),
            ),
            Text(l.mobileConnectSearching, style: TextStyle(fontSize: 14, color: colors.mutedForeground)),
          ],
        ),
      ),
      DiscoveryStatus.noComputer => AlertBox(
        tone: AlertTone.warn,
        icon: Icons.wifi_off,
        title: l.mobileErrorsNoComputer,
        lines: [l.mobileErrorsNoComputerHint],
        action: searchAgain,
      ),
      DiscoveryStatus.noAccount => AlertBox(
        tone: AlertTone.warn,
        icon: Icons.desktop_windows_outlined,
        title: l.mobileErrorsNoAccount,
        lines: [l.mobileErrorsSignInFirst],
        action: searchAgain,
      ),
      DiscoveryStatus.otherVersion => AlertBox(
        tone: AlertTone.warn,
        icon: Icons.info_outline,
        title: versionMessage(l, _controller.discovery.otherVersion),
        action: searchAgain,
      ),
      // Q13: no "found" line; the search line simply goes away.
      DiscoveryStatus.found => null,
    };
    return line == null ? const [] : [line, const SizedBox(height: 16)];
  }
}

class _EndReasonLine extends StatelessWidget {
  const _EndReasonLine({required this.reason});

  final EndReason reason;

  @override
  Widget build(BuildContext context) {
    final l = context.l;
    final title = switch (reason) {
      EndReason.computerSessionEnded => l.mobileEndedLocked,
      EndReason.linkLost => l.mobileEndedLost,
      EndReason.replaced => l.mobileEndedReplaced,
      EndReason.roleRemoved => roleMessage(l),
      EndReason.byComputer => l.mobileEndedByComputer,
    };
    return AlertBox(tone: AlertTone.info, icon: Icons.power_off_outlined, title: title);
  }
}

/// Which side to update (FR-7 b).
String versionMessage(AppLocalizations l, OtherVersion? version) => switch (version) {
  OtherVersion.computerOlder => l.mobileErrorsUpdateComputer,
  OtherVersion.phoneOlder => l.mobileErrorsUpdatePhone,
  OtherVersion.unclear || null => l.mobileErrorsUpdateBoth,
};

String roleMessage(AppLocalizations l) => l.mobileErrorsRoleNotAllowed(permission: l.rolesPermissionsMobileUse);

class _RefusalBox extends StatelessWidget {
  const _RefusalBox({required this.refusal, required this.qrLogin});

  final Refused refusal;

  /// Whether a QR code is another way in.
  final bool qrLogin;

  static const minutesPerHour = 60;

  @override
  Widget build(BuildContext context) {
    final l = context.l;
    return switch (refusal.reason) {
      RefusalReason.notOpen => AlertBox(
        tone: AlertTone.warn,
        icon: Icons.desktop_windows_outlined,
        title: l.mobileErrorsNotOpenTitle,
        lines: [if (refusal.otherVersion case final version?) versionMessage(l, version), l.mobileErrorsNotOpenHint],
      ),
      RefusalReason.locked => AlertBox(
        tone: AlertTone.error,
        icon: Icons.schedule,
        title: refusal.lockMinutes >= minutesPerHour && refusal.lockMinutes % minutesPerHour == 0
            ? l.mobileErrorsLockedHours(hours: '${refusal.lockMinutes ~/ minutesPerHour}')
            : l.mobileErrorsTooManyAttempts(minutes: '${refusal.lockMinutes}'),
        lines: [if (qrLogin) l.mobileErrorsLockedHint],
      ),
      RefusalReason.roleNotAllowed => AlertBox(
        tone: AlertTone.error,
        icon: Icons.lock_outline,
        title: roleMessage(l),
        lines: [l.mobileErrorsRoleHint],
      ),
      RefusalReason.noSignedUsername => AlertBox(
        tone: AlertTone.warn,
        icon: Icons.info_outline,
        title: l.mobileErrorsUpdateComputer,
        lines: [if (qrLogin) l.mobileErrorsUpdateHint],
      ),
      // No QR hint: QR does not work either (FR-7 b).
      RefusalReason.otherVersion => AlertBox(
        tone: AlertTone.warn,
        icon: Icons.info_outline,
        title: versionMessage(l, refusal.otherVersion),
      ),
      RefusalReason.failed => AlertBox(
        tone: AlertTone.error,
        icon: Icons.error_outline,
        title: l.mobileErrorsUnexpected,
      ),
      // Shown by the discovery line itself.
      RefusalReason.noComputer || RefusalReason.noAccount || RefusalReason.wrongPassword => const SizedBox.shrink(),
    };
  }
}
