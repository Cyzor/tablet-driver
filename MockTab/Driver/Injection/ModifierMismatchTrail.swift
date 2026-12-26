// MockTab — native macOS driver for supported drawing tablets
// SPDX-FileCopyrightText: 2026 MockTab contributors
// SPDX-License-Identifier: GPL-3.0-or-later

/// Decides what the log says about a stuck modifier: once for each time the
/// cached keyboard modifiers and the system's disagree, then once for the key
/// change that follows. Times are nanoseconds on the kernel's clock.
struct ModifierMismatchTrail {
    /// The key change after a mismatch. A key pressed or released just before
    /// it was still on its way to the cache, which is harmless. A stuck one
    /// has no such change.
    struct NextKey: Equatable {
        /// When the key changed, from the mismatch. Negative is before it.
        let changedAfterMs: Double
        /// When MockTab heard of it, from the mismatch.
        let seenAfterMs: Double
    }

    private var isOpen = false
    /// The last mismatch logged, until a key changes. MockTab's next post
    /// makes the two states agree, so agreement doesn't clear it.
    private var loggedAt: UInt64?

    /// True when this check should be logged.
    mutating func shouldLog(agrees: Bool, now: UInt64) -> Bool {
        defer { isOpen = !agrees }
        guard !agrees, !isOpen else { return false }
        loggedAt = now
        return true
    }

    /// Takes a hardware key change. Non-nil for the first after a mismatch.
    mutating func keyChanged(at stamp: UInt64, now: UInt64) -> NextKey? {
        guard let logged = loggedAt else { return nil }
        loggedAt = nil
        func ms(_ t: UInt64) -> Double { (Double(t) - Double(logged)) / 1_000_000 }
        return NextKey(changedAfterMs: ms(stamp), seenAfterMs: ms(now))
    }
}
