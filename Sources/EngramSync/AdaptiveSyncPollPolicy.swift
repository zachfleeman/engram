import Foundation

/// Transport category used by `AdaptiveSyncPollPolicy` to tune polling cadence.
public enum AdaptiveSyncTransportKind: Sendable, Equatable {
    case icloud
    case webdav
    case linkedFolder
    case folderSync
    case none
}

/// Pure, deterministic adaptive polling scheduler for desktop clients (such as Linux)
/// where Apple's CloudKit Web Services push token endpoint (`/device/1/.../tokens/create`)
/// is deprecated server-side.
///
/// Stays snappy while the user is actively interacting or remote edits are arriving, then
/// progressively relaxes during idle/unfocused periods to cut background HTTP churn.
public struct AdaptiveSyncPollPolicy: Sendable, Equatable {
    public init() {}

    /// Computes the next poll interval in milliseconds.
    /// - Parameters:
    ///   - mode: Active sync transport.
    ///   - isFocused: Whether the application window is currently active/focused.
    ///   - secondsSinceActivity: Seconds since the last local interaction or remote change.
    ///   - consecutiveErrors: Number of consecutive failed sync attempts (drives exponential backoff).
    public func nextIntervalMs(
        mode: AdaptiveSyncTransportKind,
        isFocused: Bool,
        secondsSinceActivity: TimeInterval,
        consecutiveErrors: Int
    ) -> UInt32 {
        if consecutiveErrors > 0 {
            let shift = min(consecutiveErrors - 1, 3)
            let backoffSec = min(120, 15 * (1 << shift))
            return UInt32(backoffSec * 1_000)
        }

        let idle = max(0, secondsSinceActivity)
        switch mode {
        case .icloud:
            if isFocused {
                if idle < 60 { return 5_000 }       // Active editing / recent remote edit: 5s
                if idle < 300 { return 15_000 }     // Focused warm idle (1–5 min): 15s
                return 45_000                       // Focused deep idle (>5 min): 45s
            } else {
                if idle < 120 { return 15_000 }     // Recently unfocused (<2 min): 15s
                if idle < 600 { return 45_000 }     // Background warm (2–10 min): 45s
                return 120_000                      // Deep background (>10 min): 2 min
            }
        case .webdav, .linkedFolder, .folderSync:
            if isFocused {
                return idle < 300 ? 15_000 : 45_000
            } else {
                return idle < 600 ? 60_000 : 120_000
            }
        case .none:
            return 60_000
        }
    }
}
