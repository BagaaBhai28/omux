import Foundation

/// Desktop-only authority. Never persist grants or take an expiry from a phone.
struct TrustedInput {
    let id = UUID()
    let deadline: ContinuousClock.Instant
    let displayEnd: Date

    init?(minutes: Int, now: ContinuousClock.Instant = .now, wall: Date = .now) {
        guard [15, 60, 480].contains(minutes) else { return nil }
        let seconds = minutes * 60
        deadline = now.advanced(by: .seconds(seconds))
        displayEnd = wall.addingTimeInterval(Double(seconds))
    }

    func active(now: ContinuousClock.Instant = .now, wall: Date = .now) -> Bool {
        now < deadline && wall < displayEnd
    }
}
