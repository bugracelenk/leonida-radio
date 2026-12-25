import Foundation

/// Seconds that only go forward and go on while the Mac sleeps, so an age or a deadline is right after a wake.
public func monotonicSeconds() -> TimeInterval {
    TimeInterval(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)) / 1e9
}
