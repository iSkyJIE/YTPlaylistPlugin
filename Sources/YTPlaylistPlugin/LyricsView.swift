import SwiftUI

// MARK: - Lyrics (Yingxia `MusicLyricsChoice` / `MusicNowPlayingPanels`)
//
// The Now Playing lyrics panel: timed lines that scroll with the
// song, the current line highlighted (and the current word, when
// the lyric carries word timings), tap a line to seek there. A
// track without lyrics shows no panel at all - never an error.
// The mirror editor lets the user paste or correct the lyric for
// the current track; a mirrored lyric always wins over the online
// one and is stored locally (see `LyricsMirrorStore`).

@MainActor
final class LyricsStore: ObservableObject {
    @Published private(set) var lyrics: Lyrics?
    @Published private(set) var isLoading = false

    private let loader: LyricsLoader
    private let mirror: LyricsMirrorStore
    private var loadedTrackKey: String?

    init(mirror: LyricsMirrorStore, session: URLSession = .shared) {
        self.mirror = mirror
        self.loader = LyricsLoader(mirror: mirror, session: session)
    }

    /// Load the lyric for a track (no-op when it is already the
    /// loaded one). Mirrored lyrics win over online ones; a track
    /// with no lyric anywhere ends with `lyrics == nil`.
    func load(for track: PlaylistTrack?) async {
        let key = track.map { LyricsMirrorStore.trackKey($0) }
        guard key != loadedTrackKey else { return }
        loadedTrackKey = key
        lyrics = nil
        guard let track else { return }
        isLoading = true
        defer { isLoading = false }
        lyrics = await loader.load(track: track)
    }

    /// Forget the loaded track (after a mirror save / delete, so
    /// the next load re-reads).
    func invalidate() {
        loadedTrackKey = nil
    }

    /// The line playing at `time`, for the highlight.
    func lineIndex(at time: Double) -> Int? {
        lyrics?.lineIndex(at: time)
    }

    /// The source label for the panel footer: the platform name
    /// for online lyrics, the localized mirror label for a
    /// user-pasted lyric.
    var sourceLabel: String {
        guard let lyrics else { return "" }
        if lyrics.isMirrored { return L.string("lyrics.mirrorSource") }
        return lyrics.sourceLabel
    }

    /// The raw mirrored LRC text for the editor, or the online
    /// lyric re-rendered as LRC text (so the user edits from what
    /// they see, not from an empty box).
    func editorText(for track: PlaylistTrack) async -> String {
        if let raw = await mirror.rawText(for: track) { return raw }
        guard let lyrics else { return "" }
        return lyrics.lines.map { line in
            "[\(formatLRCtime(line.time))] \(line.text)"
        }.joined(separator: "\n")
    }

    /// Save the editor text as this track's mirrored lyric (an
    /// empty text deletes the mirror) and reload.
    func saveMirror(_ text: String, for track: PlaylistTrack) async throws {
        try await mirror.save(text, for: track)
        invalidate()
        await load(for: track)
    }

    /// Delete the mirrored lyric (back to the online lyric).
    func removeMirror(for track: PlaylistTrack) async throws {
        try await mirror.remove(for: track)
        invalidate()
        await load(for: track)
    }

    private func formatLRCtime(_ seconds: Double) -> String {
        let total = Int(seconds)
        let minutes = total / 60
        let secs = total % 60
        let hundredths = Int((seconds - Double(total)) * 100)
        return String(format: "%02d:%02d.%02d", minutes, secs, hundredths)
    }
}

// MARK: - Lyrics panel

/// Scrolling lyric lines for Now Playing. The current line is
/// white and semibold; the rest are dimmed. Word-timed lines
/// highlight the current word. Tapping a line seeks there.
/// Auto-scrolls to the current line as the song plays.
struct LyricsPanelView: View {
    @ObservedObject var store: LyricsStore
    @ObservedObject var player: PlayerViewModel
    @State private var isShowingEditor = false

    var body: some View {
        VStack(spacing: 0) {
            if store.isLoading {
                ProgressView(L.string("lyrics.loading"))
                    .padding()
            } else if let lyrics = store.lyrics {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(spacing: 14) {
                            ForEach(Array(lyrics.lines.enumerated()), id: \.offset) { index, line in
                                lyricLine(line, index: index)
                                    .id(index)
                                    .onTapGesture {
                                        player.seek(to: line.time)
                                    }
                            }
                        }
                        .padding(.vertical, 24)
                        .padding(.horizontal, 8)
                    }
                    .onChange(of: player.currentTime) { _ in
                        if let index = store.lineIndex(at: player.currentTime) {
                            withAnimation(.easeOut(duration: 0.4)) {
                                proxy.scrollTo(index, anchor: .center)
                            }
                        }
                    }
                }
                HStack {
                    Text(store.sourceLabel)
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.5))
                    Spacer()
                    Button(L.string("lyrics.edit")) {
                        isShowingEditor = true
                    }
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.8))
                }
                .padding(.top, 8)
            } else {
                Text(L.string("lyrics.none"))
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.6))
                    .padding()
            }
        }
        .sheet(isPresented: $isShowingEditor) {
            if let track = player.currentTrack {
                LyricsEditorView(store: store, track: track)
            }
        }
    }

    /// One line: plain text, or word-by-word when the lyric
    /// carries word timings (the current word is bright, the
    /// rest dimmed).
    @ViewBuilder
    private func lyricLine(_ line: LyricLine, index: Int) -> some View {
        let isCurrent = store.lineIndex(at: player.currentTime) == index
        if line.words.isEmpty {
            Text(line.text)
                .font(isCurrent ? .title3.weight(.semibold) : .body)
                .foregroundStyle(isCurrent ? .white : .white.opacity(0.55))
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
        } else {
            // The current word is the last one whose start is at
            // or before now - earlier words go dim again.
            let currentWordIndex = line.words.lastIndex(where: { $0.time <= player.currentTime })
            HStack(spacing: 0) {
                ForEach(Array(line.words.enumerated()), id: \.offset) { wordIndex, word in
                    let isWordCurrent = isCurrent && currentWordIndex == wordIndex
                    Text(word.text)
                        .font(isWordCurrent ? .title3.weight(.semibold) : .body)
                        .foregroundStyle(isWordCurrent ? .white : .white.opacity(0.55))
                }
            }
            .frame(maxWidth: .infinity)
        }
    }
}

// MARK: - Mirror editor

/// Paste or correct the lyric for one track. Saving stores it as
/// the track's mirrored lyric (it wins over the online lyric);
/// "Restore online" deletes the mirror.
struct LyricsEditorView: View {
    @ObservedObject var store: LyricsStore
    let track: PlaylistTrack
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var isLoading = true
    @State private var messageKey: String?

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if isLoading {
                    ProgressView(L.string("lyrics.loading"))
                        .padding()
                } else {
                    TextEditor(text: $text)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .padding(4)
                }
                if let messageKey {
                    Text(L.string(messageKey))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal)
                }
            }
            .navigationTitle(L.string("lyrics.editorTitle"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L.string("lyrics.cancel")) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L.string("lyrics.save")) {
                        Task {
                            do {
                                try await store.saveMirror(text, for: track)
                                messageKey = "lyrics.saved"
                                dismiss()
                            } catch {
                                messageKey = "lyrics.saveFailed"
                            }
                        }
                    }
                    .disabled(isLoading)
                }
                ToolbarItem(placement: .bottomBar) {
                    Button(L.string("lyrics.restoreOnline")) {
                        Task {
                            do {
                                try await store.removeMirror(for: track)
                                messageKey = "lyrics.restored"
                                dismiss()
                            } catch {
                                messageKey = "lyrics.saveFailed"
                            }
                        }
                    }
                    .disabled(isLoading)
                }
            }
            .task {
                text = await store.editorText(for: track)
                isLoading = false
            }
        }
    }
}
