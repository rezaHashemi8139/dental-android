//! The phone's side against the desktop's real bridge, assistant and database: start the desktop's
//! `phone_test_host`, then
//!
//!   DENTAL_PHONE_TEST_ADDRESS=127.0.0.1:<its port> cargo test end_to_end -- --ignored
//!
//! Loopback is refused by `computers::usable`, so these tests call the client below it.

use std::net::SocketAddr;
use std::sync::mpsc::{channel, Receiver};
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use phone_protocol::channel::{FromPhone, Password};
use phone_protocol::media::Kind;
use phone_protocol::pairing::key_fingerprint;
use phone_protocol::to_phone::{Action, Card, Conversation, Event};

use zeroize::Zeroizing;

use crate::client::{login, search, LoggedIn, Reason, Refusal, Status};
use crate::clock::{boot_clock, Clock};
use crate::computers::reach;
use crate::session::{EndReason, Session, Update};

/// The desktop tests' own key pair and password (`lan_channel::tests::server_key`, `phone_bridge::tests::PASSWORD`).
fn server_key() -> [u8; 32] {
    ed25519_dalek::SigningKey::from_bytes(&[42; 32]).verifying_key().to_bytes()
}
const PASSWORD: &str = "Passw0rd-user10";

fn address() -> SocketAddr {
    std::env::var("DENTAL_PHONE_TEST_ADDRESS").expect("DENTAL_PHONE_TEST_ADDRESS").parse().unwrap()
}

fn refused(username: &str, password: &str) -> Refusal {
    match login(&[address()], &server_key(), username, Password::from(password)) {
        Err(refusal) => refusal,
        Ok(_) => panic!("logged in"),
    }
}

fn next(updates: &Receiver<Update>) -> Update {
    updates.recv_timeout(Duration::from_secs(10)).expect("an update")
}

/// A session in the app's way, but for the addresses it may open.
fn start(logged_in: LoggedIn) -> (Arc<Session>, Receiver<Update>) {
    start_at(logged_in, boot_clock)
}

fn start_at(logged_in: LoggedIn, clock: Clock) -> (Arc<Session>, Receiver<Update>) {
    let fingerprint = key_fingerprint(&logged_in.computer.certificate.public_key);
    let (tell, updates) = channel();
    let reach = Box::new(move |addresses: &[SocketAddr]| reach(addresses, &server_key(), &fingerprint));
    let listener = Box::new(move |update| tell.send(update).is_ok());
    (Session::start(logged_in, clock, reach, None, listener, Box::new(|| ())), updates)
}

/// The cards and texts until request `id` is done.
fn until_done(updates: &Receiver<Update>, id: u64) -> Vec<Event> {
    let mut events = Vec::new();
    loop {
        match next(updates) {
            Update::Assistant { event } => events.push(event),
            Update::Conversation { .. } => events.clear(),
            Update::Done { request } if request == id => return events,
            Update::Failed { message, .. } => panic!("failed: {}", message.key),
            _ => panic!("another update"),
        }
    }
}

fn confirm_token(events: &[Event]) -> String {
    let cards = events.iter().filter_map(|event| match event {
        Event::Card { card: Card::Confirm { token, action: Action::Create, .. }, .. } => Some(token.clone()),
        _ => None,
    });
    cards.last().expect("a booking card")
}

#[test]
#[ignore = "needs the desktop's phone_test_host"]
fn a_colleague_books_from_the_phone() {
    let addresses = [address()];
    let found = search(&addresses, &server_key());
    assert_eq!(found.status, Status::Found);
    assert_eq!((found.computers[0].full_name.as_str(), found.computers[0].hostname.as_str()), ("User 10", "DESKTOP-TEST"));

    // A computer whose certificate another key signed is not listed.
    assert_eq!(search(&addresses, &[7; 32]).status, Status::NoComputer);
    assert_eq!(refused("user11", PASSWORD).reason, Reason::NotOpen);
    assert_eq!(refused("user10", "wrong").reason, Reason::WrongPassword);

    let Ok(logged_in) = login(&addresses, &server_key(), " USER10 ", Password::from(PASSWORD)) else { panic!("refused") };
    assert!(logged_in.connected.conversation.is_none() && !logged_in.connected.status.offline);
    let (session, updates) = start(logged_in);

    // The first message starts the conversation by itself.
    session.request(1, FromPhone::Send { text: "book".into(), time_zone: String::new() });
    let events = until_done(&updates, 1);
    assert!(matches!(&events[0], Event::Sent { text, .. } if text == "book"));
    session.request(2, FromPhone::Decide { token: confirm_token(&events), confirm: false, payment: None });
    let events = until_done(&updates, 2);
    assert!(events.iter().any(|event| matches!(event, Event::Card { card: Card::Cancelled { .. }, .. })));

    session.request(3, FromPhone::Send { text: "again".into(), time_zone: String::new() });
    let events = until_done(&updates, 3);
    session.request(4, FromPhone::Decide { token: confirm_token(&events), confirm: true, payment: None });
    let events = until_done(&updates, 4);
    assert!(events.iter().any(|event| matches!(event, Event::Card { card: Card::Done { action: Action::Create, .. }, .. })));

    // Nothing more comes after a disconnect, and the computer is free for the next login.
    session.disconnect();
    assert!(updates.recv_timeout(Duration::from_secs(2)).is_err());

    // A login from another phone ends the first one.
    let connect = || {
        let Ok(logged_in) = login(&addresses, &server_key(), "user10", Password::from(PASSWORD)) else { panic!("refused") };
        start(logged_in)
    };
    let (_first, first_updates) = connect();
    let (second, _second_updates) = connect();
    assert!(matches!(next(&first_updates), Update::Ended { reason: EndReason::Replaced }));
    second.disconnect();
}

// QR login (AC-10 to AC-17, AC-64). The host's control port plays the colleague at the computer:
// DENTAL_PHONE_TEST_CONTROL=<port> for both sides.

use std::io::{BufRead as _, BufReader, Write as _};
use std::net::{Shutdown, TcpListener, TcpStream};
use std::thread;
use std::time::Instant;

use crate::qr::{Closed, NoCode, NotConnected, Scanner};

fn control(command: &str) -> String {
    let port = std::env::var("DENTAL_PHONE_TEST_CONTROL").expect("DENTAL_PHONE_TEST_CONTROL");
    let mut link = TcpStream::connect(format!("127.0.0.1:{port}")).unwrap();
    writeln!(link, "{command}").unwrap();
    let mut answer = String::new();
    BufReader::new(link).read_line(&mut answer).unwrap();
    answer.trim_end().to_owned()
}

/// A computer of its own for a test: each computer limits how often codes are asked for.
struct Desk {
    port: String,
    id: String,
}

impl Desk {
    fn new() -> Self {
        let mut desk = Self { port: control("new"), id: String::new() };
        desk.id = search(&[desk.address()], &server_key()).computers.remove(0).id;
        desk
    }

    fn address(&self) -> SocketAddr {
        format!("127.0.0.1:{}", self.port).parse().unwrap()
    }

    fn tell(&self, command: &str) -> String {
        control(&format!("{command} {}", self.port))
    }

    fn tell_with(&self, command: &str, value: u32) {
        control(&format!("{command} {} {value}", self.port));
    }

    fn request(&self, scanner: &Scanner) -> Result<u32, NoCode> {
        scanner.request(&[self.address()], &server_key(), &self.id)
    }

    /// The computer notices a closed link within a second or so.
    fn screen_closes(&self) {
        let started = Instant::now();
        while !self.tell("code").is_empty() {
            assert!(started.elapsed() < Duration::from_secs(5), "the code still shows");
            thread::sleep(Duration::from_millis(100));
        }
    }
}

fn rejected(result: Result<LoggedIn, NotConnected>) -> NotConnected {
    match result {
        Err(reason) => reason,
        Ok(_) => panic!("connected"),
    }
}

#[test]
#[ignore = "needs the desktop's phone_test_host"]
fn a_scanned_code_connects_once() {
    let (desk, scanner) = (Desk::new(), Arc::new(Scanner::new()));
    let number = desk.request(&scanner).unwrap();
    let waiting = thread::spawn({
        let scanner = Arc::clone(&scanner);
        move || scanner.closed(number)
    });
    let code = desk.tell("code");

    // AC-15: another phone gets no code meanwhile, and this one still works. AC-13: nor can it use this one.
    let other = Scanner::new();
    assert_eq!(desk.request(&other), Err(NoCode::Busy));
    assert_eq!(rejected(other.submit(&code)), NotConnected::Closed(Closed::Expired));

    let Ok(logged_in) = scanner.submit(&code) else { panic!("not connected") };
    assert_eq!(logged_in.computer.certificate.full_name, "User 10");
    assert_eq!(waiting.join().unwrap(), None, "the scan was first");
    desk.screen_closes();

    // It is a session like after a password.
    let (session, updates) = start(logged_in);
    session.request(1, FromPhone::Send { text: "book".into(), time_zone: String::new() });
    confirm_token(&until_done(&updates, 1));

    // Used once: neither this link nor a new code takes it again.
    assert_eq!(rejected(scanner.submit(&code)), NotConnected::Closed(Closed::Expired));
    desk.request(&scanner).unwrap();
    assert_eq!(rejected(scanner.submit(&code)), NotConnected::Closed(Closed::Expired));
    desk.screen_closes();
    session.disconnect();
}

#[test]
#[ignore = "needs the desktop's phone_test_host"]
fn a_code_of_another_computer_is_not_sent() {
    let (asked, other) = (Desk::new(), Desk::new());
    let (scanner, others) = (Scanner::new(), Scanner::new());
    asked.request(&scanner).unwrap();
    other.request(&others).unwrap();
    let code = asked.tell("code");
    for text in [other.tell("code").as_str(), "https://example.com", ""] {
        assert_eq!(rejected(scanner.submit(text)), NotConnected::WrongComputer);
    }
    // Neither was burnt.
    assert_eq!(asked.tell("code"), code);
    assert!(!other.tell("code").is_empty());
    assert!(scanner.submit(&code).is_ok());

    // MC-3: another certificate key than the listed one is asked for nothing.
    others.close();
    other.screen_closes();
    assert_eq!(scanner.request(&[other.address()], &server_key(), &asked.id), Err(NoCode::Unavailable));
    assert!(other.tell("code").is_empty());
}

#[test]
#[ignore = "needs the desktop's phone_test_host"]
fn the_computer_closes_a_code() {
    // «انصراف»; then nobody gets a code for a minute.
    let (desk, scanner) = (Desk::new(), Scanner::new());
    let number = desk.request(&scanner).unwrap();
    let code = desk.tell("code");
    desk.tell("cancel");
    assert_eq!(scanner.closed(number), Some(Closed::CancelledOnComputer));
    assert_eq!(rejected(scanner.submit(&code)), NotConnected::Closed(Closed::Expired));
    assert_eq!(desk.request(&scanner), Err(NoCode::Busy));

    // Locked while it shows, then asked again.
    let desk = Desk::new();
    let number = desk.request(&scanner).unwrap();
    desk.tell("lock");
    assert_eq!(scanner.closed(number), Some(Closed::Expired));
    assert_eq!(desk.request(&scanner), Err(NoCode::Unavailable));

    // `mobile.use` was taken away since it was listed.
    let desk = Desk::new();
    desk.tell("role");
    assert_eq!(desk.request(&scanner), Err(NoCode::Unavailable));
    assert!(desk.tell("code").is_empty());
}

#[test]
#[ignore = "needs the desktop's phone_test_host"]
fn a_wrong_secret_burns_the_code() {
    let (desk, scanner) = (Desk::new(), Scanner::new());
    desk.request(&scanner).unwrap();
    let forged = format!("DQR1.{}.{}", "0".repeat(32), desk.id);
    assert_eq!(rejected(scanner.submit(&forged)), NotConnected::Closed(Closed::Expired));
    desk.screen_closes();

    // Leaving the scanner closes the code too. At most 3 codes in 5 minutes.
    for _ in 0..2 {
        let number = desk.request(&scanner).unwrap();
        scanner.close();
        assert_eq!(scanner.closed(number), None);
        desk.screen_closes();
    }
    assert_eq!(desk.request(&scanner), Err(NoCode::Busy));
}

#[test]
#[ignore = "needs the desktop's phone_test_host"]
fn a_broken_link_closes_the_code() {
    let (desk, scanner) = (Desk::new(), Scanner::new());
    // Passes one link on until it is cut.
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let through = listener.local_addr().unwrap();
    let to = desk.address();
    let passing = thread::spawn(move || {
        let (phone, _) = listener.accept().unwrap();
        let computer = TcpStream::connect(to).unwrap();
        for (from, to) in [(&phone, &computer), (&computer, &phone)] {
            let (mut from, mut to) = (from.try_clone().unwrap(), to.try_clone().unwrap());
            thread::spawn(move || std::io::copy(&mut from, &mut to));
        }
        (phone, computer)
    });
    let number = scanner.request(&[through], &server_key(), &desk.id).unwrap();
    assert!(!desk.tell("code").is_empty());
    let (phone, computer) = passing.join().unwrap();
    phone.shutdown(Shutdown::Both).unwrap();
    computer.shutdown(Shutdown::Both).unwrap();
    assert_eq!(scanner.closed(number), Some(Closed::Failed));
    desk.screen_closes();
}

#[test]
#[ignore = "needs the desktop's phone_test_host; takes 2 minutes"]
fn a_code_expires() {
    let (desk, scanner) = (Desk::new(), Scanner::new());
    let started = Instant::now();
    let number = desk.request(&scanner).unwrap();
    assert_eq!(scanner.closed(number), Some(Closed::Expired));
    assert!(started.elapsed() > Duration::from_secs(110));
    assert!(desk.tell("code").is_empty());
}

// The connection that comes back (FR-19), and the colleague's own conversations (FR-32 to FR-34).

/// The network between the phone and a computer: it can be cut, and mended.
struct Network {
    address: SocketAddr,
    down: Arc<AtomicBool>,
    links: Arc<Mutex<Vec<TcpStream>>>,
}

impl Network {
    fn to(desk: &Desk) -> Self {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let network = Self { address: listener.local_addr().unwrap(), down: Arc::default(), links: Arc::default() };
        let (down, links, to) = (Arc::clone(&network.down), Arc::clone(&network.links), desk.address());
        thread::spawn(move || {
            for phone in listener.incoming().flatten().filter(|_| !down.load(Ordering::SeqCst)) {
                let Ok(computer) = TcpStream::connect(to) else { continue };
                for (from, to) in [(&phone, &computer), (&computer, &phone)] {
                    let (mut from, mut to) = (from.try_clone().unwrap(), to.try_clone().unwrap());
                    thread::spawn(move || {
                        let _ = std::io::copy(&mut from, &mut to);
                        let _ = to.shutdown(Shutdown::Write);
                    });
                }
                links.lock().unwrap().extend([phone, computer]);
            }
        });
        network
    }

    fn cut(&self) {
        self.down.store(true, Ordering::SeqCst);
        for link in self.links.lock().unwrap().drain(..) {
            let _ = link.shutdown(Shutdown::Both);
        }
    }

    fn mend(&self) {
        self.down.store(false, Ordering::SeqCst);
    }

    fn login(&self) -> LoggedIn {
        let Ok(logged_in) = login(&[self.address], &server_key(), "user10", Password::from(PASSWORD)) else { panic!("refused") };
        logged_in
    }
}

fn expect_link(updates: &Receiver<Update>, down: bool) {
    loop {
        match next(updates) {
            Update::Link { reconnecting } => return assert_eq!(reconnecting, down),
            Update::Ended { reason } => panic!("ended: {reason:?}"),
            _ => {}
        }
    }
}

/// The conversation that comes next.
fn conversation(updates: &Receiver<Update>) -> Conversation {
    loop {
        match next(updates) {
            Update::Conversation { conversation } => return conversation.expect("a conversation"),
            Update::Failed { message, .. } => panic!("failed: {}", message.key),
            Update::Ended { reason } => panic!("ended: {reason:?}"),
            _ => {}
        }
    }
}

#[test]
#[ignore = "needs the desktop's phone_test_host"]
fn a_locked_phone_comes_back_hours_later_with_the_result() {
    static SKIPPED: AtomicU64 = AtomicU64::new(0);
    let desk = Desk::new();
    let network = Network::to(&desk);
    let (session, updates) = start_at(network.login(), || boot_clock() + Duration::from_secs(SKIPPED.load(Ordering::SeqCst)));
    session.request(1, FromPhone::Send { text: "book".into(), time_zone: String::new() });
    let events = until_done(&updates, 1);
    session.request(2, FromPhone::Decide { token: confirm_token(&events), confirm: false, payment: None });
    until_done(&updates, 2);

    // The phone is locked while the next turn runs, and its link goes after 2 minutes.
    desk.tell_with("slow", 1500);
    session.request(3, FromPhone::Send { text: "again".into(), time_zone: String::new() });
    thread::sleep(Duration::from_millis(500));
    session.set_visible(false);
    SKIPPED.store(6 * 3600, Ordering::SeqCst);
    expect_link(&updates, true);
    thread::sleep(Duration::from_secs(3));
    assert!(updates.try_recv().is_err(), "a locked phone does not try");
    desk.tell_with("slow", 0);

    // As Dart does on the way back: what it showed is gone.
    session.forget_conversation();
    session.set_visible(true);
    let shown = conversation(&updates);
    let token = confirm_token(&shown.live);
    assert!(shown.live.iter().any(|event| matches!(event, Event::Sent { text, .. } if text == "again")));
    session.request(4, FromPhone::Decide { token, confirm: true, payment: None });
    let mut done = Vec::new();
    while !done.contains(&4) {
        match next(&updates) {
            Update::Done { request } => done.push(request),
            Update::Failed { message, .. } => panic!("failed: {}", message.key),
            _ => {}
        }
    }
    assert_eq!(done, [3, 4], "the request of before the lock ended too");
    assert_eq!(desk.tell("appointments"), "1");
    session.disconnect();
}

#[test]
#[ignore = "needs the desktop's phone_test_host"]
fn a_computer_that_locked_meanwhile_ends_it() {
    static SKIPPED: AtomicU64 = AtomicU64::new(0);
    let desk = Desk::new();
    let network = Network::to(&desk);
    let (session, updates) = start_at(network.login(), || boot_clock() + Duration::from_secs(SKIPPED.load(Ordering::SeqCst)));
    session.request(1, FromPhone::Send { text: "book".into(), time_zone: String::new() });
    until_done(&updates, 1);
    session.set_visible(false);
    SKIPPED.store(300, Ordering::SeqCst);
    expect_link(&updates, true);
    desk.tell("lock");
    desk.tell("unlock");
    session.set_visible(true);
    assert!(matches!(next(&updates), Update::Ended { reason: EndReason::ComputerSessionEnded }));
}

#[test]
#[ignore = "needs the desktop's phone_test_host"]
fn a_tap_whose_link_breaks_books_once() {
    let desk = Desk::new();
    let network = Network::to(&desk);
    let (session, updates) = start(network.login());
    for round in 0..3 {
        let id = 10 * round;
        session.request(id + 1, FromPhone::Send { text: "book".into(), time_zone: String::new() });
        let token = confirm_token(&until_done(&updates, id + 1));
        desk.tell_with("slow", 1000);
        session.request(id + 2, FromPhone::Decide { token: token.clone(), confirm: true, payment: None });
        thread::sleep(Duration::from_millis(300));
        network.cut();
        expect_link(&updates, true);
        thread::sleep(Duration::from_secs(1));
        network.mend();
        // The phone hears the true end of what it asked, without asking again.
        let mut result = Vec::new();
        loop {
            match next(&updates) {
                Update::Assistant { event } => result.push(event),
                Update::Done { request } if request == id + 2 => break,
                Update::Failed { message, .. } => panic!("failed: {}", message.key),
                Update::Ended { reason } => panic!("ended: {reason:?}"),
                _ => {}
            }
        }
        assert!(result.iter().any(|event| matches!(event, Event::Card { card: Card::Done { action: Action::Create, .. }, .. })));
        assert_eq!(desk.tell("appointments"), (round + 1).to_string());
        desk.tell_with("slow", 0);
        // A second tap on the same card books nothing.
        session.request(id + 3, FromPhone::Decide { token, confirm: true, payment: None });
        loop {
            match next(&updates) {
                Update::Failed { request, .. } | Update::Done { request } if request == id + 3 => break,
                _ => {}
            }
        }
        assert_eq!(desk.tell("appointments"), (round + 1).to_string());
    }
    session.disconnect();
}

/// FR-37, AC-103, AC-104: photos and a recording of 3 minutes reach the computer, which refuses what it must not take. A
/// link that breaks on the way fails them, and the next try works.
#[test]
#[ignore = "needs the desktop's phone_test_host"]
fn photos_and_a_recording_reach_the_computer() {
    let desk = Desk::new();
    let network = Network::to(&desk);
    let (session, updates) = start(network.login());
    let of = |head: &[u8], size: usize| {
        let mut data = head.to_vec();
        data.resize(size, 7);
        Zeroizing::new(data)
    };
    let (photo, sound) = (&b"\xff\xd8\xff"[..], &b"RIFF\0\0\0\0WAVEfmt "[..]);
    // The key of its failure, if it failed.
    let end = |id: u64| loop {
        match next(&updates) {
            Update::Progress { .. } => {}
            Update::Done { request } if request == id => return None,
            Update::Failed { request, message } if request == id => return Some(message.key),
            _ => panic!("another update"),
        }
    };
    for (id, kind, data, failure) in [
        (1, Kind::Recording, of(sound, 5_760_044), None),
        (2, Kind::AudioFile, of(sound, 100), Some("mobile.errors.unexpected")),
        (3, Kind::Photo, of(photo, 2 * 1024 * 1024), None),
        (4, Kind::Photo, of(b"\x89PNG", 5000), Some("mobile.errors.unexpected")),
        (5, Kind::Photo, of(photo, 1), Some("mobile.errors.unexpected")),
        (6, Kind::Photo, of(photo, 900_000), None),
        (7, Kind::Photo, of(photo, 900_000), None),
        (8, Kind::Photo, of(photo, 900_000), Some("mobile.photos.max")),
    ] {
        session.attach(id, kind, data);
        assert_eq!(end(id).as_deref(), failure, "attachment {id}");
    }
    // Stopped: there is room again.
    session.attach(9, Kind::Recording, of(sound, 5_000_000));
    session.drop_attachments();
    session.attach(10, Kind::Recording, of(sound, 5_760_044));
    assert_eq!(end(10), None);

    session.drop_attachments();
    session.attach(11, Kind::Recording, of(sound, 5_760_044));
    assert!(matches!(next(&updates), Update::Progress { request: 11, .. }));
    network.cut();
    loop {
        match next(&updates) {
            Update::Failed { request: 11, .. } => break,
            Update::Link { reconnecting: true } | Update::Progress { .. } => {}
            _ => panic!("another update"),
        }
    }
    network.mend();
    while !matches!(next(&updates), Update::Link { reconnecting: false }) {}
    session.attach(12, Kind::Recording, of(sound, 5_760_044));
    assert_eq!(end(12), None, "what was there went with the link");
    session.disconnect();
}

#[test]
#[ignore = "needs the desktop's phone_test_host"]
fn the_own_conversations_are_listed_read_and_deleted() {
    let desk = Desk::new();
    let network = Network::to(&desk);
    let (session, updates) = start(network.login());
    let list = |id| {
        session.request(id, FromPhone::Conversations { after: None });
        let mut listed = None;
        loop {
            match next(&updates) {
                Update::Conversations { request, items, more } if request == id => listed = Some((items, more)),
                Update::Done { request } if request == id => return listed.expect("the list"),
                Update::Failed { message, .. } => panic!("failed: {}", message.key),
                _ => {}
            }
        }
    };
    assert!(list(1).0.is_empty());
    session.request(2, FromPhone::Send { text: "first".into(), time_zone: String::new() });
    until_done(&updates, 2);
    session.request(3, FromPhone::NewConversation);
    until_done(&updates, 3);
    session.request(4, FromPhone::Send { text: "second".into(), time_zone: String::new() });
    until_done(&updates, 4);
    let (items, more) = list(5);
    assert_eq!((items.iter().map(|item| item.title.as_str()).collect::<Vec<_>>(), more), (vec!["second", "first"], false));
    let first = items[1].id.clone();

    session.request(6, FromPhone::Open { conversation: first.clone() });
    let shown = conversation(&updates);
    assert_eq!((shown.id.as_str(), shown.part.from, shown.part.more), (first.as_str(), 1, false));
    assert!(shown.part.messages.iter().any(|message| message.kind == "user" && message.text == "first"));
    until_done(&updates, 6);

    // Deleting the open one leaves an empty new one on the phone; deleting it again finds nothing.
    session.request(7, FromPhone::Delete { conversation: first.clone() });
    let empty = conversation(&updates);
    assert!(empty.id != first && empty.part.messages.is_empty());
    until_done(&updates, 7);
    assert_eq!(list(8).0.len(), 1);
    session.request(9, FromPhone::Delete { conversation: first });
    assert!(matches!(next(&updates), Update::Failed { message, .. } if message.key == "assistant.errors.conversationNotFound"));
    session.disconnect();
}
