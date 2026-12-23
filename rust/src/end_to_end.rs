//! The phone's side against the desktop's real bridge, assistant and database: start the desktop's
//! `phone_test_host`, then
//!
//!   DENTAL_PHONE_TEST_ADDRESS=127.0.0.1:<its port> cargo test end_to_end -- --ignored
//!
//! Loopback is refused by `computers::usable`, so these tests call the client below it.

use std::net::SocketAddr;
use std::sync::mpsc::{channel, Receiver};
use std::time::Duration;

use phone_protocol::channel::{FromPhone, Password};
use phone_protocol::to_phone::{Action, Card, Event};

use crate::client::{login, search, LoggedIn, Reason, Refusal, Status};
use crate::clock::boot_clock;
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

/// The cards and texts until request `id` is done.
fn until_done(updates: &Receiver<Update>, id: u64) -> Vec<Event> {
    let mut events = Vec::new();
    loop {
        match next(updates) {
            Update::Assistant { event } => events.push(event),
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

    let Ok(LoggedIn { computer, conversation, offline, .. }) = login(&addresses, &server_key(), " USER10 ", Password::from(PASSWORD)) else {
        panic!("refused");
    };
    assert!(conversation.is_none() && !offline);
    let (tell, updates) = channel();
    let session = Session::start(computer.sender, computer.receiver, conversation, boot_clock, None, Box::new(move |update| tell.send(update).is_ok()), Box::new(|| ()));

    // The first message starts the conversation by itself.
    session.request(1, FromPhone::Send { text: "book".into(), time_zone: String::new() });
    let events = until_done(&updates, 1);
    assert!(matches!(&events[0], Event::Sent { text } if text == "book"));
    session.request(2, FromPhone::Decide { token: confirm_token(&events), confirm: false });
    let events = until_done(&updates, 2);
    assert!(events.iter().any(|event| matches!(event, Event::Card { card: Card::Cancelled { .. }, .. })));

    session.request(3, FromPhone::Send { text: "again".into(), time_zone: String::new() });
    let events = until_done(&updates, 3);
    session.request(4, FromPhone::Decide { token: confirm_token(&events), confirm: true });
    let events = until_done(&updates, 4);
    assert!(events.iter().any(|event| matches!(event, Event::Card { card: Card::Done { action: Action::Create, .. }, .. })));

    // Nothing more comes after a disconnect, and the computer is free for the next login.
    session.disconnect();
    assert!(updates.recv_timeout(Duration::from_secs(2)).is_err());

    // A login from another phone ends the first one.
    let connect = || {
        let logged_in = login(&addresses, &server_key(), "user10", Password::from(PASSWORD));
        let Ok(LoggedIn { computer, conversation, .. }) = logged_in else { panic!("refused") };
        let (tell, updates) = channel();
        (Session::start(computer.sender, computer.receiver, conversation, boot_clock, None, Box::new(move |update| tell.send(update).is_ok()), Box::new(|| ())), updates)
    };
    let (_first, first_updates) = connect();
    let (second, _second_updates) = connect();
    assert!(matches!(next(&first_updates), Update::Ended { reason: EndReason::Replaced }));
    second.disconnect();
}
