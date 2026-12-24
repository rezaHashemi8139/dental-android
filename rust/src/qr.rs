//! Connecting with the code on the computer's screen (FR-10..FR-13, MC-3, MC-8). The code belongs to the link
//! that asked for it: closing the link closes the code on the computer, which also may close it at any time.
//! The scanned text is kept nowhere and never printed.

use std::net::SocketAddr;
use std::sync::atomic::{AtomicU32, Ordering};
use std::sync::Mutex;
use std::thread;
use std::time::Duration;

use phone_protocol::channel::{FromPhone, Request};
use phone_protocol::frames::Result as FrameResult;
use phone_protocol::pairing::{key_fingerprint, QR_PREFIX, QR_SECRET_BYTES};
use phone_protocol::to_phone::ToPhone;
use serde::Serialize;
use zeroize::Zeroize as _;

use crate::client::LoggedIn;
use crate::computers::{find, Computer};
use crate::session::lock;

/// The computer answers at once; reading the conversation may take it a moment.
const ANSWER_TIME: Duration = Duration::from_secs(15);
/// How often the open scanner looks for a word of the computer.
const POLL: Duration = Duration::from_millis(250);
/// Only whether something arrived already.
const AT_ONCE: Duration = Duration::from_millis(1);

/// Why no code shows on the computer.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub enum NoCode {
    /// Gone, locked, with another certificate key, or its colleague may not use the phone.
    Unavailable,
    /// It shows a code already, was asked too often, or «انصراف» was pressed there just now.
    Busy,
    Failed,
}

/// Why a code closed without connecting.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub enum Closed {
    Expired,
    CancelledOnComputer,
    /// The link broke, or the computer had a fault.
    Failed,
}

/// Why a scanned text did not connect.
#[derive(Debug, PartialEq, Eq)]
pub enum NotConnected {
    /// Not the code of the asked computer: nothing was sent, and its code still shows.
    WrongComputer,
    Closed(Closed),
}

/// The app's one code, from the request until it is used or closed.
pub struct Scanner {
    shown: Mutex<Option<Shown>>,
    next: AtomicU32,
}

struct Shown {
    number: u32,
    /// None while the computer checks the scanned code.
    computer: Option<Computer>,
}

impl Scanner {
    pub const fn new() -> Self {
        Self { shown: Mutex::new(None), next: AtomicU32::new(1) }
    }

    /// Asks the computer with the certificate key `id` stands for to show a code, on a new link; an earlier code
    /// closes first. The number is for `closed`.
    pub fn request(&self, addresses: &[SocketAddr], server_key: &[u8; 32], id: &str) -> Result<u32, NoCode> {
        self.close();
        let mut computer = find(addresses, server_key, id).filter(|computer| computer.welcome.mobile_allowed).ok_or(NoCode::Unavailable)?;
        computer.sender.send(&FromPhone::QrRequest).map_err(|_| NoCode::Unavailable)?;
        match computer.receiver.receive::<ToPhone>(ANSWER_TIME) {
            Ok(ToPhone::QrShown) => {}
            Ok(ToPhone::Refused { message }) => {
                return Err(match message.key.as_str() {
                    "mobile.errors.qrBusy" => NoCode::Busy,
                    // The last two: it locked, or «انصراف» came, before the code was on its screen.
                    "mobile.errors.notOpen" | "mobile.errors.roleNotAllowed" | "mobile.errors.qrInvalid" | "mobile.errors.qrCancelled" => {
                        NoCode::Unavailable
                    }
                    _ => NoCode::Failed,
                })
            }
            Ok(_) => return Err(NoCode::Failed),
            Err(_) => return Err(NoCode::Unavailable),
        }
        let number = self.next.fetch_add(1, Ordering::SeqCst);
        *lock(&self.shown) = Some(Shown { number, computer: Some(computer) });
        Ok(number)
    }

    /// Waits until the computer closes code `number`, or its link breaks. None when this phone was first:
    /// it closed the code or sent the scanned one.
    pub fn closed(&self, number: u32) -> Option<Closed> {
        loop {
            {
                let mut shown = lock(&self.shown);
                let current = shown.as_mut().filter(|shown| shown.number == number)?;
                // Silent while the code shows.
                if !matches!(current.computer.as_mut()?.receiver.wait(AT_ONCE), Ok(false)) {
                    let mut computer = shown.take()?.computer?;
                    drop(shown);
                    return Some(why(computer.receiver.receive(ANSWER_TIME)));
                }
            }
            thread::sleep(POLL);
        }
    }

    /// A scanned text. Only its secret is sent, once, and only after its fingerprint proved to be the one of
    /// the computer that shows the code.
    pub fn submit(&self, scanned: &str) -> Result<LoggedIn, NotConnected> {
        let expired = NotConnected::Closed(Closed::Expired);
        let (number, mut computer, mut submit) = {
            let mut shown = lock(&self.shown);
            let Some(Shown { number, computer }) = shown.as_mut() else { return Err(expired) };
            let Some(asked) = computer.as_ref() else { return Err(expired) };
            let secret = secret_of(scanned, &asked.certificate.public_key).ok_or(NotConnected::WrongComputer)?;
            let Some(asked) = computer.take() else { return Err(expired) };
            (*number, asked, FromPhone::QrSubmit { code: secret.to_owned() })
        };
        // Closed there a moment ago: its reason is read below, and nothing is sent any more.
        if matches!(computer.receiver.wait(AT_ONCE), Ok(false)) {
            // A failed write shows in the answer.
            let _ = computer.sender.send(&submit);
        }
        if let FromPhone::QrSubmit { code } = &mut submit {
            code.zeroize();
        }
        let answer = computer.receiver.receive::<ToPhone>(ANSWER_TIME);
        let left = lock(&self.shown).take_if(|shown| shown.number == number).is_none();
        match answer {
            Ok(ToPhone::Connected(_)) if left => {
                let _ = computer.sender.send(&Request { id: 0, frame: FromPhone::Disconnect });
                Err(expired)
            }
            Ok(ToPhone::Connected(connected)) => Ok(LoggedIn::new(computer, connected)),
            answer => Err(NotConnected::Closed(why(answer))),
        }
    }

    /// The colleague left the scanner: the code closes on the computer.
    pub fn close(&self) {
        *lock(&self.shown) = None;
    }
}

fn why(last_word: FrameResult<ToPhone>) -> Closed {
    match last_word {
        Ok(ToPhone::Refused { message }) => match message.key.as_str() {
            "mobile.errors.qrInvalid" => Closed::Expired,
            "mobile.errors.qrCancelled" => Closed::CancelledOnComputer,
            _ => Closed::Failed,
        },
        _ => Closed::Failed,
    }
}

/// The secret in a scanned text, if that is exactly a code of the computer with `public_key`:
/// `DQR1.<secret>.<fingerprint>`, both in lower-case hex.
fn secret_of<'a>(scanned: &'a str, public_key: &[u8]) -> Option<&'a str> {
    let (secret, fingerprint) = scanned.strip_prefix(QR_PREFIX)?.strip_prefix('.')?.split_once('.')?;
    let is_hex = secret.len() == 2 * QR_SECRET_BYTES && secret.bytes().all(|byte| matches!(byte, b'0'..=b'9' | b'a'..=b'f'));
    (is_hex && fingerprint == key_fingerprint(public_key)).then_some(secret)
}

#[cfg(test)]
mod tests {
    use super::*;

    /// MC-8, AC-64: only the whole code of the asked computer has a secret to send.
    #[test]
    fn only_a_code_of_the_asked_computer_is_used() {
        let (asked, other) = ([1u8; 32], [2u8; 32]);
        let secret = "0123456789abcdef0123456789abcdef";
        let (fingerprint, foreign) = (key_fingerprint(&asked), key_fingerprint(&other));
        assert_eq!(secret_of(&format!("DQR1.{secret}.{fingerprint}"), &asked), Some(secret));
        for text in [
            String::new(),
            "https://example.com".into(),
            format!("DQR1.{secret}.{foreign}"),
            format!("DQR2.{secret}.{fingerprint}"),
            format!("DQR1{secret}.{fingerprint}"),
            format!("DQR1.{secret}"),
            format!("DQR1.{secret}."),
            format!("DQR1..{fingerprint}"),
            format!("DQR1.{}.{fingerprint}", &secret[1..]),
            format!("DQR1.{secret}0.{fingerprint}"),
            format!("DQR1.{}.{fingerprint}", secret.to_uppercase()),
            format!("DQR1.{}.{fingerprint}", secret.replace('0', "x")),
            format!("DQR1.{secret}.{}", fingerprint.to_uppercase()),
            format!("DQR1.{secret}.{fingerprint}.more"),
            format!("DQR1.{secret}.{fingerprint} "),
        ] {
            assert_eq!(secret_of(&text, &asked), None, "{text}");
        }
    }
}
