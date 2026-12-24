//! Finding the colleague's computer and logging in with the password (FR-2..FR-9).

use std::net::SocketAddr;
use std::time::Duration;

use phone_protocol::channel::{FromPhone, Password};
use phone_protocol::pairing::key_fingerprint;
use phone_protocol::to_phone::{Connected, ToPhone};
use serde::Serialize;

use crate::clock;
use crate::computers::{ask_all, Computer, Found, OtherVersion};
use crate::session::History;

/// The computer checks one password at a time and holds back wrong answers for a second each.
const LOGIN_TIME: Duration = Duration::from_secs(30);

/// `DiscoveryStatus` of `bridge_client.dart`.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub enum Status {
    NoComputer,
    NoAccount,
    OtherVersion,
    Found,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Discovery {
    pub status: Status,
    pub other_version: Option<OtherVersion>,
    pub computers: Vec<Listed>,
}

/// A computer whose colleague may use the phone. Its names come from the certificate, except the
/// computer's own name (MC-7).
#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Listed {
    pub id: String,
    pub full_name: String,
    pub hostname: String,
}

impl Found {
    fn status(&self) -> Status {
        match self {
            Found { computers, .. } if !computers.is_empty() => Status::Found,
            Found { other_version: Some(_), .. } => Status::OtherVersion,
            Found { no_account: true, .. } => Status::NoAccount,
            _ => Status::NoComputer,
        }
    }
}

pub fn search(addresses: &[SocketAddr], server_key: &[u8; 32]) -> Discovery {
    let found = ask_all(addresses, server_key);
    let status = found.status();
    Discovery {
        status,
        other_version: found.other_version.filter(|_| status == Status::OtherVersion),
        computers: found
            .computers
            .into_iter()
            .filter(|computer| computer.welcome.mobile_allowed)
            .map(|computer| Listed {
                id: key_fingerprint(&computer.certificate.public_key),
                full_name: computer.certificate.full_name,
                hostname: computer.welcome.computer,
            })
            .collect(),
    }
}

/// `RefusalReason` of `bridge_client.dart`.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub enum Reason {
    NoComputer,
    NoAccount,
    NotOpen,
    WrongPassword,
    Locked,
    RoleNotAllowed,
    NoSignedUsername,
    OtherVersion,
    Failed,
}

#[derive(Debug, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Refusal {
    pub reason: Reason,
    pub lock_minutes: u64,
    pub other_version: Option<OtherVersion>,
}

impl From<Reason> for Refusal {
    fn from(reason: Reason) -> Self {
        Self { reason, lock_minutes: 0, other_version: None }
    }
}

/// A logged-in link and what the assistant screen starts with.
pub struct LoggedIn {
    pub computer: Computer,
    pub offline: bool,
    pub can_create_patients: bool,
    pub conversation: Option<String>,
    pub history: History,
}

impl LoggedIn {
    pub fn new(mut computer: Computer, connected: Connected) -> Self {
        computer.receiver.connected();
        let Connected { offline, can_create_patients, conversation, .. } = connected;
        let (conversation, history) = conversation.map_or((None, Vec::new()), |c| (Some(c.id), c.messages));
        Self { computer, offline, can_create_patients, conversation, history }
    }
}

/// Method a: the password goes only to the computer whose certificate names this account; with two,
/// to the one that logged in last (FR-5).
pub fn login(addresses: &[SocketAddr], server_key: &[u8; 32], username: &str, password: Password) -> Result<LoggedIn, Refusal> {
    let mut found = ask_all(addresses, server_key);
    let status = found.status();
    let now = clock::unix_now();
    let chosen = (0..found.computers.len())
        .filter(|&index| found.computers[index].may_get_password_of(username, now))
        .max_by_key(|&index| found.computers[index].issued_at());
    let Some(chosen) = chosen else {
        let reason = match status {
            Status::NoComputer => Reason::NoComputer,
            Status::NoAccount => Reason::NoAccount,
            Status::OtherVersion => Reason::OtherVersion,
            Status::Found if found.computers.iter().any(|computer| computer.certificate.username.is_empty()) => Reason::NoSignedUsername,
            Status::Found => Reason::NotOpen,
        };
        let other_version = found.other_version.filter(|_| matches!(reason, Reason::OtherVersion | Reason::NotOpen));
        return Err(Refusal { reason, lock_minutes: 0, other_version });
    };
    let mut computer = found.computers.swap_remove(chosen);
    // The other links close here, before the password is sent.
    drop(found);

    // Exactly the username the server signed.
    let login = FromPhone::Login { username: computer.certificate.username.clone(), password };
    computer.sender.send(&login).map_err(|_| Reason::Failed)?;
    drop(login);
    match computer.receiver.receive::<ToPhone>(LOGIN_TIME) {
        Ok(ToPhone::Connected(connected)) => Ok(LoggedIn::new(computer, connected)),
        Ok(ToPhone::Refused { message }) => {
            let minutes = message.params.get("minutes").and_then(|minutes| minutes.as_u64()).unwrap_or(1);
            Err(match message.key.as_str() {
                "mobile.errors.notOpen" => Reason::NotOpen.into(),
                "mobile.errors.wrongPassword" => Reason::WrongPassword.into(),
                "mobile.errors.roleNotAllowed" => Reason::RoleNotAllowed.into(),
                "mobile.errors.tooManyAttempts" => Refusal { reason: Reason::Locked, lock_minutes: minutes, other_version: None },
                _ => Reason::Failed.into(),
            })
        }
        _ => Err(Reason::Failed.into()),
    }
}
