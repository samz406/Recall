import Foundation

public enum PersonaPersonalization {
    /// Background 14-dimension persona inference is retired in favor of structured `ResponseStylePreferences`
    /// and explicit user-confirmed personal background claims.
    public static func selectedTraits(in state: RecallState, now: Date = .now) -> [PersonaTraitState] {
        []
    }

    public static func text(in state: RecallState, now: Date = .now) -> String {
        ""
    }
}
