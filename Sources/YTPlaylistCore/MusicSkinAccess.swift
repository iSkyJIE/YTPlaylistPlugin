import Foundation

// MARK: - Pro skin trial access (Yingxia `MusicSkinAccess`,
// `MusicPlayerSkins.swift:60`, adapted)
//
// Yingxia's glass and studio skins are Pro-only, with 3 free tries
// each. This plugin has no Pro membership system, so the trial is
// local only: the counts live in
// `PluginSettings.skinFreeTriesUsed`, keyed by `PlayerStyle`
// raw value, one counter per Pro style. Every function here is pure
// — no UserDefaults, no I/O — so the rules stay unit-testable and
// the plugin layer owns persistence.
//
// Rules (Yingxia §6):
//   - `standard` and `turntable` are free, always.
//   - `glass` and `studio` are Pro, 3 free tries each.
//   - One try is spent per Now Playing open, not per switch inside
//     the same open (the plugin layer must only call `recordUse`
//     once per open).
//   - When the tries run out, the style falls back to standard and
//     the choice is reset to standard (plugin layer's job, with the
//     refusal toast).

public enum MusicSkinAccess {
    /// Free tries per Pro style.
    public static let freeTries = 3

    /// Whether the style is a Pro style (`glass`, `studio`).
    /// `standard` and `turntable` are free.
    public static func isProStyle(_ style: PlayerStyle) -> Bool {
        switch style {
        case .glass, .studio: return true
        case .standard, .turntable: return false
        }
    }

    /// Free tries left for a style. Pro styles: `max(0, 3 - used)`.
    /// Free styles: `Int.max` (unlimited — never a reason to refuse).
    public static func triesRemaining(for style: PlayerStyle, used: [String: Int]) -> Int {
        guard isProStyle(style) else { return Int.max }
        return max(0, freeTries - (used[style.rawValue] ?? 0))
    }

    /// Spend one free try for a style, returning the updated counts,
    /// or nil when there is nothing left to spend (the caller then
    /// falls back to standard and shows the refusal toast).
    /// Free styles return the counts unchanged (never counted).
    public static func recordUse(for style: PlayerStyle, used: [String: Int]) -> [String: Int]? {
        guard isProStyle(style) else { return used }
        guard triesRemaining(for: style, used: used) > 0 else { return nil }
        var next = used
        next[style.rawValue, default: 0] += 1
        return next
    }
}
