import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import '../l10n/generated/app_localizations.dart';
import '../l10n/message_lookup.g.dart';
import '../theme/app_theme.dart';

extension LocalizationContext on BuildContext {
  AppLocalizations get l => AppLocalizations.of(this);

  /// A message whose key arrives at run time (from the bridge). An unknown key falls back to a generic line.
  String message(String key, [Map<String, String> values = const {}]) =>
      lookupMessage(l, key, values) ?? l.mobileErrorsUnexpected;
}

/// A Windows hostname exactly as Windows shows it: Latin letters and digits, left to right (D-088).
class HostnameText extends StatelessWidget {
  const HostnameText(this.hostname, {super.key, this.style});

  final String hostname;
  final TextStyle? style;

  @override
  Widget build(BuildContext context) => Text(
    hostname,
    textDirection: TextDirection.ltr,
    maxLines: 1,
    overflow: TextOverflow.ellipsis,
    style: (style ?? const TextStyle()).copyWith(fontFamily: latinFont),
  );
}

/// A photo as a small square.
class PhotoThumb extends StatelessWidget {
  const PhotoThumb(this.photo, {super.key, required this.number});

  final Uint8List photo;

  /// Which of the message's photos, for screen readers.
  final int number;

  static const size = 64.0;

  @override
  Widget build(BuildContext context) => ClipRRect(
    borderRadius: BorderRadius.circular(10),
    child: Image.memory(
      photo,
      width: size,
      height: size,
      // Twice the width, so that a wide photo stays sharp at this height.
      cacheWidth: (2 * size * MediaQuery.devicePixelRatioOf(context)).round(),
      fit: BoxFit.cover,
      gaplessPlayback: true,
      semanticLabel: context.l.mobilePhotosItem(number: '$number'),
      errorBuilder: (_, _, _) => ColoredBox(
        color: AppColors.of(context).muted,
        child: const SizedBox.square(dimension: size, child: Icon(Icons.image_outlined)),
      ),
    ),
  );
}

/// The app's logo: dental-desktop/public/logo.svg rendered unmodified, only scaled (D-014).
class AppLogo extends StatelessWidget {
  const AppLogo({super.key, this.size = 56});

  final double size;

  @override
  Widget build(BuildContext context) =>
      Image.asset('assets/images/logo.png', width: size, height: size, excludeFromSemantics: true);
}

enum AlertTone { warn, error, info }

/// A message outside the conversation: icon and text, never colour alone.
class AlertBox extends StatelessWidget {
  const AlertBox({
    super.key,
    required this.tone,
    required this.icon,
    required this.title,
    this.lines = const [],
    this.action,
  });

  final AlertTone tone;
  final IconData icon;
  final String title;
  final List<String> lines;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    final (background, foreground, edge) = switch (tone) {
      AlertTone.warn => (colors.warnBackground, colors.warnForeground, AppColors.amber),
      AlertTone.error => (
        Color.alphaBlend(colors.destructive.withValues(alpha: 0.07), colors.background),
        colors.errorForeground,
        colors.destructive,
      ),
      AlertTone.info => (colors.muted, colors.foreground, colors.mutedForeground),
    };
    return Semantics(
      liveRegion: true,
      container: true,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(radius),
        child: Container(
          decoration: BoxDecoration(
            color: background,
            borderRadius: BorderRadius.circular(radius),
            border: Border.all(color: edge.withValues(alpha: 0.45)),
          ),
          // The thicker start edge: a rounded box cannot have edges of different widths itself.
          foregroundDecoration: BoxDecoration(
            border: BorderDirectional(start: BorderSide(color: edge, width: 4)),
          ),
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 3),
                child: Icon(icon, size: 18, color: foreground),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 4,
                  children: [
                    Text(
                      title,
                      style: TextStyle(fontWeight: FontWeight.w600, fontSize: 14, color: foreground, height: 1.7),
                    ),
                    for (final line in lines)
                      Text(line, style: TextStyle(fontSize: 14, color: foreground, height: 1.7)),
                    ?action,
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// «دوباره جست‌وجو».
class SearchAgainButton extends StatelessWidget {
  const SearchAgainButton({super.key, required this.onPressed});

  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => Align(
    alignment: AlignmentDirectional.centerStart,
    child: OutlinedButton.icon(
      onPressed: onPressed,
      icon: const Icon(Icons.refresh, size: 18),
      label: Text(context.l.mobileConnectSearchAgain),
    ),
  );
}

/// A header with a back button, for the QR screens and the list of conversations.
class SubHeader extends StatelessWidget {
  const SubHeader({super.key, required this.title, required this.onBack, this.action});

  final String title;
  final VoidCallback onBack;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    return Container(
      constraints: const BoxConstraints(minHeight: 48),
      padding: const EdgeInsets.symmetric(horizontal: 8),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: colors.border)),
      ),
      child: Row(
        children: [
          IconButton(
            onPressed: onBack,
            tooltip: context.l.mobileQrBack,
            icon: const Icon(Icons.arrow_back),
            constraints: const BoxConstraints(minWidth: touchTarget, minHeight: touchTarget),
          ),
          const SizedBox(width: 4),
          Expanded(
            child: Text(title, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
          ),
          ?action,
        ],
      ),
    );
  }
}

/// A locale message with a hostname inside, the hostname isolated left to right in the Latin font.
class HostnameMessage extends StatelessWidget {
  const HostnameMessage(this.message, this.hostname, {super.key, this.style, this.textAlign, this.maxLines});

  /// The locale message, called with the placeholder to put where the hostname goes.
  final String Function(String hostname) message;
  final String hostname;
  final TextStyle? style;
  final TextAlign? textAlign;
  final int? maxLines;

  static const _placeholder = '\uFFFC';
  static const _leftToRightIsolate = '\u2066';
  static const _endIsolate = '\u2069';

  @override
  Widget build(BuildContext context) {
    final parts = message(_placeholder).split(_placeholder);
    return Text.rich(
      TextSpan(
        children: [
          TextSpan(text: parts.first),
          for (final part in parts.skip(1)) ...[
            TextSpan(
              text: '$_leftToRightIsolate$hostname$_endIsolate',
              style: const TextStyle(fontFamily: latinFont),
            ),
            TextSpan(text: part),
          ],
        ],
      ),
      style: style,
      textAlign: textAlign,
      maxLines: maxLines,
      overflow: maxLines == null ? null : TextOverflow.ellipsis,
    );
  }
}

/// One line inside a screen: why something is closed, what went wrong, or what to wait for.
class StatusLine extends StatelessWidget {
  const StatusLine({super.key, required this.child, this.icon, this.tone = AlertTone.info, this.action});

  final Widget child;

  /// Null: a spinner.
  final IconData? icon;
  final AlertTone tone;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    final (background, foreground) = switch (tone) {
      AlertTone.warn => (colors.warnBackground, colors.warnForeground),
      AlertTone.error => (null, colors.errorForeground),
      AlertTone.info => (colors.muted, colors.foreground),
    };
    final mark = tone == AlertTone.info ? colors.mutedForeground : foreground;
    return Semantics(
      liveRegion: true,
      child: Container(
        padding: EdgeInsets.symmetric(horizontal: background == null ? 4 : 10, vertical: background == null ? 0 : 8),
        decoration: BoxDecoration(color: background, borderRadius: BorderRadius.circular(radius)),
        child: Row(
          crossAxisAlignment: action == null ? CrossAxisAlignment.start : CrossAxisAlignment.center,
          spacing: 8,
          children: [
            Padding(
              padding: EdgeInsets.only(top: action == null ? 3 : 0),
              child: icon == null ? SmallSpinner(color: mark) : Icon(icon, size: 16, color: mark),
            ),
            Expanded(
              child: DefaultTextStyle.merge(
                style: TextStyle(fontSize: 13, height: 1.7, color: foreground),
                child: child,
              ),
            ),
            ?action,
          ],
        ),
      ),
    );
  }
}

/// «توقف».
class StopButton extends StatelessWidget {
  const StopButton({super.key, required this.onPressed});

  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) => OutlinedButton.icon(
    key: const Key('stop'),
    style: OutlinedButton.styleFrom(shape: const StadiumBorder()),
    onPressed: onPressed,
    icon: const Icon(Icons.stop, size: 18),
    label: Text(context.l.assistantStop),
  );
}

/// The spinner in a line of text.
class SmallSpinner extends StatelessWidget {
  const SmallSpinner({super.key, required this.color, this.size = 16});

  final Color color;
  final double size;

  @override
  Widget build(BuildContext context) => SizedBox.square(
    dimension: size,
    child: CircularProgressIndicator(strokeWidth: 2, color: color),
  );
}
