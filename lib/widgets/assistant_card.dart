import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../app_controller.dart';
import '../bridge/assistant_models.dart';
import '../format/date_text.dart';
import '../theme/app_theme.dart';
import 'common.dart';

part 'payment_card.dart';

/// [waiting]: a tap whose result is not known yet.
enum _Tone { plain, pending, waiting, danger, done, off }

const _bold = TextStyle(fontWeight: FontWeight.w500);
const _separator = ' · ';

/// A card as the computer built it (FR-28). A button sends back only its token; nothing else confirms. Plain
/// text without a copy menu (FR-29f), and without the buttons that open desktop pages.
class AssistantCardView extends StatelessWidget {
  const AssistantCardView({super.key, required this.card, required this.controller});

  final AssistantCard card;
  final AppController controller;

  bool get _enabled => controller.canDecide;

  /// The computer holds the card's buttons.
  bool get _onComputer => controller.chat.busy;

  @override
  Widget build(BuildContext context) {
    final l = context.l;
    return switch (card) {
      PatientCard(:final patient, :final alerts) => _Frame(
        children: [
          _Patient(patient),
          if (alerts.isNotEmpty)
            Wrap(spacing: 6, runSpacing: 6, children: [for (final alert in alerts) _AlertChip(alert)]),
        ],
      ),
      AppointmentsCard(:final rows) => _Frame(
        children: rows.isEmpty
            ? [_Muted(l.assistantCardsAppointmentsEmpty)]
            : [
                for (final (index, row) in rows.indexed) ...[
                  if (index > 0) Divider(height: 1, color: AppColors.of(context).border),
                  _Appointment(row),
                ],
              ],
      ),
      NotFoundCard(:final firstName, :final lastName, :final mayCreatePatients) => _Frame(
        title: l.assistantCardsNotFoundTitle,
        icon: Icons.person_search_outlined,
        children: [
          if ('$firstName$lastName'.isNotEmpty) Text('$firstName $lastName'.trim()),
          if (mayCreatePatients) _Muted(l.mobileAssistantNotFoundOnComputer),
        ],
      ),
      TooManyCard() => _Frame(children: [Text(l.assistantCardsTooMany)]),
      ChooserCard() => _chooser(context, card as ChooserCard),
      ConfirmCard() => _confirm(context, card as ConfirmCard),
      DoneCard() => _done(context, card as DoneCard),
      CancelledCard(:final action) => _Frame(
        tone: _Tone.off,
        icon: action == CardAction.undo ? Icons.undo : Icons.event_busy_outlined,
        title: context.message('assistant.cards.cancelled.${action.name}'),
      ),
      DeniedCard(:final permission) => _Frame(
        children: [Text(l.assistantCardsDenied(permission: context.message('roles.permissions.$permission')))],
      ),
      FailedCard(:final key) => _Frame(children: [Text(context.message(key))]),
      UnknownCard() => _Frame(children: [Text(l.mobileCardsUnknown)]),
      DateChoiceCard(:final options) => _choice(l.assistantCardsDateChoice, [
        for (final date in options) DateText(l).date(date),
      ]),
      TimeChoiceCard(:final options) => _choice(l.assistantCardsTimeChoice, options),
      PaymentCard() => _PaymentView(card: card as PaymentCard, controller: controller),
    };
  }

  /// A chosen day or time is sent as the colleague's next message, as on the desktop.
  Widget _choice(String title, List<String> labels) => _Frame(
    tone: _Tone.pending,
    title: title,
    icon: Icons.help_outline,
    children: [
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          for (final label in labels)
            OutlinedButton(onPressed: controller.canSend ? () => controller.send(label) : null, child: Text(label)),
        ],
      ),
    ],
  );

  Widget _chooser(BuildContext context, ChooserCard card) {
    final l = context.l;
    final colors = AppColors.of(context);
    return _Frame(
      tone: card.answered ? _Tone.off : _Tone.pending,
      title: switch (card.asks) {
        ChooserAsks.whichPatient => l.assistantCardsChooserTitle,
        ChooserAsks.meantPatient => l.assistantCardsChooserMeantPatient,
        ChooserAsks.meantDoctor => l.assistantCardsChooserMeantDoctor,
      },
      icon: card.asks == ChooserAsks.whichPatient ? Icons.group_outlined : Icons.help_outline,
      children: [
        // T6: a row with a booking shows all a confirmation card would and books in one tap.
        for (final row in card.rows)
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              border: Border.all(color: colors.border),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 6,
              children: [
                _Patient(row.patient),
                if (row.booking case final slot?) Text(_slotText(context, slot)),
                if (row.warnings.isNotEmpty)
                  _Warning([for (final reason in row.warnings) context.message('assistant.reasons.$reason')].join(' ')),
                if (!_onComputer && !card.answered)
                  OutlinedButton(
                    key: ValueKey(row.token),
                    onPressed: _enabled ? () => controller.decide(row.token, confirm: true) : null,
                    child: Text(
                      row.booking != null
                          ? l.assistantCardsChooserBook
                          : card.asks == ChooserAsks.meantDoctor
                          ? l.assistantCardsChooserChooseDoctor
                          : l.assistantCardsChooserChoose,
                    ),
                  ),
              ],
            ),
          ),
        if (!card.answered)
          if (_onComputer)
            _Note(l.mobileChatsCardOnComputer, icon: Icons.desktop_windows_outlined)
          else
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: TextButton(
                key: const Key('chooseNone'),
                onPressed: _enabled ? () => controller.decide(card.noneToken, confirm: true) : null,
                child: Text(l.assistantCardsChooserNone),
              ),
            ),
      ],
    );
  }

  Widget _confirm(BuildContext context, ConfirmCard card) {
    final l = context.l;
    final danger = card.action == CardAction.cancel;
    final label = switch (card) {
      _ when danger => l.assistantCardsConfirmCancelAppointment,
      ConfirmCard(clash: _?) => l.assistantCardsConfirmBookAnyway,
      ConfirmCard(action: CardAction.move) => l.assistantCardsConfirmMove,
      _ => l.assistantCardsConfirmBook,
    };
    final reason = card.changed
        ? l.assistantCardsConfirmChanged
        : card.reasons.isEmpty
        ? l.assistantCardsConfirmDefault
        : [for (final reason in card.reasons) context.message('assistant.reasons.$reason')].join(' ');
    void confirm() => controller.decide(card.token, confirm: true);
    final onConfirm = _enabled ? confirm : null;
    const key = Key('confirm');
    return _Frame(
      tone: danger ? _Tone.danger : _Tone.pending,
      title: context.message('assistant.cards.confirm.title.${card.action.name}'),
      icon: danger ? Icons.event_busy_outlined : Icons.edit_calendar_outlined,
      children: [
        _Muted(reason),
        _Details(patient: card.patient, current: card.current, proposed: card.proposed),
        if (card.clash case final clash?) _Clash(clash),
        if (card.lastSyncedAt case final at?) _NotChecked(at),
        if (_onComputer)
          _Note(l.mobileChatsCardOnComputer, icon: Icons.desktop_windows_outlined)
        else ...[
          Row(
            spacing: 8,
            children: [
              Expanded(
                child: danger
                    ? FilledButton(
                        key: key,
                        style: FilledButton.styleFrom(backgroundColor: AppColors.danger),
                        onPressed: onConfirm,
                        child: Text(label, textAlign: TextAlign.center),
                      )
                    // Booking over a clash is allowed but never the prominent choice.
                    : card.clash != null
                    ? OutlinedButton(
                        key: key,
                        onPressed: onConfirm,
                        child: Text(label, textAlign: TextAlign.center),
                      )
                    : FilledButton(
                        key: key,
                        onPressed: onConfirm,
                        child: Text(label, textAlign: TextAlign.center),
                      ),
              ),
              Expanded(
                child: OutlinedButton(
                  key: const Key('dismiss'),
                  onPressed: _enabled ? () => controller.decide(card.token, confirm: false) : null,
                  child: Text(danger ? l.assistantCardsConfirmBack : l.assistantCardsConfirmDismiss),
                ),
              ),
            ],
          ),
          if (card.lastSyncedAt != null)
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: TextButton.icon(
                key: const Key('recheck'),
                onPressed: _enabled ? () => controller.recheck(card.token) : null,
                icon: const Icon(Icons.refresh, size: 18),
                label: Text(l.assistantCardsConfirmRecheck),
              ),
            ),
          if (card.action == CardAction.create) _Note(l.mobileAssistantCardNote),
        ],
      ],
    );
  }

  Widget _done(BuildContext context, DoneCard card) {
    final l = context.l;
    return _Frame(
      tone: _Tone.done,
      title: context.message('assistant.cards.done.${card.action.name}'),
      icon: Icons.event_available_outlined,
      children: [
        if (card.automatic) _Badge(l.assistantCardsDoneAutomatic),
        if (card.already) _Muted(l.assistantCardsDoneAlready),
        _Details(patient: card.patient, proposed: card.slot),
        if ((card.undoToken, card.undoUntil) case (final token?, final until?) when !_onComputer)
          UndoRow(key: ValueKey(token), until: until, onUndo: _enabled ? () => controller.undo(token) : null),
      ],
    );
  }
}

String _slotText(BuildContext context, SlotView slot) {
  final dates = DateText(context.l);
  final doctor = slot.doctorName.isEmpty ? context.l.appointmentsNoDoctor : slot.doctorName;
  return [dates.date(slot.at), dates.time(slot.at), doctor].join(_separator);
}

String _dateAndTime(BuildContext context, DateTime at) {
  final dates = DateText(context.l);
  return '${dates.date(at)}$_separator${dates.time(at)}';
}

class _Frame extends StatelessWidget {
  const _Frame({this.tone = _Tone.plain, this.title, this.icon, this.children = const []});

  final _Tone tone;
  final String? title;
  final IconData? icon;
  final List<Widget> children;

  static const _headingSize = 16.0;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    final (edge, accent) = switch (tone) {
      _Tone.pending => (colors.primary.withValues(alpha: 0.7), colors.primary),
      _Tone.waiting => (AppColors.amber, colors.warnForeground),
      _Tone.danger => (colors.destructive.withValues(alpha: 0.6), colors.destructive),
      _Tone.done => (AppColors.emerald.withValues(alpha: 0.45), colors.paid),
      _Tone.plain => (colors.foreground.withValues(alpha: 0.12), colors.primary),
      _Tone.off => (colors.border, colors.mutedForeground),
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: colors.card,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: edge,
          width: switch (tone) {
            _Tone.pending || _Tone.waiting || _Tone.danger => 1.5,
            _Tone.plain || _Tone.done || _Tone.off => 1,
          },
        ),
      ),
      child: DefaultTextStyle.merge(
        style: const TextStyle(height: 1.7),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 10,
          children: [
            if (title case final title?)
              Row(
                spacing: 8,
                children: [
                  if (icon case final icon?) Icon(icon, size: 20, color: accent),
                  Expanded(
                    child: Text(
                      title,
                      style: const TextStyle(fontSize: _headingSize, fontWeight: FontWeight.w600, height: 1.5),
                    ),
                  ),
                ],
              ),
            ...children,
          ],
        ),
      ),
    );
  }
}

class _Muted extends StatelessWidget {
  const _Muted(this.text);

  final String text;

  @override
  Widget build(BuildContext context) =>
      Text(text, style: TextStyle(fontSize: 13, color: AppColors.of(context).mutedForeground));
}

class _Note extends StatelessWidget {
  const _Note(this.text, {this.icon = Icons.info_outline});

  final String text;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    final color = AppColors.of(context).mutedForeground;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 6,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 3),
          child: Icon(icon, size: 13, color: color),
        ),
        Expanded(
          child: Text(text, style: TextStyle(fontSize: 12, height: 1.6, color: color)),
        ),
      ],
    );
  }
}

class _Badge extends StatelessWidget {
  const _Badge(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Align(
    alignment: AlignmentDirectional.centerStart,
    child: Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(color: AppColors.of(context).muted, borderRadius: BorderRadius.circular(99)),
      child: Text(text, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w500)),
    ),
  );
}

/// The name, then what tells namesakes apart.
class _Patient extends StatelessWidget {
  const _Patient(this.patient);

  final PatientView patient;

  @override
  Widget build(BuildContext context) {
    final details = _patientDetails(context, patient);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(patient.fullName, style: _bold),
        if (details.isNotEmpty) _Muted(details),
      ],
    );
  }
}

String _patientDetails(BuildContext context, PatientView patient) {
  final l = context.l;
  return [
    if (patient.fatherName.isNotEmpty) l.assistantCardsPatientFather(name: patient.fatherName),
    if (patient.fileNumber case final number?) l.assistantCardsPatientFileNumber(number: '$number'),
    if (patient.maskedPhone.isNotEmpty) l.assistantCardsPatientPhone(phone: patient.maskedPhone),
    if (patient.nextAppointment case final at?) l.assistantCardsPatientNext(when: _dateAndTime(context, at)),
  ].join(_separator);
}

/// The labelled rows of a booking, move, cancellation or result.
class _Details extends StatelessWidget {
  const _Details({required this.patient, this.current, this.proposed});

  final PatientView patient;
  final SlotView? current;
  final SlotView? proposed;

  @override
  Widget build(BuildContext context) {
    final l = context.l;
    final current = this.current;
    final proposed = this.proposed;
    TableRow row(String label, Widget value) => TableRow(
      children: [
        Padding(padding: const EdgeInsetsDirectional.only(end: 14, bottom: 4), child: _Muted(label)),
        Padding(padding: const EdgeInsets.only(bottom: 4), child: value),
      ],
    );
    return Table(
      columnWidths: const {0: IntrinsicColumnWidth(), 1: FlexColumnWidth()},
      defaultVerticalAlignment: TableCellVerticalAlignment.baseline,
      textBaseline: TextBaseline.alphabetic,
      children: [
        row(l.mobileAssistantPatient, _Patient(patient)),
        // A move: what it was, struck through, and what it becomes.
        if (current != null && proposed != null) ...[
          row(
            l.assistantCardsConfirmNow,
            Text(_slotText(context, current), style: const TextStyle(decoration: TextDecoration.lineThrough)),
          ),
          row(l.assistantCardsConfirmAfter, Text(_slotText(context, proposed), style: _bold)),
        ] else if (proposed ?? current case final slot?) ...[
          row(l.mobileAssistantTime, Text(_dateAndTime(context, slot.at), style: _bold)),
          row(
            l.mobileAssistantDoctor,
            Text(slot.doctorName.isEmpty ? l.appointmentsNoDoctor : slot.doctorName, style: _bold),
          ),
        ],
      ],
    );
  }
}

class _Appointment extends StatelessWidget {
  const _Appointment(this.row);

  final AppointmentView row;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(row.patient.fullName, style: _bold),
      _Muted(_slotText(context, row.slot)),
    ],
  );
}

class _AlertChip extends StatelessWidget {
  const _AlertChip(this.alert);

  final MedicalAlertView alert;

  static const _critical = 'critical';

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    final color = alert.severity == _critical ? colors.errorForeground : colors.warnForeground;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(99),
        border: Border.all(color: color.withValues(alpha: 0.5)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        spacing: 4,
        children: [
          Icon(Icons.warning_amber, size: 14, color: color),
          Flexible(
            child: Text(
              '${context.message('patients.alerts.severities.${alert.severity}')}: ${alert.title}',
              style: TextStyle(fontSize: 13, fontWeight: FontWeight.w500, color: color),
            ),
          ),
        ],
      ),
    );
  }
}

class _Warning extends StatelessWidget {
  const _Warning(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    final color = AppColors.of(context).warnForeground;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 6,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Icon(Icons.warning_amber, size: 16, color: color),
        ),
        Expanded(
          child: Text(text, style: TextStyle(fontSize: 14, color: color)),
        ),
      ],
    );
  }
}

/// The amber block inside a confirmation card.
class _AmberBlock extends StatelessWidget {
  const _AmberBlock({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
    decoration: BoxDecoration(
      color: AppColors.of(context).warnBackground,
      border: const BorderDirectional(start: BorderSide(color: AppColors.amber, width: 4)),
    ),
    child: Column(crossAxisAlignment: CrossAxisAlignment.start, spacing: 4, children: children),
  );
}

class _Clash extends StatelessWidget {
  const _Clash(this.clash);

  final ClashView clash;

  @override
  Widget build(BuildContext context) {
    final l = context.l;
    return _AmberBlock(
      children: [
        ...switch (clash) {
          DoctorClash(:final patientName, :final fileNumber) => [
            Text(
              l.assistantCardsClashDoctor(
                patient: [
                  if (patientName.isNotEmpty) patientName,
                  if (fileNumber != null) l.assistantCardsPatientFileNumber(number: '$fileNumber'),
                ].join(_separator),
              ),
            ),
          ],
          PatientClash() => [Text(l.assistantCardsClashPatient)],
        },
        Text(_slotText(context, clash.slot), style: _bold),
        if (clash case DoctorClash(:final taken) when taken.isNotEmpty)
          _Muted(l.assistantCardsClashTaken(times: [for (final at in taken) DateText(l).time(at)].join(_separator))),
      ],
    );
  }
}

/// The other computers could not be checked (desktop FR-38).
class _NotChecked extends StatelessWidget {
  const _NotChecked(this.lastSyncedAt);

  final DateTime lastSyncedAt;

  @override
  Widget build(BuildContext context) {
    final l = context.l;
    return _AmberBlock(
      children: [
        Text(l.assistantCardsNotChecked),
        _Muted(
          lastSyncedAt.millisecondsSinceEpoch > 0
              ? l.assistantCardsLastSync(when: _dateAndTime(context, lastSyncedAt))
              : l.assistantCardsNeverSynced,
        ),
      ],
    );
  }
}

/// «برگرداندن» with its deadline: one tap (D-091). At the deadline the button goes and the line says so.
class UndoRow extends StatefulWidget {
  const UndoRow({super.key, required this.until, required this.onUndo, this.expired});

  final DateTime until;
  final VoidCallback? onUndo;

  /// What to do after the deadline; without it, about an appointment.
  final String? expired;

  @override
  State<UndoRow> createState() => _UndoRowState();
}

class _UndoRowState extends State<UndoRow> {
  static const _minute = Duration(minutes: 1);

  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _schedule();
  }

  /// Repaints once a minute until the deadline.
  void _schedule() {
    final left = widget.until.difference(DateTime.now());
    if (left <= Duration.zero) return;
    _timer = Timer(left < _minute ? left : _minute, () {
      setState(() {});
      _schedule();
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l;
    final left = widget.until.difference(DateTime.now());
    if (left <= Duration.zero) return _Muted(widget.expired ?? l.assistantCardsUndoExpired);
    final minutes = (left.inSeconds / Duration.secondsPerMinute).ceil();
    return Wrap(
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 8,
      runSpacing: 4,
      children: [
        OutlinedButton.icon(
          key: const Key('undo'),
          onPressed: widget.onUndo,
          icon: const Icon(Icons.undo, size: 18),
          label: Text(l.assistantCardsUndo),
        ),
        _Muted(l.assistantCardsUndoUntil(minutes: '$minutes', time: DateText(l).time(widget.until))),
      ],
    );
  }
}
