//! The public half of the server's signing key, fixed when the app is built (MC-7). Which one:
//! - normal builds: `DENTAL_SIGNING_PUBLIC_KEY`, or the development key when debug assertions are on;
//! - the trial build (feature `trial`): `DENTAL_TRIAL_PUBLIC_KEY`, a key pair made for that trial only;
//! - the personal build (feature `personal`): the development key, always, and nothing from the environment (SEC-060).
//!
//! Anything else does not compile: a normal build with a trial key, a trial build with a key that is not
//! listed here, a release without a key, a release or trial build with the development key (SEC-024, T-4), or
//! a personal build with `trial`, `typed-address` or a key variable. android/app/build.gradle.kts reads `DEVELOPMENT`
//! here to check the packed library.

use base64::Engine as _;

/// The development server's public key, as in the desktop's `auth.rs`.
const DEVELOPMENT: &str = "Uiy7cmF7oPw2nz1EKN5Hyk1lKZyxniSRF6UBkGiOuAA=";

/// The trial servers' public keys: a trial build takes only one of these, and a normal build none.
const TRIAL_KEYS: &[&str] = &["N72j5NFNAyeScUyDkL51DSRPP6zCgK9LWuTGfTUR74U="];

const TRIAL: bool = cfg!(feature = "trial");
const STRICT: bool = TRIAL || !cfg!(debug_assertions);
const PERSONAL: bool = cfg!(feature = "personal");

const KEY: &str = match (TRIAL, option_env!("DENTAL_TRIAL_PUBLIC_KEY"), option_env!("DENTAL_SIGNING_PUBLIC_KEY")) {
    (true, Some(key), None) => key,
    (true, _, _) => panic!("a trial build needs DENTAL_TRIAL_PUBLIC_KEY, and no other key"),
    (false, Some(_), _) => panic!("only the trial build takes DENTAL_TRIAL_PUBLIC_KEY"),
    (false, None, Some(key)) => key,
    (false, None, None) if PERSONAL || !STRICT => DEVELOPMENT,
    (false, None, None) => panic!("a release build needs DENTAL_SIGNING_PUBLIC_KEY"),
};

const _: () = {
    assert!(PERSONAL || !STRICT || !same(KEY, DEVELOPMENT), "this build cannot use the development key");
    assert!(
        !PERSONAL || (!TRIAL && option_env!("DENTAL_TRIAL_PUBLIC_KEY").is_none() && option_env!("DENTAL_SIGNING_PUBLIC_KEY").is_none()),
        "the personal build has its own fixed key"
    );
    let mut listed = false;
    let mut index = 0;
    while index < TRIAL_KEYS.len() {
        listed |= same(KEY, TRIAL_KEYS[index]);
        index += 1;
    }
    assert!(!listed || TRIAL, "only the trial build may use a trial key");
    assert!(listed || !TRIAL, "a trial build needs a key of TRIAL_KEYS");
    // 32 bytes in base64.
    assert!(KEY.len() == 44, "the server's public key must be 32 bytes in base64");
};

const fn same(a: &str, b: &str) -> bool {
    let (a, b) = (a.as_bytes(), b.as_bytes());
    if a.len() != b.len() {
        return false;
    }
    let mut index = 0;
    while index < a.len() {
        if a[index] != b[index] {
            return false;
        }
        index += 1;
    }
    true
}

pub fn server_key() -> [u8; 32] {
    base64::engine::general_purpose::STANDARD
        .decode(KEY)
        .ok()
        .and_then(|key| key.try_into().ok())
        .expect("the server's public key must be 32 bytes in base64")
}
