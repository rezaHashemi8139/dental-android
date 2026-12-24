//! The phone's connection to the clinic's computers, behind `lib/bridge/bridge_client.dart`: finds the
//! computer with the colleague's account, logs in and carries the assistant's conversation. The
//! encrypted connection itself is the desktop's crate `phone-protocol`.
//!
//! Nothing here prints or stores names, texts, usernames or keys (RC-7).

pub mod api;
mod client;
mod clock;
mod computers;
#[cfg(test)]
mod end_to_end;
mod frb_generated;
mod qr;
mod server_key;
mod session;
#[cfg(test)]
mod test_computer;

#[cfg(all(feature = "typed-address", any(feature = "trial", feature = "personal", not(debug_assertions))))]
compile_error!("typed-address is for the emulator test only");
