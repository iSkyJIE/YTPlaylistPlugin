import SwiftUI
import UniformTypeIdentifiers

// MARK: - LX sources section (Yingxia `MusicLXSourcesSection`, adapted)
//
// Lives inside the settings page: one row per imported LX source
// script (toggle + name + version/platforms + delete), a
// long-press menu (move to top / update from origin / delete),
// and three ways to add a source — paste a URL, paste the script
// text, or pick a `.js` file. A source that never loaded shows
// "not loaded" instead of platforms.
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
            if store.sources.isEmpty {
                Text(L.string("lx.empty"))
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text(L.string("lx.title109"))
        } footer: {
            VStack(alignment: .leading, spacing: 8) {
                Text(L.string("lx.footer109"))
                if store.sources.count > 1 {
                    Text(L.string("lx.footerOrder109"))
                }
            }
        }

        Section {
            HStack {
                TextField(L.string("lx.addURLPlaceholder"), text: $urlText)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                Button(L.string("lx.add")) {
                    Task { await addFromURL() }
                }
                .disabled(isBusy || urlText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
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
            if isBusy {
                ProgressView(L.string("lx.importing"))
            }
            if let statusMessage {
                Text(statusMessage)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text(L.string("lx.addTitle109"))
        }
        .sheet(isPresented: $isShowingPaste) {
            pasteSheet
        }
        .fileImporter(
            isPresented: $isShowingFileImporter,
            allowedContentTypes: [UTType(filenameExtension: "js") ?? .plainText],
            allowsMultipleSelection: false
        ) { result in
            Task { await addFromFile(result) }
        }
    }

    // MARK: Rows

    private func sourceRow(_ source: LXSource) -> some View {
        HStack(spacing: 8) {
            Toggle(isOn: Binding(
                get: { source.enabled },
                set: { enabled in Task { await store.setEnabled(source, enabled: enabled) } }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(source.info.name)
                        .font(.subheadline)
                    Text(sourceDetail(source))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    if !source.info.author.isEmpty {
                        Text(source.info.author)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            // Yingxia `settingsSwitch`: switches are iOS's own green.
            .tint(.green)
            Button(role: .destructive) {
                Task { await store.remove(source) }
            } label: {
                Image(systemName: "trash")
                    .foregroundStyle(.red)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L.string("lx.delete"))
        }
        .contextMenu {
            Button {
                Task { await store.moveToTop(source) }
            } label: {
                Label(L.string("lx.moveToTop"), systemImage: "arrow.up")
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

    /// "1.2.3 · QQ音乐, 咪咕音乐, 酷我音乐", or "not loaded"
    /// when the source declared no platforms (it never loaded, or
    /// it declares nothing this plugin can play).
    private func sourceDetail(_ source: LXSource) -> String {
        var parts: [String] = []
        if !source.info.version.isEmpty {
            parts.append(source.info.version)
        }
        let platforms = source.platforms
        if platforms.isEmpty {
            parts.append(L.string("lx.notLoaded"))
        } else {
            parts.append(platforms.map { L.platformName($0) }.joined(separator: ", "))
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
            urlText = ""
        } catch let error as LXImportError {
            statusMessage = L.string(error.localizationKey)
        } catch {
            statusMessage = L.string("lx.import.loadFailed")
        }
    }

    private func addFromFile(_ result: Result<[URL], Error>) async {
        guard let url = try? result.get().first else {
            statusMessage = L.string("lx.import.loadFailed")
            return
        }
        guard url.startAccessingSecurityScopedResource() else {
            statusMessage = L.string("lx.import.loadFailed")
            return
        }
        defer { url.stopAccessingSecurityScopedResource() }
        isBusy = true
        defer { isBusy = false }
        do {
            let data = try Data(contentsOf: url)
            let added = try await store.importFileData(data, fileName: url.lastPathComponent)
            statusMessage = String(format: L.string("lx.import.added"), added.info.name)
        } catch let error as LXImportError {
            statusMessage = L.string(error.localizationKey)
        } catch {
            statusMessage = L.string("lx.import.loadFailed")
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
        } catch let error as LXImportError {
            statusMessage = L.string(error.localizationKey)
        } catch {
            statusMessage = L.string("lx.import.loadFailed")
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
                                isShowingPaste = false
                            } catch let error as LXImportError {
                                statusMessage = L.string(error.localizationKey)
                            } catch {
                                statusMessage = L.string("lx.import.loadFailed")
                            }
                        }
                    }
                    .disabled(isBusy || pasteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }
}
