import 'package:material_ui/material_ui.dart';

import '../bridge/bridge_client.dart';
import '../files/file_names.dart';
import '../files/file_transfers.dart';
import '../l10n/generated/app_localizations.dart';
import '../theme/app_theme.dart';
import 'common.dart';
import 'question.dart';

/// [bytes] as text, in the largest unit that keeps the number at 1 or more.
String fileSize(AppLocalizations l, int bytes) {
  String shown(double number) {
    // Below 10 one digit after the point says something.
    final text = number.toStringAsFixed(number < 9.95 ? 1 : 0);
    return (text.endsWith('.0') ? text.substring(0, text.length - 2) : text).replaceFirst('.', '٫');
  }

  const step = 1024;
  if (bytes < step) return l.mobileFilesBytes(n: '$bytes');
  if (bytes < step * step) return l.mobileFilesKb(n: shown(bytes / step));
  if (bytes < step * step * step) return l.mobileFilesMb(n: shown(bytes / (step * step)));
  return l.mobileFilesGb(n: shown(bytes / (step * step * step)));
}

/// The files on their way above [child], and the question of an offered one over it: the colleague goes on working
/// meanwhile, on whatever screen of the session.
class FileLayer extends StatelessWidget {
  const FileLayer({super.key, required this.files, required this.hostname, required this.child});

  final FileTransfers files;

  /// Null: no session, and so no files.
  final String? hostname;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final offer = files.offer;
    final transfers = [?files.outgoing, ?files.incoming];
    // Always the same tree around [child], so that it keeps its state.
    return Stack(
      children: [
        Column(
          // Painted last, though on top, as the bar in app.dart.
          verticalDirection: VerticalDirection.up,
          children: [
            Expanded(
              child: MediaQuery.removePadding(context: context, removeTop: transfers.isNotEmpty, child: child),
            ),
            if (transfers.isNotEmpty)
              Material(
                color: AppColors.of(context).card,
                child: SafeArea(
                  bottom: false,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [for (final transfer in transfers) _TransferBar(files: files, transfer: transfer)],
                  ),
                ),
              ),
          ],
        ),
        if (offer != null) _OfferQuestion(files: files, offer: offer, hostname: hostname ?? ''),
      ],
    );
  }
}

/// A name from another device: the reading direction of its first letter, and none of it reaches the text around it.
class _FileName extends StatelessWidget {
  const _FileName(this.name, {required this.maxLines, this.style});

  final String name;
  final int maxLines;
  final TextStyle? style;

  @override
  Widget build(BuildContext context) =>
      Text('\u2068$name\u2069', maxLines: maxLines, overflow: TextOverflow.ellipsis, style: style);
}

class _OfferQuestion extends StatelessWidget {
  const _OfferQuestion({required this.files, required this.offer, required this.hostname});

  final FileTransfers files;
  final FileOffered offer;
  final String hostname;

  @override
  Widget build(BuildContext context) {
    final l = context.l;
    final colors = AppColors.of(context);
    return Question(
      title: l.mobileFilesIncomingTitle,
      confirm: l.mobileFilesSave,
      onConfirm: files.save,
      cancel: l.mobileFilesDecline,
      onCancel: files.decline,
      working: files.choosingPlace,
      children: [
        HostnameMessage((name) => l.mobileFilesIncoming(computer: name), hostname, style: const TextStyle(height: 1.7)),
        Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(color: colors.muted, borderRadius: BorderRadius.circular(radius)),
          child: Row(
            spacing: 10,
            children: [
              Icon(Icons.insert_drive_file_outlined, color: colors.primary),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _FileName(
                      fileName(offer.name),
                      maxLines: 3,
                      style: const TextStyle(fontWeight: FontWeight.w600, height: 1.6),
                    ),
                    Text(fileSize(l, offer.size), style: TextStyle(fontSize: 13, color: colors.mutedForeground)),
                  ],
                ),
              ),
            ],
          ),
        ),
        Text(l.mobileFilesAsk, style: TextStyle(fontSize: 13, height: 1.7, color: colors.mutedForeground)),
      ],
    );
  }
}

class _TransferBar extends StatelessWidget {
  const _TransferBar({required this.files, required this.transfer});

  final FileTransfers files;
  final Transfer transfer;

  @override
  Widget build(BuildContext context) {
    final l = context.l;
    final colors = AppColors.of(context);
    final outgoing = transfer == files.outgoing;
    final (icon, color, status) = switch (transfer.step) {
      TransferStep.waiting => (Icons.upload_file_outlined, colors.primary, l.mobileFilesWaiting),
      TransferStep.moving => (
        outgoing ? Icons.upload_outlined : Icons.download_outlined,
        colors.primary,
        '${outgoing ? l.mobileFilesSending : l.mobileFilesReceiving}: '
            '${l.mobileFilesProgress(done: fileSize(l, transfer.bytes), size: fileSize(l, transfer.size))}',
      ),
      TransferStep.done => (
        Icons.check_circle_outline,
        colors.primary,
        outgoing ? l.mobileFilesSent : l.mobileFilesSaved,
      ),
      TransferStep.failed => (
        Icons.error_outline,
        colors.errorForeground,
        context.message(transfer.failure!.key, transfer.failure!.values),
      ),
    };
    return Container(
      key: Key(outgoing ? 'outgoingFile' : 'incomingFile'),
      padding: const EdgeInsetsDirectional.fromSTEB(14, 6, 6, 6),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: colors.border)),
      ),
      child: Row(
        spacing: 10,
        children: [
          Icon(icon, size: 22, color: color),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 2,
              children: [
                if (transfer.name.isNotEmpty)
                  _FileName(
                    transfer.name,
                    maxLines: 1,
                    style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                  ),
                Semantics(
                  // Not every step of the numbers is read out.
                  liveRegion: transfer.step != TransferStep.moving,
                  child: Text(
                    status,
                    style: TextStyle(
                      fontSize: 12,
                      height: 1.6,
                      color: transfer.step == TransferStep.failed ? colors.errorForeground : colors.mutedForeground,
                    ),
                  ),
                ),
                if (!transfer.isOver)
                  ExcludeSemantics(
                    child: LinearProgressIndicator(
                      value: transfer.step == TransferStep.moving ? transfer.share : null,
                      borderRadius: BorderRadius.circular(4),
                    ),
                  ),
              ],
            ),
          ),
          TextButton(
            key: Key(outgoing ? 'dismissOutgoing' : 'dismissIncoming'),
            onPressed: () => files.dismiss(transfer),
            child: Text(transfer.isOver ? l.mobileFilesClose : l.mobileFilesCancel),
          ),
        ],
      ),
    );
  }
}
