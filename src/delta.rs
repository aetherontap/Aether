// witness/src/delta.rs
//
// Delta Stream — debounced state change detection with smart throttling.
//
// Three-layer gate:
//   1. XXH3 hash comparison — if the Markdown is identical, check heartbeat.
//   2. Cooldown timer (default 200ms) — even if the content changed, suppress
//      the emission if we sent a frame less than COOLDOWN ago.
//   3. Max-silence heartbeat (default 5s) — if no frame has been emitted for
//      MAX_SILENCE, force-emit the current state even if nothing changed.
//      This keeps downstream consumers (LLMs, UIs) aware that the connection
//      is alive and the UI state is stable.
//
// When the cooldown expires and the state is still different from the last
// emitted frame, the next poll cycle will emit it. Nothing is lost — the
// LLM always sees the latest state, just not every intermediate frame.

use std::sync::atomic::{AtomicU64, Ordering};
use std::time::{Duration, Instant};
use xxhash_rust::xxh3::xxh3_64;

/// Default cooldown between emissions.
const DEFAULT_COOLDOWN: Duration = Duration::from_millis(200);

/// Default max silence before a heartbeat is forced.
const DEFAULT_MAX_SILENCE: Duration = Duration::from_secs(5);

/// Three-layer debounce: hash dedup + cooldown timer + heartbeat.
///
/// Thread-safe via atomics + mutex. In practice only one thread calls
/// `should_emit()` (the witness loop), so contention is zero.
pub struct DeltaDetector {
    prev_hash: AtomicU64,
    last_emit: std::sync::Mutex<Instant>,
    cooldown: Duration,
    max_silence: Duration,
}

impl DeltaDetector {
    /// Create a detector with the default 200ms cooldown and 5s heartbeat.
    #[must_use]
    pub fn new() -> Self {
        Self::with_cooldown(DEFAULT_COOLDOWN)
    }

    /// Create a detector with a custom cooldown and the default 5s heartbeat.
    #[must_use]
    pub fn with_cooldown(cooldown: Duration) -> Self {
        Self::with_cooldown_and_silence(cooldown, DEFAULT_MAX_SILENCE)
    }

    /// Create a detector with custom cooldown and heartbeat interval.
    ///
    /// `max_silence` is the maximum time between emissions. If no state
    /// change has triggered an emission within this window, the next
    /// `should_emit` call will return `true` regardless of hash match.
    /// Set to `Duration::MAX` to disable heartbeats.
    #[must_use]
    pub fn with_cooldown_and_silence(cooldown: Duration, max_silence: Duration) -> Self {
        Self {
            prev_hash: AtomicU64::new(u64::MAX),
            // Start in the past so the first frame always emits.
            last_emit: std::sync::Mutex::new(Instant::now() - cooldown - Duration::from_millis(1)),
            cooldown,
            max_silence,
        }
    }

    /// Determine whether this frame should be emitted.
    ///
    /// Returns `true` when ANY of these conditions are met:
    ///   1. Content changed AND cooldown has elapsed (normal path).
    ///   2. No frame has been emitted for `max_silence` (heartbeat path).
    ///
    /// The heartbeat ensures downstream consumers always know the
    /// connection is alive, even during extended periods of UI stability.
    #[must_use]
    pub fn should_emit(&self, markdown: &str) -> bool {
        let hash = xxh3_64(markdown.as_bytes());
        let prev = self.prev_hash.load(Ordering::Relaxed);

        let mut last = self.last_emit.lock().unwrap_or_else(|e| e.into_inner());
        let elapsed = last.elapsed();

        // Layer 3: heartbeat — if we haven't emitted anything for max_silence,
        // force-emit even if the content is identical. This keeps the bus alive.
        if elapsed >= self.max_silence {
            self.prev_hash.store(hash, Ordering::Relaxed);
            *last = Instant::now();
            return true;
        }

        // Layer 1: identical content → suppress (unless heartbeat, handled above).
        if hash == prev {
            return false;
        }

        // Layer 2: cooldown timer.
        if elapsed < self.cooldown {
            return false;
        }

        // Both gates passed — commit this frame.
        self.prev_hash.store(hash, Ordering::Relaxed);
        *last = Instant::now();
        true
    }
}

impl Default for DeltaDetector {
    fn default() -> Self {
        Self::new()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn first_frame_always_emits() {
        let d = DeltaDetector::new();
        assert!(d.should_emit("# [App: Finder]"));
    }

    #[test]
    fn identical_frames_debounced() {
        let d = DeltaDetector::with_cooldown_and_silence(Duration::ZERO, Duration::MAX);
        let md = "# [App: Finder]\n- [AXButton: \"Open\"]";
        assert!(d.should_emit(md), "first call should emit");
        assert!(!d.should_emit(md), "second identical call should debounce");
    }

    #[test]
    fn changed_content_with_no_cooldown_emits() {
        let d = DeltaDetector::with_cooldown_and_silence(Duration::ZERO, Duration::MAX);
        assert!(d.should_emit("state A"));
        assert!(d.should_emit("state B"));
        assert!(d.should_emit("state C"));
    }

    #[test]
    fn cooldown_suppresses_rapid_changes() {
        let d = DeltaDetector::with_cooldown_and_silence(
            Duration::from_millis(500),
            Duration::MAX,
        );
        assert!(d.should_emit("frame 1"), "first frame emits");
        assert!(!d.should_emit("frame 2"), "rapid second frame suppressed by cooldown");
        assert!(!d.should_emit("frame 3"), "rapid third frame suppressed");
    }

    #[test]
    fn cooldown_expires_and_emits() {
        let d = DeltaDetector::with_cooldown_and_silence(
            Duration::from_millis(10),
            Duration::MAX,
        );
        assert!(d.should_emit("frame 1"));
        std::thread::sleep(Duration::from_millis(15));
        assert!(d.should_emit("frame 2"), "should emit after cooldown expires");
    }

    #[test]
    fn revert_to_previous_emits_after_cooldown() {
        let d = DeltaDetector::with_cooldown_and_silence(
            Duration::from_millis(10),
            Duration::MAX,
        );
        assert!(d.should_emit("A"));
        std::thread::sleep(Duration::from_millis(15));
        assert!(d.should_emit("B"));
        std::thread::sleep(Duration::from_millis(15));
        assert!(d.should_emit("A"), "reverting to A should count as a change");
    }

    #[test]
    fn heartbeat_emits_on_silence() {
        // Heartbeat of 20ms, no cooldown.
        let d = DeltaDetector::with_cooldown_and_silence(
            Duration::ZERO,
            Duration::from_millis(20),
        );
        let md = "# [App: Finder]\n- [AXButton: \"Open\"]";
        assert!(d.should_emit(md), "first frame emits");
        assert!(!d.should_emit(md), "identical frame debounced");
        // Wait for heartbeat to expire.
        std::thread::sleep(Duration::from_millis(25));
        assert!(d.should_emit(md), "heartbeat forces re-emit after max_silence");
    }

    #[test]
    fn heartbeat_resets_after_real_emission() {
        let d = DeltaDetector::with_cooldown_and_silence(
            Duration::ZERO,
            Duration::from_millis(50),
        );
        assert!(d.should_emit("A"));
        std::thread::sleep(Duration::from_millis(10));
        assert!(d.should_emit("B"), "different content emits");
        // The heartbeat clock resets after "B" was emitted.
        assert!(!d.should_emit("B"), "identical suppressed, heartbeat not expired yet");
    }

    #[test]
    fn disabled_heartbeat_never_forces() {
        let d = DeltaDetector::with_cooldown_and_silence(
            Duration::ZERO,
            Duration::MAX, // disabled
        );
        let md = "stable state";
        assert!(d.should_emit(md), "first emits");
        std::thread::sleep(Duration::from_millis(10));
        assert!(!d.should_emit(md), "identical suppressed, no heartbeat");
    }
}
