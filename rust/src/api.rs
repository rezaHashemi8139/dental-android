//! What Dart calls (flutter_rust_bridge). Shapes with variants cross as JSON of the types in
//! session.rs and client.rs, so Dart needs no code generator of its own.

use std::net::SocketAddr;
use std::sync::{Arc, Mutex};
use std::time::Duration;

use flutter_rust_bridge::frb;
use phone_protocol::channel::{FromPhone, ListedAt, Password, PaymentTap};
use phone_protocol::pairing::key_fingerprint;
use phone_protocol::media::Kind;
use phone_protocol::to_phone::{Conversation, Status};
use serde::Serialize;
use zeroize::Zeroizing;

use crate::client::{self, LoggedIn, Refusal};
use crate::clock::boot_clock;
use crate::computers::{reach, usable};
use crate::frb_generated::StreamSink;
use crate::qr::{Closed, NoCode, NotConnected, Scanner};
use crate::server_key::server_key;
use crate::session::{lock, Session};

/// The app's one session, if any.
static CURRENT: Mutex<Option<Open>> = Mutex::new(None);

/// Since when the app is in the background (`boot_clock`); None while it is on screen. A session that
/// starts meanwhile gets it. Locked only while `CURRENT` is.
static HIDDEN_SINCE: Mutex<Option<Duration>> = Mutex::new(None);

struct Open {
    number: u32,
    /// Until Dart listens (`session_updates`).
    link: Option<LoggedIn>,
    session: Option<Arc<Session>>,
}

/// Call once, before anything else: panics print nothing (MC-11).
#[frb(sync)]
pub fn prepare() {
    std::panic::set_hook(Box::new(|_| {}));
}

/// Whether this build is the emulator test (SEC-022, E-1).
#[frb(sync)]
pub fn typed_address_allowed() -> bool {
    cfg!(feature = "typed-address")
}

/// What the computers at `addresses` ("192.168.1.5:47616") answer now, as `client::Discovery`.
pub fn search(addresses: Vec<String>) -> String {
    json(&client::search(&usable(&addresses), &server_key()))
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct Connected {
    session: u32,
    full_name: String,
    hostname: String,
    #[serde(flatten)]
    status: Status,
    /// None: an empty new one.
    conversation: Option<Conversation>,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
enum LoginAnswer {
    Connected(Connected),
    Refused(Refusal),
}

/// Logs in; an earlier session ends first (MC-10).
pub fn login(addresses: Vec<String>, username: String, password: String) -> String {
    let password = Zeroizing::new(password);
    SCANNER.close();
    end_current();
    json(&match client::login(&usable(&addresses), &server_key(), &username, Password::from(password.as_str())) {
        Ok(logged_in) => LoginAnswer::Connected(open(logged_in)),
        Err(refusal) => LoginAnswer::Refused(refusal),
    })
}

/// Makes a logged-in link the app's one session.
fn open(logged_in: LoggedIn) -> Connected {
    let LoggedIn { computer, connected } = &logged_in;
    let mut current = lock(&CURRENT);
    let number = NEXT.fetch_add(1, std::sync::atomic::Ordering::SeqCst);
    let answer = Connected {
        session: number,
        full_name: computer.certificate.full_name.clone(),
        hostname: computer.welcome.computer.clone(),
        status: connected.status,
        conversation: connected.conversation.clone(),
    };
    *current = Some(Open { number, link: Some(logged_in), session: None });
    answer
}

/// The code on a computer's screen, if any.
static SCANNER: Scanner = Scanner::new();

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
enum QrRequestAnswer {
    Shown(u32),
    Refused(NoCode),
}

/// Asks the computer `computer` (`client::Listed::id`) to show a code. Shown: the code's number, for `qr_closed`.
pub fn request_qr(addresses: Vec<String>, computer: String) -> String {
    json(&match SCANNER.request(&usable(&addresses), &server_key(), &computer) {
        Ok(number) => QrRequestAnswer::Shown(number),
        Err(reason) => QrRequestAnswer::Refused(reason),
    })
}

/// Waits until the computer closes code `number`: `qr::Closed`, or null when this phone closed or sent it first.
pub fn qr_closed(number: u32) -> String {
    json(&SCANNER.closed(number))
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
enum QrSubmitAnswer {
    Connected(Connected),
    /// Nothing was sent, the code still shows.
    WrongComputer(()),
    Closed(Closed),
}

/// A scanned text; an earlier session ends before the new one starts (MC-10).
pub fn submit_qr(scanned: String) -> String {
    let scanned = Zeroizing::new(scanned);
    json(&match SCANNER.submit(&scanned) {
        Ok(logged_in) => {
            end_current();
            QrSubmitAnswer::Connected(open(logged_in))
        }
        Err(NotConnected::WrongComputer) => QrSubmitAnswer::WrongComputer(()),
        Err(NotConnected::Closed(reason)) => QrSubmitAnswer::Closed(reason),
    })
}

/// The colleague left the scanner.
pub fn close_qr() {
    SCANNER.close();
}

static NEXT: std::sync::atomic::AtomicU32 = std::sync::atomic::AtomicU32::new(1);

/// Everything that happens to session `number`, as `session::Update`. The last one is `ended`.
pub fn session_updates(number: u32, updates: StreamSink<String>) {
    let mut current = lock(&CURRENT);
    let Some(open) = current.as_mut().filter(|open| open.number == number) else { return };
    let Some(logged_in) = open.link.take() else { return };
    let fingerprint = key_fingerprint(&logged_in.computer.certificate.public_key);
    let reach = Box::new(move |addresses: &[SocketAddr]| reach(addresses, &server_key(), &fingerprint));
    let listener = Box::new(move |update| updates.add(json(&update)).is_ok());
    let hidden_since = *lock(&HIDDEN_SINCE);
    // Also when the computer ends it: its key must not wait here for the next login (MC-10).
    let on_end = Box::new(move || drop(take_current(number)));
    open.session = Some(Session::start(logged_in, boot_clock, reach, hidden_since, listener, on_end));
}

/// Takes session `number` out, if it is still the app's one.
fn take_current(number: u32) -> Option<Open> {
    lock(&CURRENT).take_if(|open| open.number == number)
}

/// The requests of `BridgeClient`.
pub enum RequestKind {
    Send,
    Stop,
    Decide,
    Undo,
    Recheck,
    Retry,
    NewConversation,
    /// The list, after the conversation `value` last written to `at`; from its start with an empty `value`.
    Conversations,
    Open,
    /// The messages of conversation `value` before number `at`.
    Messages,
    Delete,
}

/// Sends a request of session `number`: `value` is its text, token or conversation. What it reads comes with
/// `id`, then its end as `done` or `failed`. False when the session is over.
pub fn request(number: u32, id: u32, kind: RequestKind, value: String, confirm: bool, at: i64) -> bool {
    let frame = match kind {
        // The phone's time zone is not known yet; the computer works in its own.
        RequestKind::Send => FromPhone::Send { text: value, time_zone: String::new() },
        RequestKind::Stop => FromPhone::Stop,
        RequestKind::Decide => FromPhone::Decide { token: value, confirm, payment: None },
        RequestKind::Undo => FromPhone::Undo { token: value },
        RequestKind::Recheck => FromPhone::Recheck { token: value },
        RequestKind::Retry => FromPhone::Retry,
        RequestKind::NewConversation => FromPhone::NewConversation,
        RequestKind::Conversations => {
            FromPhone::Conversations { after: (!value.is_empty()).then_some(ListedAt { updated_at: at, id: value }) }
        }
        RequestKind::Open => FromPhone::Open { conversation: value },
        RequestKind::Messages => FromPhone::Messages { conversation: value, before: at },
        RequestKind::Delete => FromPhone::Delete { conversation: value },
    };
    let session = session(number);
    if let Some(session) = &session {
        session.request(id.into(), frame);
    }
    session.is_some()
}

/// «ثبت دریافتی» on the payment card of `token`, sent once like every tap; answered as `request`.
pub fn pay(number: u32, id: u32, token: String, method: String, advance: bool) -> bool {
    let session = session(number);
    if let Some(session) = &session {
        session.request(id.into(), FromPhone::Decide { token, confirm: true, payment: Some(PaymentTap { method, advance }) });
    }
    session.is_some()
}

/// `phone_protocol::media::Kind`.
pub enum AttachmentKind {
    Photo,
    Recording,
    AudioFile,
}

/// Sends a photo or recording of session `number` ahead of the message it belongs to, one at a time. How far it is comes
/// as `progress`, its end as `done` or `failed`. False when the session is over.
pub fn attach(number: u32, id: u32, kind: AttachmentKind, data: Vec<u8>) -> bool {
    let kind = match kind {
        AttachmentKind::Photo => Kind::Photo,
        AttachmentKind::Recording => Kind::Recording,
        AttachmentKind::AudioFile => Kind::AudioFile,
    };
    let data = Zeroizing::new(data);
    let session = session(number);
    if let Some(session) = &session {
        session.attach(id.into(), kind, data);
    }
    session.is_some()
}

/// The colleague stopped, or a part of the message failed: what was attached and not used goes. An attachment on its
/// way gets no update any more.
pub fn drop_attachments(number: u32) {
    if let Some(session) = session(number) {
        session.drop_attachments();
    }
}

pub fn set_visible(visible: bool) {
    let current = lock(&CURRENT);
    *lock(&HIDDEN_SINCE) = (!visible).then(boot_clock);
    let session = current.as_ref().and_then(|open| open.session.clone());
    drop(current);
    if let Some(session) = session {
        session.set_visible(visible);
    }
}

/// Where computers are now, for a session `number` that looks for its own.
pub fn found_addresses(number: u32, addresses: Vec<String>) {
    if let Some(session) = session(number) {
        session.set_addresses(&usable(&addresses));
    }
}

/// The screens of session `number` dropped the conversation: it comes anew as a `conversation` update.
pub fn forget_conversation(number: u32) {
    if let Some(session) = session(number) {
        session.forget_conversation();
    }
}

/// «قطع اتصال» of session `number`; nothing when another one took its place.
pub fn disconnect(number: u32) {
    if lock(&CURRENT).as_ref().is_some_and(|open| open.number == number) {
        end_current();
    }
}

fn session(number: u32) -> Option<Arc<Session>> {
    lock(&CURRENT).as_ref().filter(|open| open.number == number).and_then(|open| open.session.clone())
}

fn end_current() {
    let open = lock(&CURRENT).take();
    if let Some(session) = open.and_then(|open| open.session) {
        session.disconnect();
    }
}

fn json(value: &impl Serialize) -> String {
    serde_json::to_string(value).expect("these types always serialize")
}
