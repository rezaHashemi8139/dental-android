import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';

import 'assistant_models.dart';
import 'bridge_client.dart';

/// What the next search finds.
enum DemoSearch { found, single, noComputer, noAccount, computerOlder, phoneOlder, versionUnclear }

/// How the next login ends; [withHistory] opens an earlier conversation that is still open (FR-22).
enum DemoLogin {
  ok,
  withHistory,
  withLongHistory,
  notOpen,
  wrongPassword,
  locked,
  role,
  noSignedUsername,
  computerOlder,
  phoneOlder,
  versionUnclear,
  notOpenComputerOlder,
}

/// The codes [FakeBridgeClient.submitQr] knows; any other text counts as the right code.
enum DemoScan { right, wrongComputer, expired, cancelled }

/// How the next message is answered.
enum DemoTurn {
  book,
  move,
  cancel,
  clash,
  notChecked,
  chooser,
  meantPatient,
  meantDoctor,
  dayList,
  patient,
  notFound,
  notFoundNoCreate,
  tooMany,
  unknownCard,
  denied,
  automatic,
  dateChoice,
  timeChoice,
  retry,
  busy,
  conversationEnd,
  payment,
  paymentNoMethod,
  paymentOver,
  paymentAmount,
  paymentPhoto,
  paymentRefund,
}

enum DemoLink {
  offline,
  drop,

  /// The link drops with the next tap on a payment card, which arrives all the same.
  dropDuringTap,
  longDrop,
  dropWithReload,
  lost,
  appClosed,
  locked,
  replaced,
  roleRemoved,
  roleRemovedWhileAway,
  byComputer,
  busy,
  gone,
}

/// How the next reading of the list ends.
enum DemoChats { failed, empty }

/// The invented people and lines the fake shows (from the locale in the app, so names are Persian there).
class DemoPeople {
  const DemoPeople({
    this.colleague1 = 'Colleague One',
    this.colleague2 = 'Doctor Two',
    this.colleague3 = 'Doctor With A Very Long Full Name Three',
    this.patientFirst = 'Test',
    this.patientLast = 'Patient',
    this.father1 = 'Father One',
    this.father2 = 'Father Two',
    this.other = 'Other Patient',
    this.missingFirst = 'Missing',
    this.missingLast = 'Person',
    this.alert1 = 'Allergy',
    this.alert2 = 'Condition',
    this.request = 'Book an appointment.',
    this.reply = 'Done.',
    this.spoken = 'Book an appointment, please.',
    this.amount = const AmountText(main: '2,000,000 T', words: 'two million', other: '20,000,000 R'),
    this.smallAmount = const AmountText(main: '500,000 T', words: 'five hundred thousand', other: '5,000,000 R'),
    this.debt = '5,000,000 T',
    this.remainder = '3,000,000 T',
  });

  final String colleague1;
  final String colleague2;
  final String colleague3;
  final String patientFirst;
  final String patientLast;
  final String father1;
  final String father2;
  final String other;
  final String missingFirst;
  final String missingLast;
  final String alert1;
  final String alert2;
  final String request;
  final String reply;

  /// What the pretended recording says.
  final String spoken;
  final AmountText amount;
  final AmountText smallAmount;
  final String debt;
  final String remainder;
}

/// A conversation the pretended computer keeps.
class _StoredChat {
  _StoredChat(this.id, this.title, this.updatedAt, this.messages);

  final String id;
  final String title;
  DateTime updatedAt;
  final List<HistoryItem> messages;
}

/// Drives every state of the UI without a computer, for the tests and the demo. It opens no
/// connection, and refuses to exist in a release build. The demo bar (lib/demo/) shows on every screen while this client is in use, and its list
/// picks what happens next.
class FakeBridgeClient implements BridgeClient {
  FakeBridgeClient({
    this.people = const DemoPeople(),
    this.step = const Duration(milliseconds: 600),
    this.searchTime = const Duration(milliseconds: 1500),
    @visibleForTesting bool releaseMode = kReleaseMode,
  }) {
    // Any password "works" here and the bookings are invented: never in an app that can reach a clinic.
    if (kReleaseMode || releaseMode) throw StateError('The fake bridge client does not run in a release build');
    _discovery = StreamController<Discovery>.broadcast(onListen: () => _discovery.add(_current));
    unawaited(searchAgain());
  }

  final DemoPeople people;

  /// Pause between the steps of a fake turn.
  final Duration step;
  final Duration searchTime;

  static const username = 'n.tavakoli';
  static const wrongPassword = 'wrong';
  static const maxWrongPasswords = 5;
  static const lockMinutes = 5;
  static const qrTime = Duration(minutes: 2);
  static const undoTime = Duration(minutes: 5);
  static const offlineTime = Duration(seconds: 15);
  static const dropTime = Duration(seconds: 5);

  /// Longer than the phone keeps what it shows (FR-19).
  static const longDropTime = Duration(minutes: 2, seconds: 15);

  /// As the computer: one more request at the same moment is refused.
  static const maxRequests = 8;

  /// Messages of a conversation read at once, and rows of the list.
  static const messagePage = 100;
  static const chatPage = 20;
  static const longChat = 250;

  /// Picking it from the list finds it locked meanwhile (AC-10).
  static const staleComputer = 'pc-2';

  /// Always busy with another phone's code (AC-15).
  static const busyComputer = 'pc-3';

  late final computers = [
    Computer(id: 'pc-1', fullName: people.colleague1, hostname: 'DESKTOP-7F3K2QJ', known: true),
    Computer(id: staleComputer, fullName: people.colleague1, hostname: 'DESKTOP-M2R8XKD', known: true),
    Computer(id: busyComputer, fullName: people.colleague2, hostname: 'DESKTOP-4HN0QWE', known: true),
    Computer(id: 'pc-4', fullName: people.colleague3, hostname: 'RECEPTION-WORKSTATION-02', known: false),
  ];

  late final _patient = PatientView(
    id: 'p1',
    firstName: people.patientFirst,
    lastName: people.patientLast,
    fatherName: people.father1,
    fileNumber: 1248,
    maskedPhone: '…4521',
    nextAppointment: _dayAt(7, 16),
  );
  late final _namesake = PatientView(
    id: 'p2',
    firstName: people.patientFirst,
    lastName: people.patientLast,
    fatherName: people.father2,
    fileNumber: 3310,
    maskedPhone: '…9902',
  );

  late final StreamController<Discovery> _discovery;
  final _qrClosed = StreamController<QrCloseReason>.broadcast();

  /// The open session and its events; null when there is none.
  Session? _open;

  /// What the computer keeps, newest activity first, and the one on the phone; null for an empty new one.
  late final List<_StoredChat> _chats = [
    for (var i = 1; i <= 26; i++)
      _StoredChat(
        'chat-$i',
        // One without text has no title.
        i == 4 ? '' : (i.isOdd ? people.request : people.reply),
        DateTime.now().subtract(Duration(hours: 9 * i)),
        _history,
      ),
  ];
  _StoredChat? _chat;

  /// The phone dropped its conversation while the link was down.
  bool _forgotten = false;
  bool _linkDown = false;
  StreamController<SessionEvent>? _events;
  Discovery _current = const Discovery(DiscoveryStatus.searching);

  DemoSearch search = DemoSearch.found;
  DemoLogin? nextLogin;
  DemoTurn nextTurn = DemoTurn.book;
  DemoChats? nextChats;

  List<Computer> _listed = const [];
  int _searches = 0;
  int _wrongInARow = 0;
  int _tokens = 0;
  int _turns = 0;
  Computer? _qrTarget;
  Timer? _qrTimer;
  final _linkTimers = <Timer>[];
  bool _visible = true;
  int _requests = 0;
  Completer<void>? _stop;

  /// What each card button does, by its token.
  final _actions = <String, CardAction>{};

  /// Buttons whose answer is only the next sentence, as with "did you mean".
  final _picks = <String>{};

  /// The payments that can be recorded or taken back, by their token.
  final _payments = <String, AmountText>{};
  static const _noAmount = 'token-no-amount';
  bool _dropAtTap = false;
  MediaAccess _media = const MediaAccess(photos: 3, voice: true);

  @override
  Stream<Discovery> get discovery => _discovery.stream;

  @override
  Stream<QrCloseReason> get qrClosed => _qrClosed.stream;

  void _setDiscovery(Discovery value) {
    _current = value;
    _discovery.add(value);
  }

  @override
  Future<void> setVisible({required bool visible}) async {
    if (visible == _visible) return;
    _visible = visible;
    if (!visible) {
      _searches++;
    } else if (_open == null) {
      unawaited(searchAgain());
    }
  }

  @override
  Future<void> searchAgain() async {
    final mine = ++_searches;
    _setDiscovery(const Discovery(DiscoveryStatus.searching));
    await Future<void>.delayed(searchTime);
    if (mine != _searches) return;
    _listed = switch (search) {
      DemoSearch.found => computers,
      DemoSearch.single => [computers.first],
      _ => const [],
    };
    _setDiscovery(switch (search) {
      DemoSearch.found || DemoSearch.single => Discovery(DiscoveryStatus.found, _listed),
      DemoSearch.noComputer => const Discovery(DiscoveryStatus.noComputer),
      DemoSearch.noAccount => const Discovery(DiscoveryStatus.noAccount),
      DemoSearch.computerOlder => const Discovery.otherVersion(OtherVersion.computerOlder),
      DemoSearch.phoneOlder => const Discovery.otherVersion(OtherVersion.phoneOlder),
      DemoSearch.versionUnclear => const Discovery.otherVersion(OtherVersion.unclear),
    });
  }

  @override
  Future<ConnectOutcome> login(String username, String password) async {
    await Future<void>.delayed(step);
    final result = nextLogin ?? _checkTyped(username, password);
    nextLogin = null;
    switch (result) {
      case DemoLogin.ok:
        _wrongInARow = 0;
        return Connected(_connect(computers.first));
      case DemoLogin.withHistory:
        return Connected(_connect(computers.first, chat: _chats.firstOrNull));
      case DemoLogin.withLongHistory:
        _chats.insert(0, _StoredChat('long', people.request, DateTime.now(), _longHistory));
        return Connected(_connect(computers.first, chat: _chats.first));
      case DemoLogin.notOpen:
        return const Refused(RefusalReason.notOpen);
      case DemoLogin.wrongPassword:
        _wrongInARow++;
        return const Refused(RefusalReason.wrongPassword);
      case DemoLogin.locked:
        return const Refused(RefusalReason.locked, lockMinutes: lockMinutes);
      case DemoLogin.role:
        return const Refused(RefusalReason.roleNotAllowed);
      case DemoLogin.noSignedUsername:
        return const Refused(RefusalReason.noSignedUsername);
      case DemoLogin.computerOlder:
        return const Refused(RefusalReason.otherVersion, otherVersion: OtherVersion.computerOlder);
      case DemoLogin.phoneOlder:
        return const Refused(RefusalReason.otherVersion, otherVersion: OtherVersion.phoneOlder);
      case DemoLogin.versionUnclear:
        return const Refused(RefusalReason.otherVersion, otherVersion: OtherVersion.unclear);
      case DemoLogin.notOpenComputerOlder:
        return const Refused(RefusalReason.notOpen, otherVersion: OtherVersion.computerOlder);
    }
  }

  DemoLogin _checkTyped(String typed, String password) {
    if (typed.trim().toLowerCase() != username) return DemoLogin.notOpen;
    if (_wrongInARow >= maxWrongPasswords) return DemoLogin.locked;
    return password == wrongPassword ? DemoLogin.wrongPassword : DemoLogin.ok;
  }

  /// A new session first ends the one before it (MC-10).
  Session _connect(Computer computer, {_StoredChat? chat}) {
    _closeSession();
    _chat = chat;
    final events = _events = StreamController<SessionEvent>();
    return _open = Session(
      events: events.stream,
      fullName: computer.fullName,
      hostname: computer.hostname,
      media: _media,
      conversation: _view(),
    );
  }

  /// Whether the computer takes photos and sound.
  void playMedia({required bool on}) {
    _media = on ? const MediaAccess(photos: 3, voice: true) : const MediaAccess();
    _send(MediaAccessChanged(_media));
  }

  static const _speechOffer = SpeechOffer(version: '1.0.0', size: 230 * 1024 * 1024);

  /// The computer cannot turn speech into text before it has downloaded what does.
  void playNoSpeech() => _setSpeech(const SpeechModel(installed: false, offer: _speechOffer));

  void _setSpeech(SpeechModel speech) {
    _media = MediaAccess(photos: 3, voice: speech.installed, speech: speech);
    _send(MediaAccessChanged(_media));
  }

  @override
  Future<void> installSpeechModel() async {
    for (var percent = 0; percent < 100; percent += 20) {
      _setSpeech(SpeechModel(installed: false, offer: _speechOffer, downloading: percent));
      await Future<void>.delayed(step);
    }
    _setSpeech(const SpeechModel(installed: true));
  }

  int _offers = 0;

  /// The computer offers a file.
  void playFile({String name = 'radiography.jpg', int size = 3 * 1024 * 1024}) =>
      _send(FileOffered(++_offers, name: name, size: size));

  /// Completed when the colleague stops the file on its way, by its direction.
  Completer<void>? _stopSending;
  Completer<void>? _stopTaking;
  static const _filePiece = 256 * 1024;

  /// Moves [size] bytes, a piece per [step].
  Future<void> _move(int size, Completer<void> stop, Future<void> Function(int length) piece) async {
    for (var done = 0; done < size; done += _filePiece) {
      await Future<void>.delayed(step);
      if (stop.isCompleted) throw BridgeFailure.stopped;
      await piece(min(_filePiece, size - done));
    }
  }

  @override
  Future<void> sendFile(
    String name,
    int size,
    FileReader content, {
    void Function()? onAccepted,
    void Function(int bytes)? onProgress,
  }) async {
    final stop = _stopSending = Completer();
    await Future<void>.delayed(step);
    if (stop.isCompleted) throw BridgeFailure.stopped;
    onAccepted?.call();
    var sent = 0;
    await _move(size, stop, (length) async => onProgress?.call(sent += (await content.read(length)).length));
  }

  @override
  Future<void> stopSending() async => _stopSending?.complete();

  @override
  Future<void> takeFile(int file, FileWriter target, {void Function(int bytes)? onProgress}) async {
    final stop = _stopTaking = Completer();
    var written = 0;
    try {
      await _move(3 * 1024 * 1024, stop, (length) async {
        await target.write(Uint8List(length));
        onProgress?.call(written += length);
      });
      await target.finish();
    } catch (_) {
      await target.discard();
      rethrow;
    }
  }

  @override
  Future<void> declineFile(int file) async {}

  @override
  Future<void> stopTaking() async => _stopTaking?.complete();

  void _send(SessionEvent event) => _events?.add(event);

  /// The conversation on the phone as the computer sends it.
  ConversationView? _view({ConversationState state = ConversationState.open, List<AssistantEvent> live = const []}) =>
      switch (_chat) {
        final chat? => ConversationView(
          id: chat.id,
          state: state,
          part: _part(chat, chat.messages.length + 1),
          live: live,
        ),
        null => null,
      };

  static HistoryPart _part(_StoredChat chat, int before) {
    final end = before - 1;
    final start = max(0, end - messagePage);
    return HistoryPart(messages: chat.messages.sublist(start, end), from: start + 1, more: start > 0);
  }

  void _show(_StoredChat? chat) {
    _actions.clear();
    _payments.clear();
    _chat = chat;
    _send(ConversationOpened(_view()));
  }

  _StoredChat _find(String id) => _chats.firstWhere(
    (chat) => chat.id == id,
    orElse: () => throw const BridgeFailure('assistant.errors.conversationNotFound'),
  );

  void _endSession(EndReason reason) {
    _send(SessionEnded(reason));
    _closeSession();
  }

  /// Nothing of the session comes after this.
  void _closeSession() {
    for (final timer in _linkTimers) {
      timer.cancel();
    }
    _linkTimers.clear();
    _actions.clear();
    _payments.clear();
    _chat = null;
    _forgotten = false;
    _linkDown = false;
    unawaited(_events?.close());
    _events = null;
    _open = null;
    unawaited(stopTurn());
  }

  List<HistoryItem> get _longHistory => [
    for (var i = 0; i < longChat; i++)
      HistoryText(fromColleague: i.isEven, text: i.isEven ? people.request : List.filled(20, people.reply).join(' ')),
  ];

  /// A booking that went through, then a card nobody answered in time.
  List<HistoryItem> get _history {
    final now = DateTime.now();
    return [
      HistoryText(fromColleague: true, text: people.request, at: now.subtract(const Duration(minutes: 20))),
      const HistoryCard(tool: 'create_appointment', outcome: 'succeeded'),
      HistoryText(fromColleague: false, text: people.reply),
      HistoryText(fromColleague: true, text: people.request, at: now.subtract(const Duration(minutes: 10))),
      const HistoryCard(tool: 'create_appointment', outcome: 'expired'),
    ];
  }

  @override
  Future<QrRequestOutcome> requestQr(String computerId) async {
    await Future<void>.delayed(step);
    if (computerId == busyComputer) return QrRequestOutcome.busy;
    if (!computers.firstWhere((computer) => computer.id == computerId).known) return QrRequestOutcome.loginFirst;
    if (computerId == staleComputer) {
      _listed = [
        for (final computer in _listed)
          if (computer.id != staleComputer) computer,
      ];
      _setDiscovery(Discovery(DiscoveryStatus.found, _listed));
      return QrRequestOutcome.unavailable;
    }
    _qrTarget = computers.firstWhere((computer) => computer.id == computerId);
    _qrTimer?.cancel();
    _qrTimer = Timer(qrTime, () {
      _qrTarget = null;
      _qrClosed.add(QrCloseReason.expired);
    });
    return QrRequestOutcome.shown;
  }

  @override
  Future<QrSubmitOutcome> submitQr(String scannedText) async {
    await Future<void>.delayed(step);
    final target = _qrTarget;
    if (target == null || scannedText == DemoScan.expired.name) return _closeQr(QrCloseReason.expired);
    if (scannedText == DemoScan.wrongComputer.name) return const QrWrongComputer();
    if (scannedText == DemoScan.cancelled.name) return _closeQr(QrCloseReason.cancelledOnComputer);
    await closeQr();
    return QrConnected(_connect(target));
  }

  QrRejected _closeQr(QrCloseReason reason) {
    unawaited(closeQr());
    return QrRejected(reason);
  }

  @override
  Future<void> closeQr() async {
    _qrTimer?.cancel();
    _qrTarget = null;
  }

  /// One request of the open session. Its events go to that session only, also when another one opens meanwhile.
  Future<void> _request(Future<void> Function(void Function(AssistantEvent) emit) work) async {
    final events = _events;
    if (events == null) throw BridgeFailure.unexpected;
    if (_requests >= maxRequests) throw const BridgeFailure('assistant.errors.busy');
    _requests++;
    try {
      await work((event) {
        if (!events.isClosed) events.add(AssistantUpdate(event));
      });
    } finally {
      _requests--;
    }
  }

  String _token(CardAction action) {
    final token = 'token-${++_tokens}';
    _actions[token] = action;
    return token;
  }

  String _pick() {
    final token = 'pick-${++_tokens}';
    _picks.add(token);
    return token;
  }

  /// Waits one step; false when the turn was stopped meanwhile.
  Future<bool> _pause() async {
    final stop = _stop;
    await Future.any([Future<void>.delayed(step), if (stop != null) stop.future]);
    return stop == null || !stop.isCompleted;
  }

  static DateTime _dayAt(int daysFromNow, int hour) {
    final now = DateTime.now();
    return DateTime(now.year, now.month, now.day + daysFromNow, hour);
  }

  SlotView get _slot => SlotView(at: _dayAt(1, 10), doctorName: people.colleague2);

  @override
  Future<void> sendTurn(String text, {List<Uint8List> photos = const [], void Function(double sent)? onProgress}) =>
      _request((emit) async {
        if (photos.isNotEmpty) await _transfer(onProgress);
        await _turn(emit, text, nextTurn, photos: photos.length);
      });

  @override
  Future<String> transcribe(AttachmentKind kind, Uint8List sound, {void Function(double sent)? onProgress}) async {
    await _request((_) async {
      await _transfer(onProgress);
      if (!await _pause()) throw BridgeFailure.stopped;
    });
    return people.spoken;
  }

  /// Photos or sound on their way.
  Future<void> _transfer(void Function(double sent)? onProgress) async {
    _stop = Completer<void>();
    for (final sent in const [0.0, 0.5, 1.0]) {
      onProgress?.call(sent);
      if (!await _pause()) throw BridgeFailure.stopped;
    }
  }

  @override
  Future<void> discardTranscript() async {}

  /// A retry succeeds with a booking card.
  @override
  Future<void> retryTurn() => _request((emit) => _turn(emit, null, DemoTurn.book));

  Future<void> _turn(void Function(AssistantEvent) emit, String? text, DemoTurn turn, {int photos = 0}) async {
    nextTurn = DemoTurn.book;
    if (turn == DemoTurn.busy) throw const BridgeFailure('assistant.errors.busy');
    if (turn == DemoTurn.conversationEnd) {
      // The computer did not take the message: the box keeps it (desktop AC-83).
      emit(const ConversationEndedEvent());
      return;
    }
    const stopped = NoticeEvent('assistant.status.stopped');
    _stop = Completer<void>();
    _turns++;
    if (text != null) {
      if (_chat == null) _show(_StoredChat('chat-new-$_turns', text, DateTime.now(), []));
      emit(SentEvent(text, photos: photos));
      final chat = _chat!
        ..messages.add(HistoryText(fromColleague: true, text: text, at: DateTime.now(), photos: photos));
      chat.updatedAt = DateTime.now();
      _chats
        ..remove(chat)
        ..insert(0, chat);
    }
    for (final tool in ['search_patients', 'check_time']) {
      if (!await _pause()) return emit(stopped);
      emit(WorkingEvent(tool));
    }
    if (!await _pause()) return emit(stopped);
    if (turn == DemoTurn.retry) {
      emit(const NoticeEvent('assistant.reasons.unreachable', retry: true));
      return;
    }
    emit(CardEvent('call-$_turns', _cardFor(turn)));
  }

  AssistantCard _cardFor(DemoTurn turn) => switch (turn) {
    DemoTurn.book || DemoTurn.retry || DemoTurn.busy || DemoTurn.conversationEnd => _confirm(CardAction.create),
    DemoTurn.move => _confirm(CardAction.move),
    DemoTurn.cancel => _confirm(CardAction.cancel),
    DemoTurn.clash => _confirm(
      CardAction.create,
      reasons: const ['clash'],
      clash: DoctorClash(_slot, patientName: people.other, fileNumber: 877, taken: [_dayAt(1, 9), _dayAt(1, 10)]),
    ),
    DemoTurn.notChecked => _confirm(
      CardAction.create,
      reasons: const ['notChecked'],
      lastSyncedAt: DateTime.now().subtract(const Duration(minutes: 12)),
    ),
    DemoTurn.chooser => ChooserCard(
      noneToken: _token(CardAction.undo),
      rows: [
        ChooserRow(token: _token(CardAction.create), patient: _patient, booking: _slot),
        ChooserRow(token: _token(CardAction.create), patient: _namesake, booking: _slot, warnings: const ['sameDay']),
      ],
    ),
    DemoTurn.meantPatient => ChooserCard(
      asks: ChooserAsks.meantPatient,
      noneToken: _pick(),
      rows: [ChooserRow(token: _pick(), patient: _patient)],
    ),
    DemoTurn.meantDoctor => ChooserCard(
      asks: ChooserAsks.meantDoctor,
      noneToken: _pick(),
      rows: [
        ChooserRow(
          token: _pick(),
          patient: PatientView(id: 'd1', firstName: people.colleague2, lastName: ''),
        ),
      ],
    ),
    DemoTurn.dayList => AppointmentsCard(
      rows: [
        AppointmentView(
          id: 'a1',
          patient: _patient,
          slot: SlotView(at: _dayAt(1, 9), doctorName: people.colleague2),
        ),
        AppointmentView(
          id: 'a2',
          patient: _namesake,
          slot: SlotView(at: _dayAt(1, 11)),
        ),
      ],
    ),
    DemoTurn.patient => PatientCard(
      patient: _patient,
      alerts: [
        MedicalAlertView(severity: 'critical', title: people.alert1),
        MedicalAlertView(severity: 'warning', title: people.alert2),
      ],
    ),
    DemoTurn.notFound || DemoTurn.notFoundNoCreate => NotFoundCard(
      firstName: people.missingFirst,
      lastName: people.missingLast,
      mayCreatePatients: turn == DemoTurn.notFound,
    ),
    DemoTurn.tooMany => const TooManyCard(),
    DemoTurn.unknownCard => const UnknownCard(),
    DemoTurn.denied => const DeniedCard('ai.appointments.cancel'),
    DemoTurn.automatic => _done(CardAction.create, automatic: true),
    DemoTurn.dateChoice => DateChoiceCard([_dayAt(1, 0), _dayAt(8, 0)]),
    DemoTurn.timeChoice => const TimeChoiceCard(['10:00', '22:00']),
    DemoTurn.payment => _confirmPayment(people.amount, method: 'cash'),
    DemoTurn.paymentNoMethod => _confirmPayment(people.amount),
    DemoTurn.paymentOver => PaymentConfirmCard(
      _patient,
      token: _payToken(people.amount),
      amount: people.amount,
      method: 'pos',
      debt: (amount: people.smallAmount.main, credit: false),
      remainder: (amount: people.remainder, credit: true),
      excess: people.remainder,
      repeated: (at: _dayAt(0, 9), recordedBy: people.colleague1),
    ),
    DemoTurn.paymentAmount => PaymentAmountCard(
      _patient,
      options: [
        for (final amount in [people.smallAmount, people.amount]) (token: _payToken(amount), amount: amount),
      ],
      noneToken: _noAmount,
    ),
    DemoTurn.paymentPhoto => PaymentFormCard(_patient, PaymentFormReason.photo),
    DemoTurn.paymentRefund => PaymentFormCard(_patient, PaymentFormReason.refund, amount: people.smallAmount),
  };

  String _payToken(AmountText amount) {
    final token = 'token-${++_tokens}';
    _payments[token] = amount;
    return token;
  }

  PaymentConfirmCard _confirmPayment(AmountText amount, {String? method}) => PaymentConfirmCard(
    _patient,
    token: _payToken(amount),
    amount: amount,
    method: method,
    debt: (amount: people.debt, credit: false),
    remainder: (amount: people.remainder, credit: false),
  );

  @override
  Future<void> pay(String token, {required String method, required bool advance}) => _tap((emit) {
    final amount = _payments.remove(token);
    if (amount == null) throw const BridgeFailure('assistant.errors.cardExpired');
    emit(
      CardEvent(
        'call-$_turns',
        PaymentRecordedCard(
          _patient,
          amount: amount,
          method: method,
          paidAt: DateTime.now(),
          undoToken: _payToken(amount),
          undoUntil: DateTime.now().add(undoTime),
        ),
      ),
    );
    emit(TextEvent(people.reply));
  });

  /// A tap on a payment card. When the link drops with it, its answer comes with the link.
  Future<void> _tap(void Function(void Function(AssistantEvent) emit) answer) => _request((emit) async {
    if (_dropAtTap) {
      _dropAtTap = false;
      final back = Completer<void>();
      _drop(() {
        _back();
        back.complete();
      });
      await back.future;
    }
    await Future<void>.delayed(step);
    answer(emit);
  });

  ConfirmCard _confirm(
    CardAction action, {
    List<String> reasons = const [],
    ClashView? clash,
    DateTime? lastSyncedAt,
  }) => ConfirmCard(
    token: _token(action),
    action: action,
    patient: _patient,
    current: action == CardAction.create ? null : SlotView(at: _dayAt(1, 16), doctorName: people.colleague2),
    proposed: action == CardAction.cancel ? null : _slot,
    reasons: reasons,
    clash: clash,
    lastSyncedAt: lastSyncedAt,
  );

  /// Undo is offered on a booking only.
  DoneCard _done(CardAction action, {bool automatic = false}) => DoneCard(
    action: action,
    patient: _patient,
    slot: _slot,
    automatic: automatic,
    undoToken: action == CardAction.create ? _token(CardAction.undo) : null,
    undoUntil: action == CardAction.create ? DateTime.now().add(undoTime) : null,
  );

  @override
  Future<void> stopTurn() async {
    final stop = _stop;
    if (stop != null && !stop.isCompleted) stop.complete();
  }

  @override
  Future<void> decide(String token, {required bool confirm}) => token == _noAmount
      ? _tap((emit) => emit(CardEvent('call-$_turns', PaymentFormCard(_patient, PaymentFormReason.amount))))
      : _payments.containsKey(token)
      ? _tap((emit) {
          final amount = _payments.remove(token)!;
          final card = confirm ? _confirmPayment(amount) : PaymentClosedCard(_patient, amount, undone: false);
          emit(CardEvent('call-$_turns', card));
        })
      : _decide(token, confirm: confirm);

  Future<void> _decide(String token, {required bool confirm}) => _request((emit) async {
    await Future<void>.delayed(step);
    if (_picks.remove(token)) return emit(TextEvent(people.reply));
    final action = _actions.remove(token);
    if (action == null) throw const BridgeFailure('assistant.errors.cardExpired');
    final callId = 'call-$_turns';
    // The chooser's "none of them" books nothing.
    if (!confirm || action == CardAction.undo) {
      emit(CardEvent(callId, CancelledCard(action == CardAction.undo ? CardAction.create : action)));
      return;
    }
    emit(CardEvent(callId, _done(action)));
    emit(TextEvent(people.reply));
    _chat?.messages.addAll([
      const HistoryCard(tool: 'create_appointment', outcome: 'succeeded'),
      HistoryText(fromColleague: false, text: people.reply),
    ]);
  });

  @override
  Future<void> undo(String token) => _payments.containsKey(token)
      ? _tap((emit) => emit(CardEvent(undoCallId, PaymentClosedCard(_patient, _payments.remove(token)!, undone: true))))
      : _undo(token);

  Future<void> _undo(String token) => _request((emit) async {
    await Future<void>.delayed(step);
    if (_actions.remove(token) == null) throw const BridgeFailure('assistant.errors.cardExpired');
    emit(const CardEvent(undoCallId, CancelledCard(CardAction.undo)));
  });

  /// The second check reaches the other computers: the same card without the warning.
  @override
  Future<void> recheck(String token) => _request((emit) async {
    await Future<void>.delayed(step);
    final action = _actions.remove(token);
    if (action == null) throw const BridgeFailure('assistant.errors.cardExpired');
    emit(CardEvent('call-$_turns', _confirm(action)));
  });

  @override
  Future<void> newConversation() => _request((_) async {
    await Future<void>.delayed(step);
    _show(null);
  });

  @override
  Future<ConversationPage> conversations({ListedConversation? after}) async {
    await Future<void>.delayed(step);
    final next = nextChats;
    nextChats = null;
    if (next == DemoChats.failed || _linkDown) throw BridgeFailure.unexpected;
    if (next == DemoChats.empty) return const ConversationPage([]);
    final from = after == null ? 0 : _chats.indexWhere((chat) => chat.id == after.id) + 1;
    return ConversationPage([
      for (final chat in _chats.skip(from).take(chatPage))
        ListedConversation(id: chat.id, title: chat.title, updatedAt: chat.updatedAt),
    ], more: from + chatPage < _chats.length);
  }

  @override
  Future<void> suggestions(void Function(List<Suggestion> suggestions) onRead) async {
    await Future<void>.delayed(step);
    if (_linkDown) throw BridgeFailure.unexpected;
    onRead([
      DaySuggestion(doctor: people.colleague2),
      NextAppointmentSuggestion('${people.patientFirst} ${people.patientLast}'),
      BookSuggestion(people.other, doctor: people.colleague2),
      const DaySuggestion(tomorrow: true),
    ]);
  }

  @override
  Future<void> openConversation(String id) => _request((_) async {
    await Future<void>.delayed(step);
    _show(_find(id));
  });

  @override
  Future<HistoryPart> messagesBefore(String id, int before) async {
    await Future<void>.delayed(step);
    return _part(_find(id), before);
  }

  @override
  Future<void> deleteConversation(String id) => _request((_) async {
    await Future<void>.delayed(step);
    final chat = _find(id);
    _chats.remove(chat);
    if (chat == _chat) _show(null);
  });

  @override
  Future<void> forgetConversation() async {
    _forgotten = true;
    if (_linkDown) return;
    await Future<void>.delayed(step);
    _showForgotten();
  }

  void _showForgotten() {
    if (!_forgotten) return;
    _forgotten = false;
    _send(ConversationOpened(_view()));
  }

  @override
  Future<void> disconnect(Session session) async {
    if (identical(session, _open)) _closeSession();
  }

  /// Plays what can happen to a connection.
  void playLink(DemoLink link) {
    switch (link) {
      case DemoLink.offline:
        _send(const ComputerOfflineChanged(offline: true));
        _after(offlineTime, () => _send(const ComputerOfflineChanged(offline: false)));
      case DemoLink.drop:
        _drop(_back);
      case DemoLink.dropDuringTap:
        _dropAtTap = true;
      case DemoLink.longDrop:
        _drop(_back, after: longDropTime);
      case DemoLink.dropWithReload:
        _drop(() {
          _forgotten = true;
          _back();
        });
      // The computer does not know the session any more.
      case DemoLink.lost:
        _drop(() => _endSession(EndReason.linkLost));
      case DemoLink.appClosed:
        _endSession(EndReason.linkLost);
      case DemoLink.locked:
        _endSession(EndReason.computerSessionEnded);
      case DemoLink.replaced:
        _endSession(EndReason.replaced);
      case DemoLink.roleRemoved:
        _endSession(EndReason.roleRemoved);
      case DemoLink.roleRemovedWhileAway:
        _drop(() => _endSession(EndReason.roleRemoved));
      case DemoLink.byComputer:
        _endSession(EndReason.byComputer);
      case DemoLink.busy:
        _chat ??= _chats.firstOrNull;
        final card = CardEvent('call-computer', _confirm(CardAction.create));
        _actions.clear();
        _payments.clear();
        _send(ConversationOpened(_view(state: ConversationState.busy, live: [card])));
        _after(offlineTime, () => _send(ConversationOpened(_view())));
      case DemoLink.gone:
        _chat ??= _chats.firstOrNull;
        _send(ConversationOpened(_view(state: ConversationState.gone)));
        _chats.remove(_chat);
        _chat = null;
    }
  }

  void _drop(void Function() then, {Duration after = dropTime}) {
    _linkDown = true;
    _send(const LinkChanged(reconnecting: true));
    _after(after, then);
  }

  void _back() {
    _linkDown = false;
    _showForgotten();
    _send(const LinkChanged(reconnecting: false));
  }

  void _after(Duration delay, void Function() then) => _linkTimers.add(Timer(delay, then));
}
