import SwiftUI
import UIKit

// MARK: - Downloads (1.0.9)
//
// The downloaded tracks, from the downloads store (model layer).
// Each row shows a cover placeholder, title, artist, size and
// date, with an export button. Swipe to delete. Tapping a row
// plays the local file through `player.playLocalFile`; the
// export button shares the file instead.
// playing it; the footer says so. Once the player adds
// `playLocalFile`, the tap should play and the export stays on
// the button.

struct MusicDownloadsView: View {
    @ObservedObject var downloadsStore: DownloadsStore
    /// Held for the local-play handoff: once the player adds
    /// `playLocalFile(url:track:)`, the row tap plays through it
    /// instead of exporting. Not used yet — see the file header.
    @ObservedObject var player: PlayerViewModel
    @State private var shareURL: URL?
    @State private var showShare = false

    init(downloadsStore: DownloadsStore, player: PlayerViewModel) {
        self.downloadsStore = downloadsStore
        self.player = player
    }

    private static let sizeFormatter: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter
    }()

    var body: some View {
        List {
            if downloadsStore.tracks.isEmpty {
                Section {
                    Text(L.string("downloads.empty"))
                        .foregroundStyle(.secondary)
                }
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            } else {
                Section {
                    ForEach(downloadsStore.tracks) { track in
                        HStack(spacing: 12) {
                            Image(systemName: "music.note")
                                .frame(width: 48, height: 48)
                                .background(Color.secondary.opacity(0.2))
                                .clipShape(RoundedRectangle(cornerRadius: 6))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(track.title)
                                    .font(.subheadline)
                                    .lineLimit(1)
                                Text(track.displayArtist ?? L.string("player.unknownArtist"))
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                Text("\(Self.sizeFormatter.string(fromByteCount: Int64(track.size))) · \(track.date.formatted(date: .abbreviated, time: .omitted))")
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            if let duration = track.duration {
                                Text(formatTrackDuration(duration))
                                    .font(.footnote.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            Button {
                                share(track)
                            } label: {
                                Image(systemName: "square.and.arrow.up")
                                    .frame(width: 36, height: 36)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(L.string("downloads.export"))
                        }
                        .contentShape(Rectangle())
                        .onTapGesture {
                            play(track)
                        }
                    }
                    .onDelete { offsets in
                        let doomed = offsets.map { downloadsStore.tracks[$0] }
                        for track in doomed {
                            try? downloadsStore.delete(track)
                        }
                        downloadsStore.refresh()
                    }
                } footer: {
                    Text(L.string("downloads.localPlayNote"))
                }
                // (1.0.39) Rows sit on the theme canvas: this
                // Section clears its rows and hides their
                // separators. Yingxia's downloads page is a
                // ScrollView + LazyVStack on the canvas
                // (`MusicDownloadsView`,
                // MusicDownloadsView.swift:20 `.screenBackdrop()`,
                // list at :54), rows with no separators.
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }
        }
        // The theme canvas (1.0.35, Yingxia `screenBackdrop`):
        // a plain List, so its rows stay transparent and the
        // canvas shows — the default grouped List drew opaque
        // section cards over it, and this page showed no theme
        // on device (Jack 2026-12-08 15:17 HST). The frame is
        // Yingxia's `screenBackdrop` itself, which sizes the
        // canvas to the whole page. (1.0.39) The 1.0.37 round
        // put `.listRowBackground(Color.clear)` on the List
        // itself; that never reaches the rows — the modifier
        // belongs on the row, here each Section — so on device
        // the rows still rendered as a white box with hairline
        // separators (Jack 2026-12-08 15:39 HST).
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { ThemeBackdrop(settings: player.themeSettings) }
        .navigationTitle(L.string("downloads.title"))
        .navigationBarTitleDisplayMode(.inline)
        .task {
            downloadsStore.refresh()
        }
        .sheet(isPresented: $showShare) {
            if let url = shareURL {
                ShareSheet(url: url)
            }
        }
    }

    /// Play a downloaded file through the player (the row tap);
    /// the export button stays on the share action.
    private func play(_ track: DownloadedTrack) {
        let playlistTrack = PlaylistTrack(
            videoId: track.id,
            title: track.title,
            artist: track.artist,
            durationSeconds: track.duration
        )
        player.playLocalFile(url: downloadsStore.fileURL(for: track), track: playlistTrack)
    }

    /// Export a downloaded file (the share button).
    private func share(_ track: DownloadedTrack) {
        shareURL = downloadsStore.fileURL(for: track)
        showShare = true
    }
}

// MARK: - Share sheet

/// UIActivityViewController over one file URL.
private struct ShareSheet: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
