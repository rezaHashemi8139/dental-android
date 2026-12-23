//! One connected session: carries requests to the computer and hands what comes back to Dart, until
//! either side ends it. A dropped link ends it too (no resume yet). After an end nothing of it
//! reaches Dart any more (MC-10).

use std::panic::{catch_unwind, AssertUnwindSafe};
use std::sync::{Arc, Mutex, MutexGuard, PoisonError};
use std::thread;
use std::time::{Duration, Instant};

use phone_protocol::channel::{FromPhone, Receiver, Request, Sender};
use phone_protocol::to_phone::{Event, Message, StoredMessage, ToPhone};
use serde::Serialize;

use crate::clock::Clock;

const PING_EVERY: Duration = Duration::from_secs(10);
/// The computer answers every ping: silent this long, the link is gone.
const SILENCE_LIMIT: Duration = Duration::from_secs(30);
/// How often a quiet link looks at the clock.
const POLL: Duration = Duration::from_millis(500);
const FRAME_TIME: Duration = Duration::from_secs(15);
/// After this long in the background the session ends by itself (MC-2, FR-19).
const HIDDEN_LIMIT: Duration = Duration::from_secs(120);
/// Ids of requests Dart did not ask for; its own count from 1.
const OWN_IDS: u64 = 1 << 40;

/// What Dart gets of a session, as JSON.
#[derive(Serialize)]
#[serde(tag = "type", rename_all = "camelCase")]
pub enum Update {
    Assistant { event: Event },
    /// Request `request` ended, or waits for a card's button.
    Done { request: u64 },
    Failed { request: u64, message: Message },
    Offline { offline: bool },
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
}

/// Hands an update to Dart; false when Dart is gone.
pub type Listener = Box<dyn Fn(Update) -> bool + Send>;

/// What to do once the session is over, however it ended.
pub type OnEnd = Box<dyn FnOnce() + Send>;

pub struct Session {
    clock: Clock,
    state: Mutex<State>,
    /// Apart from `state`: a write may wait for the network.
    sender: Mutex<Sender>,
}

struct State {
    /// None once the session is over.
    listener: Option<(Listener, OnEnd)>,
    /// The conversation on screen; None until the first message starts one.
    conversation: Option<String>,
    next_own_id: u64,
    /// The first message, waiting for its new conversation (that request's id).
    waiting: Option<(u64, Request)>,
    hidden_since: Option<Duration>,
}

impl Session {
    /// Serves the link: `listener` gets every update from now on. `hidden_since`: the app is in the
    /// background already, since then by `clock`.
    pub fn start(
        sender: Sender,
        receiver: Receiver,
        conversation: Option<String>,
        clock: Clock,
        hidden_since: Option<Duration>,
        listener: Listener,
        on_end: OnEnd,
    ) -> Arc<Self> {
        let state = State { listener: Some((listener, on_end)), conversation, next_own_id: OWN_IDS, waiting: None, hidden_since };
        let session = Arc::new(Self { clock, state: Mutex::new(state), sender: Mutex::new(sender) });
        let serving = Arc::clone(&session);
        thread::spawn(move || {
            let reason = catch_unwind(AssertUnwindSafe(|| serving.serve(receiver))).unwrap_or(EndReason::LinkLost);
            serving.end(Some(reason));
        });
        session
    }

    /// Sends a request; its `Done` or `Failed` comes as an update.
    pub fn request(&self, id: u64, frame: FromPhone) {
        let mut request = Request { id, frame };
        if matches!(request.frame, FromPhone::Send { .. }) {
            let mut state = self.state();
            if state.conversation.is_none() {
                let own = state.next_own_id;
                state.next_own_id += 1;
                state.waiting = Some((own, request));
                request = Request { id: own, frame: FromPhone::NewConversation };
            }
        }
        self.write(&request);
    }

    /// The app went to the background or came back.
    pub fn set_visible(&self, visible: bool) {
        if visible && self.hidden_too_long() {
            self.end(Some(EndReason::LinkLost));
            return;
        }
        self.state().hidden_since = (!visible).then(|| (self.clock)());
    }

    /// Ends the session without telling Dart, which asked for it.
    pub fn disconnect(&self) {
        self.end(None);
    }

    fn end(&self, reason: Option<EndReason>) {
        let Some((listener, on_end)) = self.state().listener.take() else { return };
        on_end();
        if let Some(reason) = reason {
            listener(Update::Ended { reason });
        }
        let mut sender = lock(&self.sender);
        let _ = sender.send(&Request { id: 0, frame: FromPhone::Disconnect });
        sender.shutdown_sending();
    }

    fn state(&self) -> MutexGuard<'_, State> {
        lock(&self.state)
    }

    fn is_over(&self) -> bool {
        self.state().listener.is_none()
    }

    fn hidden_too_long(&self) -> bool {
        let since = self.state().hidden_since;
        since.is_some_and(|since| (self.clock)().saturating_sub(since) >= HIDDEN_LIMIT)
    }

    /// A write that fails breaks the link: the reading side notices and ends the session.
    fn write(&self, request: &Request) {
        let mut sender = lock(&self.sender);
        if sender.send(request).is_err() {
            sender.shutdown();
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

    /// Reads the link until the session is over; returns why.
    fn serve(&self, mut receiver: Receiver) -> EndReason {
        let (mut pinged, mut heard) = (Instant::now(), Instant::now());
        loop {
            if self.is_over() || self.hidden_too_long() || heard.elapsed() > SILENCE_LIMIT {
                return EndReason::LinkLost;
            }
            if pinged.elapsed() >= PING_EVERY {
                self.write(&Request { id: 0, frame: FromPhone::Ping });
                pinged = Instant::now();
            }
            match receiver.wait(POLL) {
                Ok(false) => continue,
                Ok(true) => {}
                Err(_) => return EndReason::LinkLost,
            }
            let Ok(frame) = receiver.receive::<ToPhone>(FRAME_TIME) else { return EndReason::LinkLost };
            heard = Instant::now();
            if let Some(reason) = self.take(frame) {
                return reason;
            }
        }
    }

    /// Handles one frame; the reason when it ends the session.
    fn take(&self, frame: ToPhone) -> Option<EndReason> {
        match frame {
            ToPhone::Assistant { conversation, event } => {
                if self.state().conversation.as_ref() == Some(&conversation) {
                    self.tell(Update::Assistant { event });
                }
            }
            // Only ever the answer to `newConversation`: Dart empties the screen itself.
            ToPhone::Conversation(conversation) => self.state().conversation = Some(conversation.id),
            ToPhone::Done { request } => match self.waiting_for(request) {
                Some(first_message) => self.write(&first_message),
                None => self.tell(Update::Done { request }),
            },
            ToPhone::Failed { request, message } => {
                let request = self.waiting_for(request).map_or(request, |first_message| first_message.id);
                self.tell(Update::Failed { request, message });
            }
            ToPhone::Connectivity { offline } => self.tell(Update::Offline { offline }),
            ToPhone::Ended { message } => return Some(end_reason(message.as_ref())),
            ToPhone::Pong => {}
            // Before a session only.
            ToPhone::Welcome(_) | ToPhone::QrShown | ToPhone::Refused { .. } | ToPhone::Connected(_) => return Some(EndReason::LinkLost),
        }
        None
    }

    fn waiting_for(&self, request: u64) -> Option<Request> {
        self.state().waiting.take_if(|(own, _)| *own == request).map(|(_, first_message)| first_message)
    }
}

/// Also after a panic of another thread: the session must still end for Dart.
pub fn lock<T>(mutex: &Mutex<T>) -> MutexGuard<'_, T> {
    mutex.lock().unwrap_or_else(PoisonError::into_inner)
}

fn end_reason(message: Option<&Message>) -> EndReason {
    match message.map(|message| message.key.as_str()) {
        Some("mobile.ended.locked") => EndReason::ComputerSessionEnded,
        Some("mobile.ended.replaced") => EndReason::Replaced,
        Some("mobile.errors.roleNotAllowed") => EndReason::RoleRemoved,
        _ => EndReason::LinkLost,
    }
}

/// Stored messages as Dart shows them again.
pub type History = Vec<StoredMessage>;

#[cfg(test)]
mod tests {
    use std::sync::atomic::{AtomicU64, Ordering};
    use std::sync::mpsc::{channel, Receiver as Updates};

    use serde_json::json;

    use super::*;
    use crate::test_computer::{link, Computer};

    const SOON: Duration = Duration::from_secs(5);

    /// A session with a computer of the test, its updates, and a word when it is over.
    fn session(clock: Clock, hidden_since: Option<Duration>) -> (Arc<Session>, Computer, Updates<Update>, Updates<()>) {
        let (sender, receiver, computer) = link();
        let ((tell, updates), (over, ended)) = (channel(), channel());
        let listener = Box::new(move |update| tell.send(update).is_ok());
        let on_end = Box::new(move || over.send(()).unwrap());
        (Session::start(sender, receiver, Some("c1".into()), clock, hidden_since, listener, on_end), computer, updates, ended)
    }

    /// P-1, MC-10: whoever ends it, the session says so once, so that its keys can be dropped.
    #[test]
    fn a_session_says_when_it_is_over() {
        let (_session, mut computer, updates, ended) = session(|| Duration::ZERO, None);
        computer.sender.send(&json!({ "type": "ended", "message": { "key": "mobile.ended.locked" } })).unwrap();
        assert!(matches!(updates.recv_timeout(SOON), Ok(Update::Ended { reason: EndReason::ComputerSessionEnded })));
        assert!(ended.recv_timeout(SOON).is_ok() && ended.recv_timeout(SOON).is_err());

        let (session, _computer, updates, ended) = session(|| Duration::ZERO, None);
        session.disconnect();
        assert!(ended.recv_timeout(SOON).is_ok());
        assert!(updates.recv_timeout(SOON).is_err(), "Dart asked for it");
    }

    /// P-2, MC-2: a login that finishes in the background has the same limit as every session.
    #[test]
    fn a_session_started_in_the_background_ends_after_the_limit() {
        static NOW: AtomicU64 = AtomicU64::new(100);
        let clock = || Duration::from_secs(NOW.load(Ordering::SeqCst));
        let (_session, _computer, updates, _ended) = session(clock, Some(Duration::from_secs(100)));
        assert!(updates.recv_timeout(Duration::from_secs(1)).is_err());
        NOW.store(100 + HIDDEN_LIMIT.as_secs(), Ordering::SeqCst);
        assert!(matches!(updates.recv_timeout(SOON), Ok(Update::Ended { reason: EndReason::LinkLost })));
    }
}
