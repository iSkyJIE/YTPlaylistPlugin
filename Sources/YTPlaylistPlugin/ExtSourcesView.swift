import SwiftUI
import UniformTypeIdentifiers

// MARK: - Extensions section (Yingxia `MusicExtensions` UI, adapted)
//
// Lives inside the settings page: one row per imported `.ext`
// extension script (toggle + name + version/summary + delete),
// and four ways to add one - paste a URL, paste the script text,
// pick an `.ext` file, or import the bundled iTunes preview
// example with one tap.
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
    /// Whether the status message is a failure (Yingxia shows
    /// it amber, `MusicPlayerViews.swift:1127`).
    @State private var statusFailed = false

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
            // Yingxia `MusicExtensionsSection` (`MusicPlayerViews.swift:1120-1129`): the
            // address field, the file button and the status message live in the same section
            // as the list, not in a section of their own.
            HStack {
                TextField(L.string("ext.addURLPlaceholder"), text: $urlText)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .onSubmit {
                        Task { await addFromURL() }
                    }
                if isBusy {
                    ProgressView().controlSize(.small)
                } else {
                    Button(L.string("ext.add")) {
                        Task { await addFromURL() }
                    }
                    .disabled(urlText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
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
            if let statusMessage {
                Text(statusMessage)
                    .font(.caption)
                    // Yingxia `Brand.amber`: the standard amber
                    // (1.0/0.76/0.30, `ThemeRegions.standardDecor[3]`)
                    // for a failed message.
                    .foregroundStyle(statusFailed ? Color(red: 1.0, green: 0.76, blue: 0.30) : .secondary)
            }
        } header: {
            Text(L.string("ext.title"))
        } footer: {
            Text(L.string("ext.footer109"))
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

    private func extensionRow(_ ext: MusicExtension) -> some View {
        // Yingxia `MusicExtensionsSection` (`MusicPlayerViews.swift:1100-1116`): the trash
        // sits inside the switch's label, after the switch, so the switches line up with
        // the channels'; name unstyled, detail `.caption` secondary. No author line and no
        // context menu — Yingxia has neither for extensions.
        Toggle(isOn: Binding(
            get: { ext.enabled },
            set: { enabled in Task { await store.setEnabled(ext, enabled: enabled) } }
        )) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(ext.name)
                    let detail = extensionDetail(ext)
                    if !detail.isEmpty {
                        Text(detail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                }
                Spacer(minLength: 8)
                Button(role: .destructive) {
                    Task { await store.remove(ext) }
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(L.string("ext.delete"))
            }
        }
        // Yingxia `settingsSwitch`: switches are iOS's own green.
        .tint(.green)
        .accessibilityAction(named: L.string("ext.delete")) {
            Task { await store.remove(ext) }
        }
    }

    /// "1.0.0 · Music Extensions" (Yingxia
    /// `MusicExtensionsModel.detail`, `MusicPlayerViews.swift:1065-1067`): version plus the
    /// extension's summary, each part dropped when empty. The plugin's summary is
    /// `MusicExtension.description`.
    private func extensionDetail(_ ext: MusicExtension) -> String {
        [ext.version, ext.description].filter { !$0.isEmpty }.joined(separator: " · ")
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
            statusFailed = false
            urlText = ""
        } catch let error as ExtImportError {
            statusMessage = L.string(error.localizationKey)
            statusFailed = true
        } catch {
            statusMessage = L.string("ext.import.loadFailed")
            statusFailed = true
        }
    }

    private func addExample() async {
        isBusy = true
        defer { isBusy = false }
        do {
            let added = try await store.importExample()
            statusMessage = String(format: L.string("ext.import.added"), added.name)
            statusFailed = false
        } catch let error as ExtImportError {
            statusMessage = L.string(error.localizationKey)
            statusFailed = true
        } catch {
            statusMessage = L.string("ext.import.loadFailed")
            statusFailed = true
        }
    }

    private func addFromFile(_ result: Result<[URL], Error>) async {
        guard let url = try? result.get().first else {
            statusMessage = L.string("ext.import.loadFailed")
            statusFailed = true
            return
        }
        guard url.startAccessingSecurityScopedResource() else {
            statusMessage = L.string("ext.import.loadFailed")
            statusFailed = true
            return
        }
        defer { url.stopAccessingSecurityScopedResource() }
        isBusy = true
        defer { isBusy = false }
        do {
            let data = try Data(contentsOf: url)
            let added = try await store.importFileData(data, fileName: url.lastPathComponent)
            statusMessage = String(format: L.string("ext.import.added"), added.name)
            statusFailed = false
        } catch let error as ExtImportError {
            statusMessage = L.string(error.localizationKey)
            statusFailed = true
        } catch {
            statusMessage = L.string("ext.import.loadFailed")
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
                                statusFailed = false
                                isShowingPaste = false
                            } catch let error as ExtImportError {
                                statusMessage = L.string(error.localizationKey)
                                statusFailed = true
                            } catch {
                                statusMessage = L.string("ext.import.loadFailed")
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
