import SwiftUI
import UniformTypeIdentifiers

// MARK: - LX sources section (Yingxia `MusicLXSourcesSection`, adapted)
//
// Lives inside the settings page: one row per imported LX source
// script (toggle + name + version/platforms + delete), a
// long-press menu (move to top / update from origin / delete),
// and three ways to add a source — paste a URL, paste the script
// text, or pick a `.js` file.
//
// Scripts are third-party code: the footer says so, and only
// scripts the user explicitly adds here ever run (see
// `JSCSourceRuntime`). Nothing here ships with a source — the
// plugin starts with zero, like Yingxia.

struct LXSourcesSection: View {
    @ObservedObject var store: LXSourceLibraryStore
    @State private var urlText = ""
    @State private var isShowingPaste = false
    @State private var pasteText = ""
    @State private var isShowingFileImporter = false
    @State private var isBusy = false
    @State private var statusMessage: String?
    /// Whether the status message is a failure (Yingxia shows
    /// it amber, `MusicPlayerViews.swift:966-968`).
    @State private var statusFailed = false

    var body: some View {
        Section {
            ForEach(store.sources) { source in
                sourceRow(source)
            }
            .onDelete { offsets in
                Task {
                    for index in offsets {
                        await store.remove(store.sources[index])
                    }
                }
            }
            // Yingxia `MusicLXSourcesSection` (`MusicPlayerViews.swift:959-968`): the address
            // field, the file button and the status message live in the same section as the
            // list, not in a section of their own.
            HStack {
                TextField(L.string("lx.addURLPlaceholder"), text: $urlText)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .onSubmit {
                        Task { await addFromURL() }
                    }
                if isBusy {
                    ProgressView().controlSize(.small)
                } else {
                    Button(L.string("lx.add")) {
                        Task { await addFromURL() }
                    }
                    .disabled(urlText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            Button(L.string("lx.addFromPaste")) {
                pasteText = ""
                isShowingPaste = true
            }
            .disabled(isBusy)
            Button(L.string("lx.addFromFile109")) {
                isShowingFileImporter = true
            }
            .disabled(isBusy)
            if let statusMessage {
                Text(statusMessage)
                    .font(.caption)
                    // Yingxia `Brand.amber`: the standard amber
                    // (1.0/0.76/0.30, `ThemeRegions.standardDecor[3]`)
                    // for a failed message.
                    .foregroundStyle(statusFailed ? Color(red: 1.0, green: 0.76, blue: 0.30) : .secondary)
            }
        } header: {
            Text(L.string("lx.title109"))
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                Text(L.string("lx.footer109"))
                if store.sources.count > 1 {
                    Text(L.string("lx.footerOrder109"))
                }
            }
        }
        .sheet(isPresented: $isShowingPaste) {
            pasteSheet
        }
        .fileImporter(
            isPresented: $isShowingFileImporter,
            allowedContentTypes: [.javaScript, .plainText, .data],
            allowsMultipleSelection: false
        ) { result in
            Task { await addFromFile(result) }
        }
    }

    // MARK: Rows

    private func sourceRow(_ source: LXSource) -> some View {
        // Yingxia `MusicLXSourcesSection` (`MusicPlayerViews.swift:933-945`): the trash sits
        // inside the switch's label, after the switch, so the switches line up with the
        // channels'; name unstyled, detail `.caption` secondary. No author line — Yingxia's
        // detail is version + platforms only.
        Toggle(isOn: Binding(
            get: { source.enabled },
            set: { enabled in Task { await store.setEnabled(source, enabled: enabled) } }
        )) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(source.info.name)
                    Text(sourceDetail(source))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                Button(role: .destructive) {
                    Task { await store.remove(source) }
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(L.string("lx.delete"))
            }
        }
        // Yingxia `settingsSwitch`: switches are iOS's own green.
        .tint(.green)
        .contextMenu {
            // "Move to Top" only when this is not already the
            // first source (Yingxia `MusicPlayerViews.swift:949-951`).
            if store.sources.first?.id != source.id {
                Button {
                    Task { await store.moveToTop(source) }
                } label: {
                    Label(L.string("lx.moveToTop"), systemImage: "pin")
                }
            }
            if source.origin != nil {
                Button {
                    Task { await update(source) }
                } label: {
                    Label(L.string("lx.update"), systemImage: "arrow.clockwise")
                }
            }
            Button(role: .destructive) {
                Task { await store.remove(source) }
            } label: {
                Label(L.string("lx.delete"), systemImage: "trash")
            }
        }
    }

    /// "1.2.3 · QQ音乐, 咪咕音乐, 酷我音乐" (Yingxia
    /// `MusicLXSourcesModel.detail`, `MusicPlayerViews.swift:872-874`): version plus the
    /// platforms, each part dropped when empty. No "not loaded" — Yingxia has none.
    private func sourceDetail(_ source: LXSource) -> String {
        var parts: [String] = []
        if !source.info.version.isEmpty {
            parts.append(source.info.version)
        }
        let platforms = source.platforms.map { L.platformName($0) }.joined(separator: ", ")
        if !platforms.isEmpty {
            parts.append(platforms)
        }
        return parts.joined(separator: " · ")
    }

    // MARK: Add flows

    private func addFromURL() async {
        let url = urlText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !url.isEmpty else { return }
        isBusy = true
        defer { isBusy = false }
        do {
            let added = try await store.importFromURL(url)
            statusMessage = String(format: L.string("lx.import.added"), added.info.name)
            statusFailed = false
            urlText = ""
        } catch let error as LXImportError {
            statusMessage = L.string(error.localizationKey)
            statusFailed = true
        } catch {
            statusMessage = L.string("lx.import.loadFailed")
            statusFailed = true
        }
    }

    private func addFromFile(_ result: Result<[URL], Error>) async {
        guard let url = try? result.get().first else {
            statusMessage = L.string("lx.import.loadFailed")
            statusFailed = true
            return
        }
        guard url.startAccessingSecurityScopedResource() else {
            statusMessage = L.string("lx.import.loadFailed")
            statusFailed = true
            return
        }
        defer { url.stopAccessingSecurityScopedResource() }
        isBusy = true
        defer { isBusy = false }
        do {
            let data = try Data(contentsOf: url)
            let added = try await store.importFileData(data, fileName: url.lastPathComponent)
            statusMessage = String(format: L.string("lx.import.added"), added.info.name)
            statusFailed = false
        } catch let error as LXImportError {
            statusMessage = L.string(error.localizationKey)
            statusFailed = true
        } catch {
            statusMessage = L.string("lx.import.loadFailed")
            statusFailed = true
        }
    }

    private func update(_ source: LXSource) async {
        isBusy = true
        defer { isBusy = false }
        do {
            let changed = try await store.update(source)
            statusMessage = changed
                ? String(format: L.string("lx.update.done"), source.info.name)
                : String(format: L.string("lx.update.unchanged"), source.info.name)
            statusFailed = false
        } catch let error as LXImportError {
            statusMessage = L.string(error.localizationKey)
            statusFailed = true
        } catch {
            statusMessage = L.string("lx.import.loadFailed")
            statusFailed = true
        }
    }

    // MARK: Paste sheet

    private var pasteSheet: some View {
        NavigationStack {
            VStack(spacing: 0) {
                TextEditor(text: $pasteText)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .padding(4)
                if let statusMessage {
                    Text(statusMessage)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal)
                }
            }
            .navigationTitle(L.string("lx.pasteTitle"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L.string("lx.cancel")) { isShowingPaste = false }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L.string("lx.add")) {
                        Task {
                            isBusy = true
                            defer { isBusy = false }
                            do {
                                let added = try await store.importScript(pasteText)
                                statusMessage = String(format: L.string("lx.import.added"), added.info.name)
                                statusFailed = false
                                isShowingPaste = false
                            } catch let error as LXImportError {
                                statusMessage = L.string(error.localizationKey)
                                statusFailed = true
                            } catch {
                                statusMessage = L.string("lx.import.loadFailed")
                                statusFailed = true
                            }
                        }
                    }
                    .disabled(isBusy || pasteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }
}
