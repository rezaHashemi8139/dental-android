//! One connected session: carries requests to the computer and hands what comes back to Dart, until
//! either side ends it. A dropped link does not end it: while the app is on screen the session comes back by
//! itself, for as long as it takes (FR-19), with a secret that lives only here. After an end nothing of it
//! reaches Dart any more (MC-10).

use std::net::SocketAddr;
use std::panic::{catch_unwind, AssertUnwindSafe};
use std::sync::{Arc, Condvar, Mutex, MutexGuard, PoisonError};
use std::thread;
use std::time::Duration;

use phone_protocol::channel::{FromPhone, Receiver, Request, ResumeSecret, Sender};
use phone_protocol::frames::ChannelError;
use phone_protocol::media::{piece_frame, Kind, PIECES_AHEAD, PIECE_BYTES};
use phone_protocol::to_phone::{Connected, Conversation, ConversationState, Event, Listed, Message, Numbered, Part, Status, ToPhone};
use serde::Serialize;
use zeroize::Zeroizing;

use crate::client::LoggedIn;
use crate::clock::Clock;
use crate::computers::{Computer, Reached};

const PING_EVERY: Duration = Duration::from_secs(10);
/// The computer answers every ping: silent this long, the link is gone.
const SILENCE_LIMIT: Duration = Duration::from_secs(30);
/// Back on screen, the link has this long to prove that it still works.
const PROOF_TIME: Duration = Duration::from_secs(3);
/// How often a quiet link looks at the clock.
const POLL: Duration = Duration::from_millis(500);
const FRAME_TIME: Duration = Duration::from_secs(15);
/// After this long in the background the link is closed: it would only cost battery. Android cuts it anyway.
const HIDDEN_LIMIT: Duration = Duration::from_secs(120);
/// The longest wait between two tries to come back; the first one is at once.
const MAX_WAIT: Duration = Duration::from_secs(5);
/// Refusing the resume secret; the older one may still work (RC-5).
const LOST: &str = "mobile.ended.lost";
const UNEXPECTED: &str = "mobile.errors.unexpected";
/// The computer never got it, so nothing was done (FR-121).
const NOT_ARRIVED: &str = "mobile.errors.notArrived";

/// What Dart gets of a session, as JSON.
#[derive(Serialize)]
#[serde(tag = "type", rename_all = "camelCase")]
pub enum Update {
    Assistant { event: Event },
    /// Takes the place of everything on screen; null: an empty new one.
    Conversation { conversation: Option<Conversation> },
    Conversations { request: u64, items: Vec<Listed>, more: bool },
    Messages { request: u64, #[serde(flatten)] part: Part },
    /// Request `request` ended, or waits for a card's button.
    Done { request: u64 },
    Failed { request: u64, message: Message },
    /// So many bytes of the attachment of request `request` arrived.
    Progress { request: u64, bytes: usize },
    Status(Status),
    /// The link dropped and the session is coming back, or it is back.
    Link { reconnecting: bool },
    Ended { reason: EndReason },
}

/// `EndReason` of `bridge_client.dart`.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub enum EndReason {
    ComputerSessionEnded,
    LinkLost,
    Replaced,
    RoleRemoved,
    ByComputer,
}

/// Hands an update to Dart; false when Dart is gone.
pub type Listener = Box<dyn Fn(Update) -> bool + Send>;

/// What to do once the session is over, however it ended.
pub type OnEnd = Box<dyn FnOnce() + Send>;

/// Looks for the session's computer at these addresses, the first being where it was last.
pub type Reach = Box<dyn Fn(&[SocketAddr]) -> Reached + Send + Sync>;

pub struct Session {
    clock: Clock,
    reach: Reach,
    state: Mutex<State>,
    /// `State::woken`, the visibility or the end changed.
    changed: Condvar,
    /// None while the link is down. Apart from `state`, and never taken while holding it: a write may wait for
    /// the network.
    sender: Mutex<Option<Sender>>,
}

struct State {
    /// None once the session is over.
    listener: Option<(Listener, OnEnd)>,
    /// The conversation on screen; None until the first message starts one.
    conversation: Option<String>,
    /// The number of the last request sent; the computer knows them by it, on every link.
    last_request: u64,
    /// Requests without an answer yet, in the order they were sent.
    pending: Vec<Pending>,
    /// Those of an earlier link that ended meanwhile: whatever is kept of them comes before the next pong.
    settling: Vec<u64>,
    /// What is on its way to the computer, one at a time.
    upload: Option<Upload>,
    /// For the next link, and the one before it until the computer proved that it counts no more (RC-5).
    secret: ResumeSecret,
    older_secret: Option<ResumeSecret>,
    /// The last numbered frame.
    last_seq: u64,
    /// Dart dropped what it showed: no events until the conversation came anew.
    needs_conversation: bool,
    hidden_since: Option<Duration>,
    /// Back on screen: the link must prove itself.
    probe: bool,
    /// Something changed that is worth a try at once.
    woken: bool,
    addresses: Vec<SocketAddr>,
}

struct Pending {
    id: u64,
    /// Dart's own number of it; None: asked by this session.
    asked: Option<u64>,
    /// Asked for something to show, so asked again by whoever still wants it.
    reads: bool,
    /// The first message, for the conversation this request starts.
    then: Option<FromPhone>,
}

/// A photo or recording on its way, wiped when it is over.
struct Upload {
    /// The request that announced it.
    id: u64,
    data: Zeroizing<Vec<u8>>,
    sent: usize,
    received: usize,
}

impl Upload {
    /// The next piece, unless enough are on their way.
    fn next_piece(&mut self) -> Option<Zeroizing<Vec<u8>>> {
        if self.sent - self.received >= PIECES_AHEAD * PIECE_BYTES {
            return None;
        }
        let piece = self.data[self.sent..].chunks(PIECE_BYTES).next()?;
        self.sent += piece.len();
        Some(piece_frame(self.id, piece))
    }
}

enum Resumed {
    Back(Receiver),
    Over(EndReason),
    TryAgain,
}

impl Session {
    /// Serves the link of `logged_in`: `listener` gets every update from now on, but not the conversation it
    /// starts with. `hidden_since`: the app is in the background already, since then by `clock`.
    pub fn start(logged_in: LoggedIn, clock: Clock, reach: Reach, hidden_since: Option<Duration>, listener: Listener, on_end: OnEnd) -> Arc<Self> {
        let LoggedIn { computer: Computer { address, sender, receiver, .. }, connected } = logged_in;
        let state = State {
            listener: Some((listener, on_end)),
            conversation: connected.conversation.as_ref().and_then(id_of),
            last_request: 0,
            pending: Vec::new(),
            settling: Vec::new(),
            upload: None,
            secret: connected.resume_secret,
            older_secret: None,
            last_seq: connected.last_seq,
            needs_conversation: false,
            hidden_since,
            probe: false,
            woken: false,
            addresses: vec![address],
        };
        let session = Arc::new(Self { clock, reach, state: Mutex::new(state), changed: Condvar::new(), sender: Mutex::new(Some(sender)) });
        let serving = Arc::clone(&session);
        thread::spawn(move || {
            let reason = catch_unwind(AssertUnwindSafe(|| serving.serve(receiver))).unwrap_or(EndReason::LinkLost);
            serving.end(Some(reason));
        });
        session
    }

    /// Sends a request; its `Done` or `Failed` comes as an update.
    pub fn request(&self, asked: u64, frame: FromPhone) {
        let starts = matches!(frame, FromPhone::Send { .. }) && self.state().conversation.is_none();
        let (frame, then) = if starts { (FromPhone::NewConversation, Some(frame)) } else { (frame, None) };
        self.ask(Some(asked), frame, then);
    }

    /// Sends a photo or recording ahead of the message it belongs to; its `Done` or `Failed` comes as an update. One
    /// at a time. It never survives its link: the colleague sends again.
    pub fn attach(&self, asked: u64, kind: Kind, data: Zeroizing<Vec<u8>>) {
        if self.state().upload.is_some() {
            return self.fail(Some(asked), unexpected());
        }
        let mut sender = lock(&self.sender);
        let Some(open) = sender.as_mut() else {
            drop(sender);
            return self.fail(Some(asked), not_arrived());
        };
        let size = data.len();
        let id = {
            let mut state = self.state();
            let id = state.number(Some(asked), true, None);
            state.upload = Some(Upload { id, data, sent: 0, received: 0 });
            id
        };
        send(open, &Request { id, frame: FromPhone::Attach { kind, size } });
        self.send_pieces(open);
    }

    /// The colleague stopped, or a part of the message failed: the computer forgets what was attached. The attachment on
    /// its way ends without an update.
    pub fn drop_attachments(&self) {
        {
            let mut state = self.state();
            if let Some(Upload { id, .. }) = state.upload.take() {
                state.pending.retain(|pending| pending.id != id);
            }
        }
        self.ask(None, FromPhone::DropAttachments, None);
    }

    fn send_pieces(&self, sender: &mut Sender) {
        loop {
            // Not under the state's lock: a write may wait for the network.
            let piece = self.state().upload.as_mut().and_then(Upload::next_piece);
            let Some(piece) = piece else { return };
            if sender.send_plain(&piece).is_err() {
                return sender.shutdown();
            }
        }
    }

    /// The computer has `bytes` of the attachment of request `request`.
    fn received(&self, request: u64, bytes: usize) {
        {
            let mut state = self.state();
            let Some(upload) = state.upload.as_mut().filter(|upload| upload.id == request) else { return };
            upload.received = bytes.min(upload.sent);
        }
        if let Some(sender) = lock(&self.sender).as_mut() {
            self.send_pieces(sender);
        }
        if let Some(request) = self.asked(request) {
            self.tell(Update::Progress { request, bytes });
        }
    }

    /// The app went to the background or came back.
    pub fn set_visible(&self, visible: bool) {
        let mut state = self.state();
        state.hidden_since = (!visible).then(|| (self.clock)());
        (state.probe, state.woken) = (visible, visible);
        self.changed.notify_all();
    }

    /// Where computers were found on the network now: this one may have another address.
    pub fn set_addresses(&self, found: &[SocketAddr]) {
        let mut state = self.state();
        state.addresses.truncate(1);
        let home = state.addresses[0];
        state.addresses.extend(found.iter().filter(|address| **address != home));
        state.woken = true;
        self.changed.notify_all();
    }

    /// Dart dropped everything it showed: the conversation comes anew, on this link or with the next one.
    pub fn forget_conversation(&self) {
        self.state().needs_conversation = true;
        if lock(&self.sender).is_some() {
            self.read_conversation();
        }
    }

    /// Ends the session without telling Dart, which asked for it.
    pub fn disconnect(&self) {
        self.end(None);
    }

    fn end(&self, reason: Option<EndReason>) {
        let Some((listener, on_end)) = self.state().listener.take() else { return };
        self.changed.notify_all();
        on_end();
        if let Some(reason) = reason {
            listener(Update::Ended { reason });
        }
        if let Some(mut sender) = lock(&self.sender).take() {
            let _ = sender.send(&Request { id: 0, frame: FromPhone::Disconnect });
            sender.shutdown_sending();
        }
    }

    fn state(&self) -> MutexGuard<'_, State> {
        lock(&self.state)
    }

    fn is_over(&self) -> bool {
        self.state().listener.is_none()
    }

    fn now(&self) -> Duration {
        (self.clock)()
    }

    fn hidden_too_long(&self) -> bool {
        let since = self.state().hidden_since;
        since.is_some_and(|since| self.now().saturating_sub(since) >= HIDDEN_LIMIT)
    }

    fn ask(&self, asked: Option<u64>, frame: FromPhone, then: Option<FromPhone>) {
        let mut sender = lock(&self.sender);
        let Some(open) = sender.as_mut() else {
            drop(sender);
            return self.fail(asked, not_arrived());
        };
        let reads = matches!(
            frame,
            FromPhone::Conversations { .. }
                | FromPhone::Messages { .. }
                | FromPhone::Open { .. }
                | FromPhone::Delete { .. }
                | FromPhone::DropAttachments
        );
        // Under the sender's lock: the numbers go out in order.
        let id = self.state().number(asked, reads, then);
        send(open, &Request { id, frame });
    }

    fn ping(&self) {
        if let Some(sender) = lock(&self.sender).as_mut() {
            send(sender, &Request { id: 0, frame: FromPhone::Ping });
        }
    }

    /// Asks for the conversation on screen again; without one there is nothing to wait for.
    fn read_conversation(&self) {
        let conversation = self.state().conversation.clone();
        match conversation {
            Some(conversation) => self.ask(None, FromPhone::Open { conversation }, None),
            None => self.show(None),
        }
    }

    /// Tells Dart, unless the session is over; ends it when Dart is gone (MC-4).
    fn tell(&self, update: Update) {
        let state = self.state();
        let heard = state.listener.as_ref().is_none_or(|(listener, _)| listener(update));
        drop(state);
        if !heard {
            self.end(None);
        }
    }

    fn fail(&self, asked: Option<u64>, message: Message) {
        if let Some(request) = asked {
            self.tell(Update::Failed { request, message });
        }
    }

    fn show(&self, conversation: Option<Conversation>) {
        {
            let mut state = self.state();
            state.conversation = conversation.as_ref().and_then(id_of);
            state.needs_conversation = false;
        }
        self.tell(Update::Conversation { conversation });
    }

    /// Reads links until the session is over; returns why.
    fn serve(&self, mut receiver: Receiver) -> EndReason {
        loop {
            if let Some(reason) = self.serve_link(receiver) {
                return reason;
            }
            self.link_dropped();
            match self.come_back() {
                Ok(next) => receiver = next,
                Err(reason) => return reason,
            }
        }
    }

    /// Reads one link; None when it dropped.
    fn serve_link(&self, mut receiver: Receiver) -> Option<EndReason> {
        let (mut pinged, mut heard) = (self.now(), self.now());
        let mut must_answer_by = None;
        loop {
            if self.is_over() {
                return Some(EndReason::LinkLost);
            }
            if self.hidden_too_long() {
                return None;
            }
            let probe = std::mem::take(&mut self.state().probe);
            if probe {
                must_answer_by = Some(self.now() + PROOF_TIME);
            }
            if probe || self.now().saturating_sub(pinged) >= PING_EVERY {
                self.ping();
                pinged = self.now();
            }
            // First what arrived while the phone slept: it may say why the session ended.
            if !receiver.wait(POLL).ok()? {
                let now = self.now();
                if now.saturating_sub(heard) > SILENCE_LIMIT || must_answer_by.is_some_and(|by| now >= by) {
                    return None;
                }
                continue;
            }
            let frame = match receiver.receive::<Numbered>(FRAME_TIME) {
                Ok(frame) => frame,
                Err(e) => {
                    // Not a frame this app knows: it must not come again.
                    self.state().needs_conversation |= matches!(e, ChannelError::Refused(_));
                    return None;
                }
            };
            (heard, must_answer_by) = (self.now(), None);
            if let Some(reason) = self.take(frame) {
                return Some(reason);
            }
        }
    }

    /// Handles one frame; the reason when it ends the session.
    fn take(&self, Numbered { seq, frame }: Numbered) -> Option<EndReason> {
        if let Some(seq) = seq {
            let mut state = self.state();
            // Answers may come twice; the first one settles the request.
            let is_answer = matches!(frame, ToPhone::Done { .. } | ToPhone::Failed { .. });
            if seq <= state.last_seq && !is_answer {
                return None;
            }
            state.last_seq = state.last_seq.max(seq);
        }
        match frame {
            ToPhone::Assistant { conversation, event } => {
                let state = self.state();
                let shows = !state.needs_conversation && state.conversation.as_ref() == Some(&conversation);
                drop(state);
                if shows {
                    self.tell(Update::Assistant { event });
                }
            }
            ToPhone::Conversation(conversation) => self.show(Some(conversation)),
            ToPhone::Conversations { request, items, more } => {
                if let Some(request) = self.asked(request) {
                    self.tell(Update::Conversations { request, items, more });
                }
            }
            ToPhone::Messages { request, part } => {
                if let Some(request) = self.asked(request) {
                    self.tell(Update::Messages { request, part });
                }
            }
            ToPhone::Done { request } => self.settle(request),
            ToPhone::Failed { request, message } => match self.answered(request) {
                Some(Pending { asked: None, .. }) => self.shut(),
                Some(Pending { asked, .. }) => self.fail(asked, message),
                None => {}
            },
            ToPhone::Connectivity(status) => self.tell(Update::Status(status)),
            ToPhone::Received { request, bytes } => self.received(request, bytes),
            ToPhone::Ended { message } => return Some(end_reason(message.as_ref())),
            ToPhone::Pong => {
                let settled = {
                    let mut state = self.state();
                    state.older_secret = None;
                    std::mem::take(&mut state.settling)
                };
                settled.into_iter().for_each(|request| self.settle(request));
            }
            // Before a session only.
            ToPhone::Welcome(_) | ToPhone::QrShown | ToPhone::Refused { .. } | ToPhone::Connected(_) => return Some(EndReason::LinkLost),
        }
        None
    }

    fn asked(&self, request: u64) -> Option<u64> {
        self.state().pending.iter().find(|pending| pending.id == request)?.asked
    }

    /// Takes a request out that has its answer now; None when it had one.
    fn answered(&self, request: u64) -> Option<Pending> {
        let mut state = self.state();
        state.upload.take_if(|upload| upload.id == request);
        let index = state.pending.iter().position(|pending| pending.id == request)?;
        Some(state.pending.remove(index))
    }

    /// Request `request` is done; the first message goes into the conversation it started.
    fn settle(&self, request: u64) {
        match self.answered(request) {
            Some(Pending { asked, then: Some(first_message), .. }) => self.ask(asked, first_message, None),
            Some(Pending { asked: Some(request), .. }) => self.tell(Update::Done { request }),
            _ => {}
        }
    }

    /// Breaks the link: the reading side notices.
    fn shut(&self) {
        self.state().needs_conversation = true;
        if let Some(sender) = lock(&self.sender).as_ref() {
            sender.shutdown();
        }
    }

    fn link_dropped(&self) {
        let reads = {
            let mut sender = lock(&self.sender);
            if let Some(sender) = sender.take() {
                sender.shutdown();
            }
            // Under the sender's lock: nothing is asked in between.
            let mut state = self.state();
            let (reads, others) = std::mem::take(&mut state.pending).into_iter().partition::<Vec<_>, _>(|pending| pending.reads);
            state.pending = others;
            state.upload = None;
            reads
        };
        self.tell(Update::Link { reconnecting: true });
        reads.into_iter().for_each(|pending| self.fail(pending.asked, unexpected()));
    }

    /// Tries to come back until it works or the session is over, only while the app is on screen.
    fn come_back(&self) -> Result<Receiver, EndReason> {
        let mut wait = Duration::ZERO;
        let mut others = 0;
        loop {
            self.pause(wait);
            if self.is_over() {
                return Err(EndReason::LinkLost);
            }
            let addresses = self.state().addresses.clone();
            match (self.reach)(&addresses) {
                Reached::Open(computer) => match self.resume(*computer) {
                    Resumed::Back(receiver) => return Ok(receiver),
                    Resumed::Over(reason) => return Err(reason),
                    Resumed::TryAgain => others = 0,
                },
                // Asked twice: the network's records of a computer with a new address may come a moment later.
                Reached::Other if others == 1 => return Err(EndReason::ComputerSessionEnded),
                Reached::Other => others += 1,
                Reached::Nobody => others = 0,
            }
            wait = MAX_WAIT.min(wait + Duration::from_secs(1));
        }
    }

    /// Waits `wait`, or less when something changes, and in any case until the app is on screen.
    fn pause(&self, wait: Duration) {
        let over = |state: &State| state.listener.is_none();
        let state = self.state();
        let (state, _) = self
            .changed
            .wait_timeout_while(state, wait, |state| !state.woken && !over(state))
            .unwrap_or_else(PoisonError::into_inner);
        let mut state = self
            .changed
            .wait_while(state, |state| state.hidden_since.is_some() && !over(state))
            .unwrap_or_else(PoisonError::into_inner);
        state.woken = false;
    }

    /// Shows the secret on a new link to the session's computer.
    fn resume(&self, computer: Computer) -> Resumed {
        let Computer { address, mut sender, mut receiver, .. } = computer;
        let resume = {
            let state = self.state();
            FromPhone::Resume { secret: state.secret.clone(), last_seq: (!state.needs_conversation).then_some(state.last_seq) }
        };
        if sender.send(&resume).is_err() {
            return Resumed::TryAgain;
        }
        match receiver.receive::<ToPhone>(FRAME_TIME) {
            Ok(ToPhone::Connected(connected)) => {
                receiver.connected();
                self.resumed(address, sender, connected);
                Resumed::Back(receiver)
            }
            Ok(ToPhone::Refused { message }) => {
                let mut state = self.state();
                match state.older_secret.take_if(|_| message.key == LOST) {
                    Some(older) => {
                        state.secret = older;
                        Resumed::TryAgain
                    }
                    None => Resumed::Over(end_reason(Some(&message))),
                }
            }
            _ => Resumed::TryAgain,
        }
    }

    fn resumed(&self, address: SocketAddr, sender: Sender, connected: Connected) {
        let lost = {
            let mut state = self.state();
            let used = std::mem::replace(&mut state.secret, connected.resume_secret);
            state.older_secret = Some(used);
            state.addresses.retain(|known| *known != address);
            state.addresses.insert(0, address);
            state.probe = false;
            if !connected.resumed {
                state.last_seq = connected.last_seq;
            }
            let (arrived, lost) =
                std::mem::take(&mut state.pending).into_iter().partition::<Vec<_>, _>(|pending| pending.id <= connected.last_request);
            state.settling = arrived.iter().map(|pending| pending.id).filter(|id| !connected.running.contains(id)).collect();
            state.pending = arrived;
            lost
        };
        *lock(&self.sender) = Some(sender);
        // These never reached the computer, so nothing was done; never sent again by itself.
        lost.into_iter().for_each(|pending| self.fail(pending.asked, not_arrived()));
        if !connected.resumed {
            self.show(connected.conversation);
        } else if self.state().needs_conversation {
            // Dropped while this link was opening.
            self.read_conversation();
        }
        self.tell(Update::Status(connected.status));
        self.tell(Update::Link { reconnecting: false });
        // Proves that the new secret arrived: the old one counts no more.
        self.ping();
    }
}

impl State {
    /// The number of a request that goes out now.
    fn number(&mut self, asked: Option<u64>, reads: bool, then: Option<FromPhone>) -> u64 {
        self.last_request += 1;
        self.pending.push(Pending { id: self.last_request, asked, reads, then });
        self.last_request
    }
}

/// A write that fails breaks the link: the reading side notices.
fn send(sender: &mut Sender, request: &Request) {
    if sender.send(request).is_err() {
        sender.shutdown();
    }
}

fn id_of(conversation: &Conversation) -> Option<String> {
    (conversation.state != ConversationState::Gone).then(|| conversation.id.clone())
}

fn unexpected() -> Message {
    Message { key: UNEXPECTED.into(), params: Default::default() }
}

fn not_arrived() -> Message {
    Message { key: NOT_ARRIVED.into(), params: Default::default() }
}

/// Also after a panic of another thread: the session must still end for Dart.
pub fn lock<T>(mutex: &Mutex<T>) -> MutexGuard<'_, T> {
    mutex.lock().unwrap_or_else(PoisonError::into_inner)
}

fn end_reason(message: Option<&Message>) -> EndReason {
    match message.map(|message| message.key.as_str()) {
        Some("mobile.ended.locked") => EndReason::ComputerSessionEnded,
        Some("mobile.ended.replaced") => EndReason::Replaced,
        Some("mobile.ended.byComputer") => EndReason::ByComputer,
        Some("mobile.errors.roleNotAllowed") => EndReason::RoleRemoved,
        _ => EndReason::LinkLost,
    }
}

#[cfg(test)]
mod tests {
    use std::sync::atomic::{AtomicU64, Ordering};
    use std::sync::mpsc::{channel, Receiver as Updates, Sender as Give};

    use serde_json::{json, Value};

    use super::*;
    use crate::test_computer::{link, Desk};

    const SOON: Duration = Duration::from_secs(5);
    const NOT_YET: Duration = Duration::from_millis(700);

    struct Phone {
        session: Arc<Session>,
        desk: Desk,
        updates: Updates<Update>,
        ended: Updates<()>,
        /// What looking for the computer finds next.
        answers: Give<Reached>,
    }

    fn connected(secret: &str, last_seq: u64) -> Value {
        json!({
            "type": "connected", "computer": "DESKTOP-TEST", "resumeSecret": secret, "resumed": true, "lastSeq": last_seq,
            "lastRequest": 0, "running": [], "offline": false, "canCreatePatients": true, "photos": 3, "voice": true, "conversation": null,
        })
    }

    fn conversation(id: &str, state: &str) -> Value {
        json!({ "id": id, "state": state, "messages": [], "from": 1, "more": false, "live": [] })
    }

    /// A session with a computer of the test, showing conversation c1.
    fn phone(clock: Clock, hidden_since: Option<Duration>) -> Phone {
        let (computer, desk) = link();
        let mut first = connected("s1", 0);
        first["conversation"] = conversation("c1", "open");
        let logged_in = LoggedIn::new(computer, serde_json::from_value(first).unwrap());
        let ((tell, updates), (over, ended), (answers, reached)) = (channel(), channel(), channel::<Reached>());
        let listener = Box::new(move |update| tell.send(update).is_ok());
        let on_end = Box::new(move || over.send(()).unwrap());
        let reached = Mutex::new(reached);
        // Without an answer of the test nobody is there; a little later, so that waiting is not busy.
        let reach = Box::new(move |_: &[SocketAddr]| lock(&reached).recv_timeout(Duration::from_millis(50)).unwrap_or(Reached::Nobody));
        Phone { session: Session::start(logged_in, clock, reach, hidden_since, listener, on_end), desk, updates, ended, answers }
    }

    impl Phone {
        fn next(&self) -> Value {
            json!(self.updates.recv_timeout(SOON).expect("an update"))
        }

        fn quiet(&self) -> bool {
            self.updates.recv_timeout(NOT_YET).is_err()
        }

        /// The computer is found again: its side of the new link, and what the phone resumed with.
        fn back(&mut self, answer: &Value) -> Value {
            let (computer, desk) = link();
            self.desk = desk;
            self.answers.send(Reached::Open(Box::new(computer))).ok().unwrap();
            let resume = self.desk.receive();
            self.desk.send(answer);
            resume
        }

        /// On its own thread: the pieces wait until the computer reads.
        fn attach(&self, id: u64, kind: Kind, data: &[u8]) {
            let (session, data) = (Arc::clone(&self.session), Zeroizing::new(data.to_vec()));
            thread::spawn(move || session.attach(id, kind, data));
        }

        fn send(&self, id: u64) {
            self.session.request(id, FromPhone::Send { text: "سلام".into(), time_zone: String::new() });
        }
    }

    fn still() -> Duration {
        Duration::ZERO
    }

    /// P-1, MC-10: whoever ends it, the session says so once, so that its keys can be dropped.
    #[test]
    fn a_session_says_when_it_is_over() {
        for (key, reason) in [("mobile.ended.locked", "computerSessionEnded"), ("mobile.ended.byComputer", "byComputer")] {
            let mut phone = phone(still, None);
            phone.desk.send(&json!({ "type": "ended", "message": { "key": key } }));
            assert_eq!(phone.next(), json!({ "type": "ended", "reason": reason }));
            assert!(phone.ended.recv_timeout(SOON).is_ok() && phone.ended.recv_timeout(SOON).is_err());
        }
        let phone = phone(still, None);
        phone.session.disconnect();
        assert!(phone.ended.recv_timeout(SOON).is_ok());
        assert!(phone.quiet(), "Dart asked for it");
    }

    /// AC-36, AC-44, AC-45: after a drop the phone resumes with its secret and the number of its last frame, gets what it
    /// missed once, and proves at once that the new secret arrived.
    #[test]
    fn a_dropped_link_comes_back() {
        let mut phone = phone(still, None);
        let text = |seq: u64| json!({ "seq": seq, "type": "assistant", "conversation": "c1", "event": { "kind": "text", "text": seq.to_string() } });
        phone.send(1);
        assert_eq!(phone.desk.receive()["id"], 1);
        phone.desk.send(&text(4));
        assert_eq!(phone.next()["event"]["text"], "4");
        phone.desk.drop_link();
        assert_eq!(phone.next(), json!({ "type": "link", "reconnecting": true }));

        let mut answer = connected("s2", 4);
        (answer["lastRequest"], answer["running"]) = (json!(1), json!([1]));
        assert_eq!(phone.back(&answer), json!({ "type": "resume", "secret": "s1", "lastSeq": 4 }));
        assert_eq!(phone.next(), json!({ "type": "status", "offline": false, "canCreatePatients": true, "photos": 3, "voice": true }));
        assert_eq!(phone.next(), json!({ "type": "link", "reconnecting": false }));
        assert_eq!(phone.desk.receive()["type"], "ping");
        phone.desk.send(&text(4));
        phone.desk.send(&text(5));
        phone.desk.send(&json!({ "seq": 6, "type": "done", "request": 1 }));
        assert_eq!(phone.next()["event"]["text"], "5", "4 was shown already");
        assert_eq!(phone.next(), json!({ "type": "done", "request": 1 }));
    }

    /// A request lost with the link fails and is never sent again; one that ended meanwhile is settled.
    #[test]
    fn requests_have_one_true_outcome() {
        let mut phone = phone(still, None);
        for id in [11, 12, 13] {
            phone.session.request(id, FromPhone::Decide { token: "t".into(), confirm: true, payment: None });
            phone.desk.receive();
        }
        phone.session.request(14, FromPhone::Conversations { after: None });
        phone.desk.receive();
        phone.desk.drop_link();
        assert_eq!(phone.next()["type"], "link");
        assert_eq!((phone.next()["request"].as_u64(), phone.quiet()), (Some(14), true), "a list is asked for again by the screen");
        phone.session.request(15, FromPhone::Stop);
        let unsent = phone.next();
        assert_eq!((unsent["request"].as_u64(), unsent["message"]["key"].as_str()), (Some(15), Some(NOT_ARRIVED)), "nothing is asked without a link");

        let mut answer = connected("s2", 0);
        answer["lastRequest"] = json!(2);
        phone.back(&answer);
        let lost = phone.next();
        assert_eq!((lost["type"].as_str(), lost["request"].as_u64()), (Some("failed"), Some(13)));
        assert_eq!(lost["message"]["key"], NOT_ARRIVED);
        assert_eq!((phone.next()["type"].clone(), phone.next()["type"].clone()), (json!("status"), json!("link")));
        phone.desk.send(&json!({ "seq": 1, "type": "failed", "request": 1, "message": { "key": "assistant.errors.cardExpired" } }));
        phone.desk.send(&json!({ "type": "pong" }));
        assert_eq!(phone.next()["message"]["key"], "assistant.errors.cardExpired");
        assert_eq!(phone.next(), json!({ "type": "done", "request": 12 }), "its answer is kept no more, but it ended");
        assert_eq!(phone.desk.receive()["type"], "ping", "nothing was sent again");
    }

    /// FR-19, AC-74: once Dart dropped its content, no event passes before the conversation came anew, on the same link
    /// or on the next one.
    #[test]
    fn a_dropped_conversation_comes_anew() {
        let mut phone = phone(still, None);
        let event = json!({ "seq": 1, "type": "assistant", "conversation": "c1", "event": { "kind": "text", "text": "x" } });
        phone.session.forget_conversation();
        let asked = phone.desk.receive();
        assert_eq!((asked["type"].as_str(), asked["conversation"].as_str()), (Some("open"), Some("c1")));
        phone.desk.send(&event);
        let mut shown = conversation("c1", "ended");
        (shown["type"], shown["seq"]) = (json!("conversation"), json!(2));
        phone.desk.send(&shown);
        phone.desk.send(&json!({ "seq": 3, "type": "done", "request": 1 }));
        let update = phone.next();
        assert_eq!((update["type"].as_str(), update["conversation"]["state"].as_str()), (Some("conversation"), Some("ended")));
        assert!(phone.quiet(), "Dart asked for nothing");

        phone.desk.drop_link();
        phone.next();
        phone.session.forget_conversation();
        let mut answer = connected("s2", 9);
        (answer["resumed"], answer["conversation"]) = (json!(false), conversation("c1", "gone"));
        assert_eq!(phone.back(&answer)["lastSeq"], Value::Null);
        assert_eq!(phone.next()["conversation"]["state"], "gone");
        assert_eq!((phone.next()["type"].clone(), phone.next()["type"].clone()), (json!("status"), json!("link")));
        // The next message starts a new one, and goes into it.
        phone.desk.receive();
        phone.send(20);
        assert_eq!(phone.desk.receive()["type"], "newConversation");
        let mut new = conversation("c2", "open");
        (new["type"], new["seq"]) = (json!("conversation"), json!(10));
        phone.desk.send(&new);
        phone.desk.send(&json!({ "seq": 11, "type": "done", "request": 2 }));
        assert_eq!(phone.next()["conversation"]["id"], "c2");
        assert_eq!(phone.desk.receive()["text"], "سلام");
        phone.desk.send(&json!({ "seq": 12, "type": "done", "request": 3 }));
        assert_eq!(phone.next(), json!({ "type": "done", "request": 20 }));
    }

    /// RC-5, AC-82: a refused newer secret falls back to the one before it, once; then the session is over.
    #[test]
    fn the_older_secret_is_the_way_back() {
        let mut phone = phone(still, None);
        phone.desk.drop_link();
        phone.next();
        phone.back(&connected("s2", 0));
        (phone.next(), phone.next());
        // No pong: whether the computer still counts s1 is not known.
        phone.desk.drop_link();
        phone.next();
        let refused = |key: &str| json!({ "type": "refused", "message": { "key": key } });
        assert_eq!(phone.back(&refused(LOST))["secret"], "s2");
        assert_eq!(phone.back(&refused(LOST))["secret"], "s1");
        assert_eq!(phone.next(), json!({ "type": "ended", "reason": "linkLost" }));
    }

    /// AC-78: another key or no open account at the computer's address, twice, means that its session is over; a
    /// computer that does not answer may come back.
    #[test]
    fn a_closed_account_ends_the_session() {
        let phone = phone(still, None);
        phone.desk.drop_link();
        phone.next();
        phone.answers.send(Reached::Other).ok().unwrap();
        phone.answers.send(Reached::Nobody).ok().unwrap();
        phone.answers.send(Reached::Other).ok().unwrap();
        assert!(phone.updates.recv_timeout(Duration::from_secs(4)).is_err());
        phone.answers.send(Reached::Other).ok().unwrap();
        phone.session.set_addresses(&[]);
        assert_eq!(phone.next(), json!({ "type": "ended", "reason": "computerSessionEnded" }));
    }

    /// AC-73, MC-2: 2 minutes in the background close the link, not the session: hours later it comes back, once the
    /// app is on screen. A login that finished in the background is the same.
    #[test]
    fn a_locked_phone_comes_back_after_hours() {
        static NOW: AtomicU64 = AtomicU64::new(100);
        let clock = || Duration::from_secs(NOW.load(Ordering::SeqCst));
        let mut phone = phone(clock, Some(clock()));
        assert!(phone.quiet());
        NOW.store(100 + HIDDEN_LIMIT.as_secs(), Ordering::SeqCst);
        assert_eq!(phone.next(), json!({ "type": "link", "reconnecting": true }));
        NOW.store(6 * 3600, Ordering::SeqCst);
        let (computer, desk) = link();
        phone.answers.send(Reached::Open(Box::new(computer))).ok().unwrap();
        assert!(phone.quiet(), "not in the background");
        phone.desk = desk;
        phone.session.set_visible(true);
        assert_eq!(phone.desk.receive()["secret"], "s1");
        phone.desk.send(&connected("s2", 0));
        assert_eq!(phone.next()["type"], "status");
        assert_eq!(phone.next()["reconnecting"], false);
    }

    /// The frame of a piece, as the desktop has it too (src-tauri/src/protocol_vectors.rs, `PIECE`).
    #[test]
    fn a_piece_has_its_fixed_form() {
        let mut upload = Upload { id: 258, data: Zeroizing::new(b"RIF".to_vec()), sent: 0, received: 0 };
        assert_eq!(upload.next_piece().unwrap().as_slice(), b"\x00\x00\x00\x00\x00\x00\x00\x01\x02RIF");
        assert!(upload.next_piece().is_none());
        let attach = json!(Request { id: 258, frame: FromPhone::Attach { kind: Kind::AudioFile, size: 3 } });
        assert_eq!(attach, json!({ "id": 258, "type": "attach", "kind": "audioFile", "size": 3 }));
    }

    /// FR-37: at most two pieces are ahead of the computer, so «توقف» and pings never wait for the rest.
    #[test]
    fn an_attachment_goes_in_pieces() {
        let mut phone = phone(still, None);
        let data: Vec<u8> = (0..PIECE_BYTES * 3 + 7).map(|byte| byte as u8).collect();
        phone.attach(30, Kind::Photo, &data);
        let announced = phone.desk.receive();
        assert_eq!((announced["type"].as_str(), announced["size"].as_u64()), (Some("attach"), Some(data.len() as u64)));
        let mut arrived = [phone.desk.receive_piece(1), phone.desk.receive_piece(1)].concat();
        thread::sleep(NOT_YET);
        phone.session.request(31, FromPhone::Stop);
        assert_eq!(phone.desk.receive()["type"], "stop", "nothing else before the computer has a piece");
        while arrived.len() < data.len() {
            let bytes = arrived.len() - PIECE_BYTES;
            phone.desk.send(&json!({ "type": "received", "request": 1, "bytes": bytes }));
            arrived.extend(phone.desk.receive_piece(1));
            assert_eq!(phone.next(), json!({ "type": "progress", "request": 30, "bytes": bytes }));
        }
        assert!(arrived == data);
        phone.desk.send(&json!({ "seq": 1, "type": "done", "request": 1 }));
        assert_eq!(phone.next(), json!({ "type": "done", "request": 30 }));
        assert!(phone.session.state().upload.is_none());
    }

    /// AC-103: an attachment ends with its link, and nothing is sent again by itself. A stopped one tells the computer.
    #[test]
    fn an_attachment_ends_with_its_link() {
        let mut phone = phone(still, None);
        phone.attach(30, Kind::Recording, &[1; PIECE_BYTES * 3]);
        phone.desk.receive();
        (phone.desk.receive_piece(1), phone.desk.receive_piece(1));
        phone.attach(31, Kind::Photo, &[1]);
        assert_eq!(phone.next()["request"], 31, "one at a time");
        phone.session.drop_attachments();
        assert_eq!(phone.desk.receive()["type"], "dropAttachments");
        phone.desk.send(&json!({ "seq": 1, "type": "failed", "request": 1, "message": { "key": UNEXPECTED } }));
        phone.desk.send(&json!({ "seq": 2, "type": "done", "request": 2 }));
        assert!(phone.quiet(), "whoever stopped it knows");

        phone.attach(32, Kind::Photo, &[1; 10]);
        phone.desk.receive();
        phone.desk.drop_link();
        assert_eq!((phone.next()["type"].clone(), phone.next()["request"].clone()), (json!("link"), json!(32)));
        phone.back(&connected("s2", 2));
        (phone.next(), phone.next());
        assert_eq!(phone.desk.receive()["type"], "ping", "nothing was sent again");
        phone.desk.drop_link();
        phone.next();
        phone.attach(33, Kind::Photo, &[1; 10]);
        assert_eq!(phone.next()["message"]["key"], NOT_ARRIVED);
    }

    /// Android may cut a sleeping phone's link without a word: back on screen it is asked, and given up soon.
    #[test]
    fn a_silent_link_is_given_up_when_the_app_returns() {
        let phone = phone(crate::clock::boot_clock, None);
        phone.session.set_visible(false);
        phone.session.set_visible(true);
        let update = json!(phone.updates.recv_timeout(PROOF_TIME * 2).unwrap());
        assert_eq!(update, json!({ "type": "link", "reconnecting": true }));
    }
}
