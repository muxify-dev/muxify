import Foundation
import MuxifyCore

/// Tells the double tap of a modifier from every other use of it: tap, then press again. The second press opens
/// the held Sidebar peek at once. A press that is long (a resting finger), has a key, another modifier or a click
/// in it is no tap. Events carry the time, so the machine has no timer.
struct PeekGesture {
    /// `tap` is the longest press that counts as a tap. `gap` is the longest wait between the release of the
    /// tap and the second press. Seconds.
    struct Limits: Equatable {
        var tap: TimeInterval
        var gap: TimeInterval
    }

    enum Event: Equatable {
        case modifiers(KeyTrigger.Modifiers)
        case keyDown(UInt16)
        case keyUp(UInt16)
        case mouseDown
        /// macOS used a key before the app saw it, such as ⌃→ for Spaces: the press had a key in it.
        case unseenKey
        case reset
    }

    enum Phase: Equatable {
        case idle
        /// The modifiers are down alone since `since`. A release within the tap limit is a tap.
        case firstPress(KeyTrigger.Modifiers, since: TimeInterval)
        /// A tap went up. The same modifiers pressed again up to `until` make the double tap.
        case afterTap(KeyTrigger.Modifiers, until: TimeInterval)
        /// The double tap is complete and the second press is still down.
        case secondPress(KeyTrigger.Modifiers)
        /// Something else happened: nothing counts until every key and modifier is up.
        case spoiled
    }

    private(set) var phase: Phase = .idle
    private var modifiers: KeyTrigger.Modifiers = []
    private var pressedKeys: Set<UInt16> = []
    /// Nil turns the double tap off.
    private var limits: Limits?

    mutating func configure(_ limits: Limits?) {
        guard self.limits != limits else { return }
        self.limits = limits
        phase = modifiers.isEmpty && pressedKeys.isEmpty ? .idle : .spoiled
    }

    /// The modifiers of the double tap that this event completed, if it did.
    mutating func receive(_ event: Event, at time: TimeInterval) -> KeyTrigger.Modifiers? {
        switch event {
        case .keyDown(let key):
            pressedKeys.insert(key)
            if case .secondPress = phase { return nil }
            phase = .spoiled
        case .keyUp(let key):
            pressedKeys.remove(key)
            settle()
        case .mouseDown:
            if case .secondPress = phase { return nil }
            phase = modifiers.isEmpty && pressedKeys.isEmpty ? .idle : .spoiled
        case .unseenKey:
            if case .firstPress = phase { phase = .spoiled }
        case .reset:
            pressedKeys.removeAll()
            phase = modifiers.isEmpty ? .idle : .spoiled
        case .modifiers(let now):
            guard now != modifiers else { return nil }
            modifiers = now
            return press(now, at: time)
        }
        return nil
    }

    private mutating func press(_ now: KeyTrigger.Modifiers, at time: TimeInterval) -> KeyTrigger.Modifiers? {
        switch phase {
        case .firstPress(let held, let since):
            guard now.isEmpty else { phase = .spoiled; return nil }
            if pressedKeys.isEmpty, let limits, time - since <= limits.tap {
                phase = .afterTap(held, until: time + limits.gap)
            } else {
                phase = .idle
            }
        case .afterTap(let tapped, let until):
            if now == tapped, time <= until { phase = .secondPress(now); return now }
            phase = begin(now, at: time)
        case .idle:
            phase = begin(now, at: time)
        case .secondPress:
            phase = now.isEmpty ? (pressedKeys.isEmpty ? .idle : .spoiled) : .spoiled
        case .spoiled:
            settle()
        }
        return nil
    }

    private func begin(_ now: KeyTrigger.Modifiers, at time: TimeInterval) -> Phase {
        guard !now.isEmpty, pressedKeys.isEmpty else { return now.isEmpty && pressedKeys.isEmpty ? .idle : .spoiled }
        return .firstPress(now, since: time)
    }

    private mutating func settle() {
        if phase == .spoiled, modifiers.isEmpty, pressedKeys.isEmpty { phase = .idle }
    }
}
