part of 'assistant_card.dart';

/// Keys under `payments.methods`, in the desktop's order.
const paymentMethods = ['cash', 'pos', 'cardToCard', 'accountTransfer', 'bankTransfer', 'online', 'cheque', 'other'];

/// A payment (spec-payment-doctor.md FR-116 to FR-121). Every amount is the computer's own text.
class _PaymentView extends StatelessWidget {
  const _PaymentView({required this.card, required this.controller});

  final PaymentCard card;
  final AppController controller;

  bool get _enabled => controller.canDecide;

  bool get _onComputer => controller.chat.busy;

  /// The tap went out and the link broke before its answer: recorded or not, only the computer knows.
  bool _unknown(String? token) => token != null && controller.tapped == token && controller.reconnecting;

  @override
  Widget build(BuildContext context) {
    final l = context.l;
    return switch (card) {
      final PaymentAmountCard card => _whichAmount(context, card),
      final PaymentConfirmCard card => _ConfirmPayment(
        key: ValueKey(card.token),
        card: card,
        enabled: _enabled,
        onComputer: _onComputer,
        unknown: _unknown(card.token),
        lost: controller.lostPayment == card.token,
        onRecord: (method, advance) => controller.pay(card.token, method: method, advance: advance),
        onDismiss: () => controller.decide(card.token, confirm: false),
      ),
      // None of the amounts: nothing was recorded, and nothing waits.
      PaymentFormCard(:final patient, reason: PaymentFormReason.amount) => _Frame(
        tone: _Tone.off,
        icon: Icons.close,
        title: l.assistantPaymentNotRecorded,
        children: [_Patient(patient), Text(l.mobilePaymentNoAmount)],
      ),
      final PaymentFormCard card => _onComputerOnly(context, card),
      final PaymentRecordedCard card => _recorded(context, card),
      PaymentClosedCard(:final patient, :final amount, :final undone) => _Frame(
        tone: _Tone.off,
        icon: undone ? Icons.undo : Icons.close,
        title: undone ? l.assistantPaymentUndone : l.assistantPaymentNotRecorded,
        children: [
          _Patient(patient),
          _Amount(amount, look: _Tone.off, struck: undone),
        ],
      ),
    };
  }

  /// FR-104: the app does not guess; the picked amount comes back as a card to confirm.
  Widget _whichAmount(BuildContext context, PaymentAmountCard card) {
    final l = context.l;
    return _Frame(
      tone: _Tone.pending,
      title: l.assistantPaymentWhichAmount,
      icon: Icons.help_outline,
      children: [
        _Patient(card.patient),
        if (_onComputer)
          _Note(l.mobileChatsCardOnComputer, icon: Icons.desktop_windows_outlined)
        else ...[
          for (final (:token, :amount) in card.options)
            OutlinedButton(
              key: ValueKey(token),
              style: OutlinedButton.styleFrom(
                alignment: AlignmentDirectional.centerStart,
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              ),
              onPressed: _enabled ? () => controller.decide(token, confirm: true) : null,
              child: _AmountLines(amount, size: 20),
            ),
          OutlinedButton(
            key: const Key('chooseNone'),
            onPressed: _enabled ? () => controller.decide(card.noneToken, confirm: true) : null,
            child: Text(l.assistantCardsChooserNone),
          ),
        ],
      ],
    );
  }

  /// The phone has no payment form: the way to it on the computer, and no button.
  Widget _onComputerOnly(BuildContext context, PaymentFormCard card) {
    final l = context.l;
    final refund = card.reason == PaymentFormReason.refund;
    return _Frame(
      icon: Icons.desktop_windows_outlined,
      title: refund ? l.paymentsDialogRefundTitle : l.paymentsDialogAddTitle,
      children: [
        _Patient(card.patient),
        // An amount read from a photo is not shown: it cannot be recorded from here.
        if (card.amount case final amount? when card.reason != PaymentFormReason.photo)
          _Amount(amount, look: _Tone.pending, label: refund ? l.paymentsFieldsRefundAmount : null),
        Text(card.reason == PaymentFormReason.photo ? l.mobilePaymentPhoto : l.mobilePaymentOnComputer),
      ],
    );
  }

  Widget _recorded(BuildContext context, PaymentRecordedCard card) {
    final l = context.l;
    if (_unknown(card.undoToken)) {
      return _Frame(
        tone: _Tone.waiting,
        icon: Icons.schedule,
        title: l.mobilePaymentUndoTitle,
        children: [
          _Patient(card.patient),
          _Amount(card.amount, look: _Tone.done),
          _AmberBlock(children: [Text(l.mobilePaymentUnknown)]),
        ],
      );
    }
    final dates = DateText(l);
    final time = dates.time(card.paidAt);
    final isToday = DateUtils.isSameDay(card.paidAt, DateTime.now());
    return _Frame(
      tone: _Tone.done,
      icon: Icons.check_circle_outline,
      title: l.assistantPaymentRecorded,
      children: [
        _Patient(card.patient),
        _Amount(card.amount, look: _Tone.done),
        _Facts([
          (l.paymentsFieldsMethod, context.message('payments.methods.${card.method}')),
          (
            l.paymentsFieldsPaidOn,
            isToday ? l.assistantPaymentTodayAt(time: time) : '${dates.date(card.paidAt)}$_separator$time',
          ),
        ]),
        if ((card.undoToken, card.undoUntil) case (final token?, final until?) when !_onComputer)
          UndoRow(
            key: ValueKey(token),
            until: until,
            expired: l.mobilePaymentUndoOver,
            onUndo: _enabled ? () => controller.undo(token) : null,
          ),
      ],
    );
  }
}

/// «این دریافتی ثبت شود؟» The method and the tick are all the phone adds (FR-117).
class _ConfirmPayment extends StatefulWidget {
  const _ConfirmPayment({
    super.key,
    required this.card,
    required this.enabled,
    required this.onComputer,
    required this.unknown,
    required this.lost,
    required this.onRecord,
    required this.onDismiss,
  });

  final PaymentConfirmCard card;
  final bool enabled;
  final bool onComputer;
  final bool unknown;

  /// The last tap did not reach the computer.
  final bool lost;
  final void Function(String method, bool advance) onRecord;
  final VoidCallback onDismiss;

  @override
  State<_ConfirmPayment> createState() => _ConfirmPaymentState();
}

class _ConfirmPaymentState extends State<_ConfirmPayment> {
  late String? _method = widget.card.method;

  /// The eight methods are open: none was said, or «تغییر».
  late bool _choosing = _method == null;
  bool _advance = false;

  static const _twoColumns = 240.0;

  @override
  Widget build(BuildContext context) {
    final l = context.l;
    final card = widget.card;
    final method = _method;
    final repeated = card.repeated;
    final onRecord = widget.enabled && method != null && (card.excess == null || _advance)
        ? () => widget.onRecord(method, _advance)
        : null;
    final label = Text(
      repeated == null || widget.unknown ? l.assistantPaymentRecord : l.assistantPaymentRecordAnyway,
      textAlign: TextAlign.center,
    );
    const recordKey = Key('recordPayment');
    return _Frame(
      tone: widget.unknown ? _Tone.waiting : _Tone.pending,
      icon: widget.unknown ? Icons.schedule : Icons.receipt_long_outlined,
      title: widget.unknown ? l.assistantPaymentRecord : l.assistantPaymentTitle,
      children: [
        _Patient(card.patient),
        _Amount(card.amount, look: _Tone.pending),
        if (widget.unknown) _AmberBlock(children: [Text(l.mobilePaymentUnknown)]),
        if (widget.lost) _AmberBlock(children: [Text(l.mobilePaymentNotArrived)]),
        if (card.changed) _AmberBlock(children: [Text(l.assistantPaymentChanged)]),
        if (repeated != null)
          _AmberBlock(
            children: [
              Text(l.assistantPaymentRepeated(time: DateText(l).time(repeated.at), name: repeated.recordedBy)),
            ],
          ),
        if (card.excess case final excess?) _over(context, excess),
        if (_choosing) _methods(context) else _chosen(context, method!),
        _Facts([
          (l.paymentsFieldsPaidOn, l.dateFieldToday),
          (card.debt.credit ? l.visitCloseoutBillCreditBefore : l.visitCloseoutBillDebtBefore, card.debt.amount),
          (card.remainder.credit ? l.visitCloseoutBillCredit : l.visitCloseoutBillRemaining, card.remainder.amount),
        ]),
        _Muted(l.mobilePaymentConnectedComputer),
        if (widget.onComputer)
          _Note(l.mobileChatsCardOnComputer, icon: Icons.desktop_windows_outlined)
        else ...[
          Row(
            spacing: 8,
            children: [
              Expanded(
                // Recording the same amount again is allowed but never the prominent choice.
                child: repeated == null
                    ? FilledButton(key: recordKey, onPressed: onRecord, child: label)
                    : OutlinedButton(key: recordKey, onPressed: onRecord, child: label),
              ),
              Expanded(
                child: OutlinedButton(
                  key: const Key('dismiss'),
                  onPressed: widget.enabled ? widget.onDismiss : null,
                  child: Text(l.assistantCardsConfirmDismiss),
                ),
              ),
            ],
          ),
          if (method == null) _Note(l.assistantPaymentMethodMissing),
        ],
      ],
    );
  }

  Widget _over(BuildContext context, String excess) {
    final l = context.l;
    return _AmberBlock(
      children: [
        Text(l.visitCloseoutPayOver(extra: excess)),
        CheckboxListTile(
          key: const Key('advance'),
          value: _advance,
          onChanged: widget.enabled ? (ticked) => setState(() => _advance = ticked!) : null,
          controlAffinity: ListTileControlAffinity.leading,
          contentPadding: EdgeInsets.zero,
          horizontalTitleGap: 4,
          title: Text(l.visitCloseoutPayAdvance, style: _bold),
        ),
        if (!_advance) _Muted(l.visitCloseoutPayAdvanceRequired),
      ],
    );
  }

  Widget _chosen(BuildContext context, String method) {
    final l = context.l;
    return Row(
      spacing: 8,
      children: [
        Expanded(
          child: Wrap(
            spacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              _Muted(l.paymentsFieldsMethod),
              Text(context.message('payments.methods.$method'), style: _bold),
            ],
          ),
        ),
        TextButton(
          key: const Key('changeMethod'),
          onPressed: widget.enabled ? () => setState(() => _choosing = true) : null,
          child: Text(l.mobilePaymentChangeMethod),
        ),
      ],
    );
  }

  Widget _methods(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    spacing: 6,
    children: [
      _Muted(context.l.paymentsFieldsMethod),
      LayoutBuilder(
        builder: (context, box) {
          final columns = box.maxWidth < _twoColumns ? 1 : 2;
          return Column(
            spacing: 6,
            children: [
              for (var start = 0; start < paymentMethods.length; start += columns)
                IntrinsicHeight(
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    spacing: 6,
                    children: [
                      for (final method in paymentMethods.skip(start).take(columns))
                        Expanded(child: _option(context, method)),
                    ],
                  ),
                ),
            ],
          );
        },
      ),
    ],
  );

  Widget _option(BuildContext context, String method) {
    final colors = AppColors.of(context);
    final chosen = _method == method;
    return Semantics(
      inMutuallyExclusiveGroup: true,
      checked: chosen,
      child: OutlinedButton(
        key: Key('method.$method'),
        style: OutlinedButton.styleFrom(
          minimumSize: const Size(0, 48),
          alignment: AlignmentDirectional.centerStart,
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          backgroundColor: chosen ? colors.primary.withValues(alpha: 0.1) : null,
          side: chosen ? BorderSide(color: colors.primary, width: 1.5) : null,
        ),
        onPressed: widget.enabled ? () => setState(() => _method = method) : null,
        child: Row(
          spacing: 8,
          children: [
            Icon(chosen ? Icons.radio_button_checked : Icons.radio_button_unchecked, size: 18),
            Expanded(
              child: Text(
                context.message('payments.methods.$method'),
                style: const TextStyle(fontSize: 14, height: 1.5),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The amount in figures, in words and in the other unit: a wrong number of zeros shows in the words, a mixed-up
/// unit in the last line (FR-103).
class _AmountLines extends StatelessWidget {
  const _AmountLines(this.amount, {this.size = 24, this.struck = false});

  final AmountText amount;
  final double size;
  final bool struck;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(
        amount.main,
        style: TextStyle(
          fontSize: size,
          fontWeight: FontWeight.w700,
          height: 1.5,
          decoration: struck ? TextDecoration.lineThrough : null,
        ),
      ),
      Text(amount.words, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600, height: 1.6)),
      if (amount.other case final other?)
        Text(context.l.assistantPaymentEquals(amount: other), style: const TextStyle(fontSize: 13, height: 1.6)),
    ],
  );
}

class _Amount extends StatelessWidget {
  const _Amount(this.amount, {required this.look, this.label, this.struck = false});

  final AmountText amount;
  final _Tone look;
  final String? label;
  final bool struck;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    final off = look == _Tone.off;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: off ? colors.muted : (look == _Tone.done ? AppColors.emerald : colors.primary).withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(10),
      ),
      child: DefaultTextStyle.merge(
        style: TextStyle(color: off ? colors.mutedForeground : null),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (label case final label?) _Muted(label),
            _AmountLines(amount, struck: struck),
          ],
        ),
      ),
    );
  }
}

/// Short labels with their values, as many beside each other as fit.
class _Facts extends StatelessWidget {
  const _Facts(this.rows);

  final List<(String label, String value)> rows;

  @override
  Widget build(BuildContext context) => Wrap(
    spacing: 22,
    runSpacing: 4,
    children: [
      for (final (label, value) in rows)
        MergeSemantics(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _Muted(label),
              Text(value, style: _bold),
            ],
          ),
        ),
    ],
  );
}
