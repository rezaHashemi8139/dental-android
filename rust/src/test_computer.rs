//! A clinic's computer for the tests: the shared crate's own side of the handshake, on loopback, with
//! invented keys and people.

use std::net::{TcpListener, TcpStream};
use std::thread;
use std::time::{Duration, Instant};

use ed25519_dalek::{Signer as _, SigningKey};
use phone_protocol::channel::phone::{connect, Answer};
use phone_protocol::channel::{accept, ComputerIdentity, Receiver, Sender, BRIDGE_VERSION, HANDSHAKE_TIMEOUT};
use phone_protocol::crypto::{self, KeyPair};
use phone_protocol::proto::{PeerCertificate, SignedPeerCertificate};
use prost::Message as _;
use serde_json::Value;

use crate::computers::Computer;

const SECRET: [u8; 32] = [5; 32];

/// The computer's end of a link.
pub struct Desk {
    sender: Sender,
    receiver: Receiver,
}

impl Desk {
    pub fn send(&mut self, frame: &Value) {
        self.sender.send(frame).unwrap();
    }

    /// The phone's next frame.
    pub fn receive(&mut self) -> Value {
        self.receiver.receive(Duration::from_secs(5)).unwrap()
    }

    pub fn drop_link(&self) {
        self.sender.shutdown();
    }
}

struct Identity(SignedPeerCertificate);

impl ComputerIdentity for Identity {
    fn signed(&self) -> &SignedPeerCertificate {
        &self.0
    }

    fn key_pair(&self) -> crypto::Result<KeyPair> {
        Ok(KeyPair::from_secret(SECRET))
    }
}

/// The certificate of a colleague, until `expires` (unix seconds).
pub fn certificate(username: &str, expires: i64) -> PeerCertificate {
    PeerCertificate {
        clinic_id: vec![7; 16],
        installation_id: vec![1; 16],
        user_id: vec![10; 16],
        full_name: "Test User".into(),
        username: username.into(),
        public_key: KeyPair::from_secret(SECRET).public.to_vec(),
        issued_at: None,
        expires_at: Some(prost_types::Timestamp { seconds: expires, nanos: 0 }),
    }
}

/// An open link: the computer as the phone sees it, and its own side.
pub fn link() -> (Computer, Desk) {
    let server = SigningKey::from_bytes(&[42; 32]);
    let certificate = certificate("user10", 2000).encode_to_vec();
    let signature = server.sign(&[b"dental/peer-certificate/v1".as_slice(), &certificate].concat()).to_bytes().to_vec();
    let me = Identity(SignedPeerCertificate { certificate, signature });

    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let address = listener.local_addr().unwrap();
    let phone = TcpStream::connect(address).unwrap();
    let computer = thread::spawn(move || {
        let (stream, _) = listener.accept().unwrap();
        let (mut sender, receiver) = accept(stream, Some(&me), Instant::now() + HANDSHAKE_TIMEOUT).unwrap();
        let welcome = serde_json::json!({ "type": "welcome", "computer": "DESKTOP-TEST", "mobileAllowed": true, "acceptsMedia": false });
        sender.send(&welcome).unwrap();
        Desk { sender, receiver }
    });
    let answer = connect(phone, &server.verifying_key().to_bytes(), 1000, BRIDGE_VERSION, Instant::now() + HANDSHAKE_TIMEOUT);
    let Ok(Answer::Open { certificate, sender, receiver, welcome }) = answer else { panic!("no link") };
    (Computer { address, certificate, sender, receiver, welcome }, computer.join().unwrap())
}
