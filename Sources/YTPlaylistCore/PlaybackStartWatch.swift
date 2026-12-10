// PlaybackStartWatch: the start watchdog's decision, as pure logic (1.0.86).
//
// Yingxia `MusicPlaybackSession.setItem` (App/MusicPlaybackSession.swift:911-916,
// baseline 36053c0) arms a 10-second `startWatch` after setting the item: if the
// player still has not sounded by then (`phase == .loading`, `player.rate > 0`)
// it fails the track ("no sound within 10 s"). Only real `.playing` cancels it
// (`statusChanged`, MusicPlaybackSession.swift:1414-1419). This struct is that
// decision without the player: the plugin layer arms it when an item is set and
// asks it, once, after the window, whether the start counts as stalled. Pure
// so Linux tests can pin the truth table; the Task.sleep and the player reads
// live in PlayerViewModel.
public struct PlaybackStartWatch: Sendable {
    /// Yingxia `startWindow` (MusicPlaybackSession.swift:174): 10 seconds.
    public static let defaultWindowSeconds: Double = 10
    /// Progress counts as "started" once the item clock moved this far from
    /// where it was armed (a resume seek jumps it far past this at once).
    public static let progressEpsilonSeconds: Double = 1

    public enum StartState: Equatable, Sendable {
        /// The player is rendering sound.
        case playing
        /// Waiting for data at the requested rate — the stalled state.
        case waiting
        /// Paused by the user (or the system): never a failure.
        case paused
    }

    public let windowSeconds: Double
    /// The item clock (seconds) when the watch was armed.
    public let armedItemTime: Double

    public init(windowSeconds: Double = defaultWindowSeconds, armedItemTime: Double = 0) {
        self.windowSeconds = windowSeconds
        self.armedItemTime = armedItemTime
    }

    /// True only when the whole window passed with the player still waiting
    /// and the item clock effectively unmoved: no sound within the window.
    /// Playing or paused never counts, however long the window ran; progress
    /// of 1 s or more counts as started even while still waiting.
    public func isStalled(state: StartState, itemTime: Double, elapsedSeconds: Double) -> Bool {
        guard elapsedSeconds >= windowSeconds else { return false }
        guard state == .waiting else { return false }
        return itemTime - armedItemTime < Self.progressEpsilonSeconds
    }
}
