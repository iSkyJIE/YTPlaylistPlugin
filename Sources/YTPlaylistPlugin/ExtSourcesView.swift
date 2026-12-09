import SwiftUI
import UniformTypeIdentifiers

// MARK: - Extensions section (Yingxia `MusicExtensions` UI, adapted)
//
// Lives inside the settings page: one row per imported `.ext`
// extension script (toggle + name + version/platforms + delete),
// a long-press menu (move to top / update from origin / delete),
// and four ways to add one - paste a URL, paste the script text,
// pick an `.ext` file, or import the bundled iTunes preview
// example with one tap. An extension that never loaded shows
// "not loaded" instead of platforms.
//
// Scripts are third-party code: the footer says so, and only
// scripts the user explicitly adds here ever run (see
// `ExtRuntime`). Nothing here ships with an extension enabled -
// the plugin starts with zero, like Yingxia (the example is
// offered, never pre-installed).

struct ExtSourcesSection: View {
    @ObservedObject var store: ExtLibraryStore
    @State private var urlText = ""
    @State private var isShowingPaste = false
    @State private var pasteText = ""
    @State private var isShowingFileImporter = false
    @State private var isBusy = false
    @State private var statusMessage: String?

    var body: some View {
        Section {
            ForEach(store.extensions) { ext in
                extensionRow(ext)
            }
            .onDelete { offsets in
                Task {
                    for index in offsets {
                        await store.remove(store.extensions[index])
                    }
                }
            }
            if store.extensions.isEmpty {
                Text(L.string("ext.empty"))
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text(L.string("ext.title"))
        } footer: {
            Text(L.string("ext.footer109"))
        }

        Section {
            HStack {
                TextField(L.string("ext.addURLPlaceholder"), text: $urlText)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                Button(L.string("ext.add")) {
                    Task { await addFromURL() }
                }
                .disabled(isBusy || urlText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            Button(L.string("ext.addFromPaste")) {
                pasteText = ""
                isShowingPaste = true
            }
            .disabled(isBusy)
            Button(L.string("ext.addFromFile109")) {
                isShowingFileImporter = true
            }
            .disabled(isBusy)
            Button(L.string("ext.addExample")) {
                Task { await addExample() }
            }
            .disabled(isBusy)
            if isBusy {
                ProgressView(L.string("ext.importing"))
            }
            if let statusMessage {
                Text(statusMessage)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text(L.string("ext.addTitle109"))
        }
        .sheet(isPresented: $isShowingPaste) {
            pasteSheet
        }
        .fileImporter(
            isPresented: $isShowingFileImporter,
            allowedContentTypes: [UTType(filenameExtension: "ext") ?? .plainText],
            allowsMultipleSelection: false
        ) { result in
            Task { await addFromFile(result) }
        }
    }

    // MARK: Rows

    private func extensionRow(_ ext: MusicExtension) -> some View {
        HStack(spacing: 8) {
            Toggle(isOn: Binding(
                get: { ext.enabled },
                set: { enabled in Task { await store.setEnabled(ext, enabled: enabled) } }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(ext.name)
                        .font(.subheadline)
                    Text(extensionDetail(ext))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    if !ext.author.isEmpty {
                        Text(ext.author)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            // Yingxia `settingsSwitch`: switches are iOS's own green.
            .tint(.green)
            Button(role: .destructive) {
                Task { await store.remove(ext) }
            } label: {
                Image(systemName: "trash")
                    .foregroundStyle(.red)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L.string("ext.delete"))
        }
        .contextMenu {
            Button {
                Task { await store.moveToTop(ext) }
            } label: {
                Label(L.string("ext.moveToTop"), systemImage: "arrow.up")
            }
            if ext.origin != nil {
                Button {
                    Task { await update(ext) }
                } label: {
                    Label(L.string("ext.update"), systemImage: "arrow.clockwise")
                }
            }
            Button(role: .destructive) {
                Task { await store.remove(ext) }
            } label: {
                Label(L.string("ext.delete"), systemImage: "trash")
            }
        }
    }

    /// "1.0.0 · Music Extensions", or "not loaded" when the
    /// extension declared no platforms (it never loaded).
    private func extensionDetail(_ ext: MusicExtension) -> String {
        var parts: [String] = []
        if !ext.version.isEmpty {
            parts.append(ext.version)
        }
        if ext.platforms.isEmpty {
            parts.append(L.string("ext.notLoaded"))
        } else {
            parts.append(L.platformName(.ext))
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
            statusMessage = String(format: L.string("ext.import.added"), added.name)
            urlText = ""
        } catch let error as ExtImportError {
            statusMessage = L.string(error.localizationKey)
        } catch {
            statusMessage = L.string("ext.import.loadFailed")
        }
    }

    private func addExample() async {
        isBusy = true
        defer { isBusy = false }
        do {
            let added = try await store.importExample()
            statusMessage = String(format: L.string("ext.import.added"), added.name)
        } catch let error as ExtImportError {
            statusMessage = L.string(error.localizationKey)
        } catch {
            statusMessage = L.string("ext.import.loadFailed")
        }
    }

    private func addFromFile(_ result: Result<[URL], Error>) async {
        guard let url = try? result.get().first else {
            statusMessage = L.string("ext.import.loadFailed")
            return
        }
        guard url.startAccessingSecurityScopedResource() else {
            statusMessage = L.string("ext.import.loadFailed")
            return
        }
        defer { url.stopAccessingSecurityScopedResource() }
        isBusy = true
        defer { isBusy = false }
        do {
            let data = try Data(contentsOf: url)
            let added = try await store.importFileData(data, fileName: url.lastPathComponent)
            statusMessage = String(format: L.string("ext.import.added"), added.name)
        } catch let error as ExtImportError {
            statusMessage = L.string(error.localizationKey)
        } catch {
            statusMessage = L.string("ext.import.loadFailed")
        }
    }

    private func update(_ ext: MusicExtension) async {
        isBusy = true
        defer { isBusy = false }
        do {
            let changed = try await store.update(ext)
            statusMessage = changed
                ? String(format: L.string("ext.update.done"), ext.name)
                : String(format: L.string("ext.update.unchanged"), ext.name)
        } catch let error as ExtImportError {
            statusMessage = L.string(error.localizationKey)
        } catch {
            statusMessage = L.string("ext.import.loadFailed")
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
            .navigationTitle(L.string("ext.pasteTitle"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L.string("ext.cancel")) { isShowingPaste = false }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L.string("ext.add")) {
                        Task {
                            isBusy = true
                            defer { isBusy = false }
                            do {
                                let added = try await store.importScript(pasteText)
                                statusMessage = String(format: L.string("ext.import.added"), added.name)
                                isShowingPaste = false
                            } catch let error as ExtImportError {
                                statusMessage = L.string(error.localizationKey)
                            } catch {
                                statusMessage = L.string("ext.import.loadFailed")
                            }
                        }
                    }
                    .disabled(isBusy || pasteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }
}
