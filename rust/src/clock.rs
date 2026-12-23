//! Time since some fixed moment that also runs while the phone sleeps: `Instant` stands still then
//! on Android (MC-9).

use std::time::Duration;

pub type Clock = fn() -> Duration;

#[cfg(target_os = "android")]
pub fn boot_clock() -> Duration {
    let mut time = libc::timespec { tv_sec: 0, tv_nsec: 0 };
    // SAFETY: `time` is a valid timespec for the whole call, which writes nothing else.
    let read = unsafe { libc::clock_gettime(libc::CLOCK_BOOTTIME, &mut time) };
    assert_eq!(read, 0, "the boot clock is not readable");
    Duration::new(time.tv_sec as u64, time.tv_nsec as u32)
}

/// Computers, for the tests.
#[cfg(not(target_os = "android"))]
pub fn boot_clock() -> Duration {
    static START: std::sync::OnceLock<std::time::Instant> = std::sync::OnceLock::new();
    START.get_or_init(std::time::Instant::now).elapsed()
}

/// Unix seconds, for the certificate's expiry.
pub fn unix_now() -> i64 {
    std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map_or(0, |time| time.as_secs() as i64)
}
