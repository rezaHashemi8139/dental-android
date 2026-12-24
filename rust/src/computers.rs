//! The computers on the clinic network: which addresses may be opened (MC-12), and what each one
//! answers. A computer counts only after the whole handshake (MC-6).

use std::net::{SocketAddr, SocketAddrV4, TcpStream};
use std::sync::mpsc::channel;
use std::thread;
use std::time::{Duration, Instant};

use phone_protocol::certificate::expires_at;
use phone_protocol::channel::phone::{self, Answer};
use phone_protocol::channel::{Receiver, Sender, BRIDGE_VERSION};
use phone_protocol::pairing::key_fingerprint;
use phone_protocol::proto::PeerCertificate;
use phone_protocol::to_phone::Welcome;
use serde::Serialize;

use crate::clock;

const MAX_COMPUTERS: usize = 32;
/// Handshakes at the same time, at most.
const AT_ONCE: usize = 4;
const CONNECT_TIMEOUT: Duration = Duration::from_secs(3);
const HANDSHAKE_TIME: Duration = Duration::from_secs(5);

/// The usable addresses of `found` ("192.168.1.5:47616"), once each: only IPv4 of a private or
/// link-local network, which is all the desktop listens on. Anything else is dropped, also when it
/// comes from Dart.
pub fn usable(found: &[String]) -> Vec<SocketAddr> {
    let mut addresses: Vec<SocketAddr> = Vec::new();
    for address in found.iter().filter_map(|text| text.parse::<SocketAddrV4>().ok()) {
        let local = address.ip().is_private() || address.ip().is_link_local();
        if local && address.port() != 0 && !addresses.contains(&address.into()) {
            addresses.push(address.into());
        }
    }
    addresses.truncate(MAX_COMPUTERS);
    addresses
}

/// Which side has the older app (FR-7 b).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub enum OtherVersion {
    ComputerOlder,
    PhoneOlder,
    /// Both kinds were found.
    Unclear,
}

/// A verified computer with a colleague logged in and unlocked, on an open link.
pub struct Computer {
    pub address: SocketAddr,
    pub certificate: PeerCertificate,
    pub sender: Sender,
    pub receiver: Receiver,
    pub welcome: Welcome,
}

impl Computer {
    /// Whether the password typed for `typed` may be sent here (MC-5): the certificate is unexpired
    /// and names exactly this account. Usernames are ASCII, so nothing that only looks alike matches.
    pub fn may_get_password_of(&self, typed: &str, now: i64) -> bool {
        may_get_password_of(&self.certificate, typed, now)
    }

    pub fn issued_at(&self) -> i64 {
        self.certificate.issued_at.as_ref().map_or(0, |time| time.seconds)
    }
}

fn may_get_password_of(certificate: &PeerCertificate, typed: &str, now: i64) -> bool {
    let signed = &certificate.username;
    expires_at(certificate) > now && !signed.is_empty() && signed.is_ascii() && typed.trim().eq_ignore_ascii_case(signed)
}

/// What the network answered.
#[derive(Default)]
pub struct Found {
    pub computers: Vec<Computer>,
    pub no_account: bool,
    pub other_version: Option<OtherVersion>,
}

/// Asks every computer. One that does not answer, or cannot prove its key, is left out.
pub fn ask_all(addresses: &[SocketAddr], server_key: &[u8; 32]) -> Found {
    let mut found = Found::default();
    for group in addresses.chunks(AT_ONCE) {
        let answers: Vec<(SocketAddr, Option<Answer>)> = thread::scope(|scope| {
            let asked: Vec<_> = group.iter().map(|address| (*address, scope.spawn(|| ask(address, server_key)))).collect();
            asked.into_iter().map(|(address, answer)| (address, answer.join().ok().flatten())).collect()
        });
        for (address, answer) in answers.into_iter().filter_map(|(address, answer)| Some((address, answer?))) {
            match answer {
                Answer::Open { certificate, sender, receiver, welcome } => {
                    found.computers.push(Computer { address, certificate, sender, receiver, welcome });
                }
                Answer::NoAccount => found.no_account = true,
                Answer::OtherVersion(version) => {
                    let side = if version < BRIDGE_VERSION { OtherVersion::ComputerOlder } else { OtherVersion::PhoneOlder };
                    found.other_version = Some(match found.other_version {
                        Some(earlier) if earlier != side => OtherVersion::Unclear,
                        _ => side,
                    });
                }
            }
        }
    }
    found
}

/// The computer whose certificate key has `fingerprint`, on a new link (MC-3). It does not wait for the others.
pub fn find(addresses: &[SocketAddr], server_key: &[u8; 32], fingerprint: &str) -> Option<Computer> {
    match reach(addresses, server_key, fingerprint) {
        Reached::Open(computer) => Some(*computer),
        Reached::Other | Reached::Nobody => None,
    }
}

/// What became of the computer a phone knows by its key.
pub enum Reached {
    Open(Box<Computer>),
    /// The first address answers, but its account there is closed, or it is another computer or version by now.
    Other,
    Nobody,
}

/// Looks for the computer whose certificate key has `fingerprint`; the first address is where it was last.
pub fn reach(addresses: &[SocketAddr], server_key: &[u8; 32], fingerprint: &str) -> Reached {
    let mut reached = Reached::Nobody;
    for group in addresses.chunks(AT_ONCE) {
        let (tell, answers) = channel();
        for &address in group {
            let (tell, server_key) = (tell.clone(), *server_key);
            thread::spawn(move || ask(&address, &server_key).map(|answer| tell.send((address, answer))));
        }
        drop(tell);
        for (address, answer) in answers {
            match answer {
                Answer::Open { certificate, sender, receiver, welcome } if key_fingerprint(&certificate.public_key) == fingerprint => {
                    return Reached::Open(Box::new(Computer { address, certificate, sender, receiver, welcome }));
                }
                _ if address == addresses[0] => reached = Reached::Other,
                _ => {}
            }
        }
    }
    reached
}

fn ask(address: &SocketAddr, server_key: &[u8; 32]) -> Option<Answer> {
    let stream = TcpStream::connect_timeout(address, CONNECT_TIMEOUT).ok()?;
    phone::connect(stream, server_key, clock::unix_now(), BRIDGE_VERSION, Instant::now() + HANDSHAKE_TIME).ok()
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::test_computer::certificate;

    #[test]
    fn only_addresses_of_the_local_network_are_opened() {
        let found = [
            "192.168.1.5:47616", "192.168.1.5:47616", "10.0.2.2:47616", "172.16.0.9:1", "169.254.3.4:50", // usable, one twice
            "8.8.8.8:443", "127.0.0.1:47616", "0.0.0.0:47616", "172.32.0.1:47616", "224.0.0.251:5353", "255.255.255.255:9",
            "192.168.1.6:0", "192.168.1.7", "computer.local:47616", "[fe80::1]:47616", "[::ffff:8.8.8.8]:443", "",
        ];
        let usable: Vec<String> = usable(&found.map(str::to_owned)).iter().map(SocketAddr::to_string).collect();
        assert_eq!(usable, ["192.168.1.5:47616", "10.0.2.2:47616", "172.16.0.9:1", "169.254.3.4:50"]);
    }

    /// MC-5: the password goes only where the server signed exactly this account, and only before it expires.
    #[test]
    fn the_password_goes_only_to_the_signed_username() {
        let may = |signed: &str, typed: &str, now| may_get_password_of(&certificate(signed, 2000), typed, now);
        assert!(may("n.tavakoli", "n.tavakoli", 1999) && may("n.tavakoli", " N.Tavakoli ", 1999));
        assert!(!may("n.tavakoli", "n.tavakoli", 2000), "expired");
        for (signed, typed) in [("", ""), ("", " "), ("n.tavakoli", ""), ("n.tavakoli", "n.tavakol"), ("n.tavakoli", "n.tavakoli2")] {
            assert!(!may(signed, typed, 0), "{signed:?} {typed:?}");
        }
        // A Cyrillic letter, and the Kelvin sign, which lowercases to an ASCII k.
        assert!(!may("n.tav\u{430}koli", "n.tavakoli", 0) && !may("n.tav\u{430}koli", "n.tav\u{430}koli", 0));
        assert!(!may("n.tavakoli", "n.tava\u{212a}oli", 0));
    }
}
