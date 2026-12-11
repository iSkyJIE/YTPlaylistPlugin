import SwiftUI

// MARK: - Sound page (1.0.106)
//
// Yingxia `MusicSoundView.swift` (`App/MusicSoundView.swift`,
// HEAD 1e1ac37), the iOS page: the equalizer curve with a handle
// per band, presets (the app's fourteen and the listener's own),
// preamp, the four effects, volume levelling and crossfade, and
// the note when the playing stream can't be tapped (HLS). The
// tvOS page and the quality menu in that file are not ported
// here (tvOS is not this plugin; quality arrived in 1.0.103).
// Adaptations, stated: `Brand.accent` / `Brand.amber` are
// Aloha's theme colours passed in, `settingsSwitch()` is the
// iOS-green tint Aloha's settings rows already use, text reads
// through `L.string`, and there is no `MusicSheet` frame — the
// settings page pushes the form and Now Playing presents it in
// a sheet with Done, as the lyrics-appearance page does.

enum MusicSoundText {
    /// A band's name: "31 Hz" ... "1 kHz" ... "16 kHz".
    static func band(_ index: Int) -> String {
        let label = MusicEqualizerDesign.labels[index]
        return label.hasSuffix("K") ? String(format: L.string("sound.band.khz"), String(label.dropLast())) : String(format: L.string("sound.band.hz"), label)
    }
    static func percent(_ value: Double) -> String { "\(Int((value * 100).rounded()))%" }
    static func decibels(_ value: Double) -> String { value == 0 ? "0 dB" : String(format: "%+.1f dB", value) }
    static func effect(_ value: Double, neutral: Double = 0) -> String { value == neutral ? L.string("sound.off") : percent(value) }
    static func seconds(_ value: Double) -> String { String(format: L.string("sound.seconds"), Int(value.rounded())) }
    static var headroomNote: String { L.string("sound.headroomNote") }
    static var bassDetail: String { L.string("sound.bassDetail") }
    static var vocalDetail: String { L.string("sound.vocalDetail") }
    static var widthDetail: String { L.string("sound.widthDetail") }
    static var crossfeedDetail: String { L.string("sound.crossfeedDetail") }
    static var levellingNote: String {
        L.string("sound.levellingNote")
    }
    static var crossfadeNote: String {
        L.string("sound.crossfadeNote")
    }
    static var unreachableNote: String { L.string("sound.unreachableNote") }

    /// The headroom the automatic gain keeps for the current settings.
    static func headroom(_ settings: MusicSoundSettings) -> Double {
        let params = MusicEqualizerDesign.parameters(settings)
        return params.gain_db - (settings.equalizer ? settings.curve.preamp : 0)
    }
}

/// The equalizer's response as a curve over 20 Hz to 20 kHz, with a handle on each band; dragging a handle sets its
/// band. On Apple TV it only shows (the rows beside it set the bands), the band in focus marked.
struct MusicEqualizerGraph: View {
    let settings: MusicSoundSettings
    /// Yingxia `accent`; Aloha's theme accent, passed in.
    let accent: Color
    var focusedBand: Int?
    var onChange: ((Int, Double) -> Void)?
    @State private var dragging: Int?

    private static let samples: [Double] = (0...120).map { 20 * pow(1000, Double($0) / 120) }
    private static func x(_ frequency: Double, width: CGFloat) -> CGFloat {
        CGFloat(log2(frequency / 20) / log2(1000)) * width
    }

    var body: some View {
        let response = MusicEqualizerDesign.response(settings, at: Self.samples)
        let bands = settings.curve.bands
        let preamp = settings.curve.preamp
        GeometryReader { proxy in
            let width = proxy.size.width, height = proxy.size.height
            let inset: CGFloat = 12
            let plot = height - inset * 2
            let y = { (db: Double) -> CGFloat in inset + CGFloat((12 - min(15, max(-15, db))) / 24) * plot }
            Canvas { context, _ in
                for db in [-12.0, -6, 0, 6, 12] {
                    var line = Path()
                    line.move(to: CGPoint(x: 0, y: y(db))); line.addLine(to: CGPoint(x: width, y: y(db)))
                    context.stroke(line, with: .color(.secondary.opacity(db == 0 ? 0.45 : 0.18)), lineWidth: db == 0 ? 1 : 0.5)
                }
                for frequency in MusicEqualizerDesign.frequencies {
                    var line = Path()
                    let at = Self.x(frequency, width: width)
                    line.move(to: CGPoint(x: at, y: inset)); line.addLine(to: CGPoint(x: at, y: height - inset))
                    context.stroke(line, with: .color(.secondary.opacity(0.1)), lineWidth: 0.5)
                }
                var curve = Path()
                for (index, frequency) in Self.samples.enumerated() {
                    let point = CGPoint(x: Self.x(frequency, width: width), y: y(response[index]))
                    if index == 0 { curve.move(to: point) } else { curve.addLine(to: point) }
                }
                var area = curve
                area.addLine(to: CGPoint(x: width, y: y(0))); area.addLine(to: CGPoint(x: 0, y: y(0))); area.closeSubpath()
                context.fill(area, with: .color(accent.opacity(0.14)))
                context.stroke(curve, with: .color(accent), style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
                for band in bands.indices {
                    let center = CGPoint(x: Self.x(MusicEqualizerDesign.frequencies[band], width: width), y: y(bands[band] + preamp))
                    let active = band == dragging || band == focusedBand
                    let radius: CGFloat = active ? 9 : 6
                    let dot = Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
                    context.fill(dot, with: .color(active ? accent : Color(white: 0.97)))
                    context.stroke(dot, with: .color(accent), lineWidth: 2)
                }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { drag in
                    guard let onChange, width > 0 else { return }
                    let band = dragging ?? Self.nearest(drag.startLocation.x, width: width)
                    dragging = band
                    let db = 12 - Double((drag.location.y - inset) / plot) * 24 - preamp
                    onChange(band, min(12, max(-12, db)))
                }
                .onEnded { _ in dragging = nil }, including: onChange != nil ? .all : .subviews)
        }
        .accessibilityRepresentation {
            VStack {
                ForEach(bands.indices, id: \.self) { band in
                    Slider(value: Binding(get: { bands[band] }, set: { onChange?(band, $0) }), in: -12...12, step: 0.5) {
                        Text(MusicSoundText.band(band))
                    }
                    .accessibilityValue(MusicSoundText.decibels(bands[band]))
                }
            }
        }
    }

    private static func nearest(_ x: CGFloat, width: CGFloat) -> Int {
        MusicEqualizerDesign.frequencies.indices.min { abs(Self.x(MusicEqualizerDesign.frequencies[$0], width: width) - x) < abs(Self.x(MusicEqualizerDesign.frequencies[$1], width: width) - x) } ?? 0
    }
}

/// The bands' names and values under the curve, each under its handle.
private struct MusicEqualizerLabels: View {
    let bands: [Double]
    var body: some View {
        GeometryReader { proxy in
            ForEach(bands.indices, id: \.self) { band in
                VStack(spacing: 1) {
                    Text(MusicEqualizerDesign.labels[band]).font(.caption2.weight(.semibold))
                    Text(bands[band] == 0 ? "0" : String(format: "%+.1f", bands[band])).font(.caption2).foregroundStyle(.secondary)
                }
                .monospacedDigit()
                .fixedSize()
                .position(x: CGFloat(log2(MusicEqualizerDesign.frequencies[band] / 20) / log2(1000)) * proxy.size.width, y: proxy.size.height / 2)
            }
        }
        .frame(height: 30)
        .accessibilityHidden(true)
    }
}

struct MusicSoundForm: View {
    /// Yingxia `Brand.accent` / `Brand.amber`; Aloha's theme
    /// colours, passed in by the presenting page.
    let accent: Color
    let amber: Color
    /// The settings store when opened from Settings (glass
    /// cards + theme canvas, observing live); nil from Now
    /// Playing, which stays plain (1.0.128 explicit threading).
    var settingsStore: PluginSettingsStore? = nil
    @State private var naming = false
    @State private var renaming = false
    @State private var draftName = ""

    var body: some View {
        let sound = MusicSoundController.shared
        Form {
            Group {
            Section {
                Toggle(L.string("sound.equalizer"), isOn: binding(\.equalizer))                    .accessibilityIdentifier("music.sound.equalizer")
                if sound.settings.equalizer {
                    VStack(spacing: 4) {
                        MusicEqualizerGraph(settings: sound.settings, accent: accent) { band, value in sound.setBand(band, to: value) }
                            .frame(height: 190)
                        MusicEqualizerLabels(bands: sound.settings.curve.bands)
                    }
                    .padding(.vertical, 6)
                    presetMenu(sound)
                    HStack(spacing: 12) {
                        Text(L.string("sound.preamp"))
                        Slider(value: Binding(get: { sound.settings.curve.preamp }, set: { sound.setPreamp($0) }), in: -12...12)
                        Text(MusicSoundText.decibels(sound.settings.curve.preamp)).monospacedDigit().foregroundStyle(.secondary)
                            .frame(minWidth: 64, alignment: .trailing)
                    }
                }
            } footer: {
                if sound.settings.equalizer {
                    let headroom = MusicSoundText.headroom(sound.settings)
                    Text(MusicSoundText.headroomNote + (headroom < -0.05 ? " " + String(format: L.string("sound.headroomNow"), MusicSoundText.decibels(headroom)) : ""))
                }
            }
            Section {
                effect(L.string("sound.bassBoost"), MusicSoundText.bassDetail, binding(\.bass), 0...1) { MusicSoundText.effect($0) }
                effect(L.string("sound.vocalClarity"), MusicSoundText.vocalDetail, binding(\.vocal), 0...1) { MusicSoundText.effect($0) }
                effect(L.string("sound.stereoWidth"), MusicSoundText.widthDetail, binding(\.width), 0...2) { MusicSoundText.effect($0, neutral: 1) }
                effect(L.string("sound.crossfeed"), MusicSoundText.crossfeedDetail, binding(\.crossfeed), 0...1) { MusicSoundText.effect($0) }
            } header: {
                Text(L.string("sound.effects"))
            }
            Section {
                Toggle(L.string("sound.levelling"), isOn: binding(\.levelling))                    .accessibilityIdentifier("music.sound.levelling")
            } footer: {
                Text(MusicSoundText.levellingNote)
            }
            Section {
                Toggle(L.string("sound.crossfade"), isOn: binding(\.crossfade))                    .accessibilityIdentifier("music.sound.crossfade")
                if sound.settings.crossfade {
                    HStack(spacing: 12) {
                        Text(L.string("sound.length"))
                        Slider(value: binding(\.crossfadeSeconds), in: MusicSoundSettings.crossfadeRange, step: 1)
                        Text(MusicSoundText.seconds(sound.settings.crossfadeSeconds)).monospacedDigit().foregroundStyle(.secondary)
                            .frame(minWidth: 52, alignment: .trailing)
                    }
                }
            } footer: {
                Text(MusicSoundText.crossfadeNote)
            }
            if sound.unreachable {
                Section {
                    Label(MusicSoundText.unreachableNote, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(amber)
                }
            }
            }
            .settingsGlassRows(store: settingsStore)
        }
        // (1.0.118) Glass cards on the theme canvas when opened
        // from Settings; plain from Now Playing (no theme in the
        // environment there, forced dark).
        .settingsGlassPage(store: settingsStore)
        .alert(L.string("sound.preset.save"), isPresented: $naming) {
            TextField(L.string("sound.preset.name"), text: $draftName)
            Button(L.string("sound.save")) { sound.savePreset(named: draftName) }
            Button(L.string("sound.cancel"), role: .cancel) {}
        }
        .alert(L.string("sound.preset.rename"), isPresented: $renaming) {
            TextField(L.string("sound.preset.name"), text: $draftName)
            Button(L.string("sound.save")) { if let id = sound.settings.preset { sound.renamePreset(id, to: draftName) } }
            Button(L.string("sound.cancel"), role: .cancel) {}
        }
    }

    private func binding<Value>(_ path: WritableKeyPath<MusicSoundSettings, Value>) -> Binding<Value> {
        Binding(get: { MusicSoundController.shared.settings[keyPath: path] }, set: { MusicSoundController.shared.settings[keyPath: path] = $0 })
    }

    private func presetMenu(_ sound: MusicSoundController) -> some View {
        Menu {
            Section {
                ForEach(MusicSoundPreset.presets) { preset in presetButton(preset, sound) }
            }
            if !sound.customPresets.isEmpty {
                Section(L.string("sound.preset.mine")) {
                    ForEach(sound.customPresets) { preset in presetButton(preset, sound) }
                }
            }
            Section {
                Button { draftName = ""; naming = true } label: { Label(L.string("sound.preset.saveEllipsis"), systemImage: "plus") }
                    .disabled(!sound.canSavePreset)
                if let current = sound.currentPreset, current.isCustom {
                    Button { draftName = current.name ?? ""; renaming = true } label: { Label(L.string("sound.preset.renameEllipsis"), systemImage: "pencil") }
                    Button(role: .destructive) { sound.deletePreset(current.id) } label: { Label(L.string("sound.preset.delete"), systemImage: "trash") }
                }
            }
        } label: {
            HStack {
                Text(L.string("sound.preset")).foregroundStyle(.primary)
                Spacer()
                Text(sound.presetName).foregroundStyle(.secondary)
                Image(systemName: "chevron.up.chevron.down").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("music.sound.preset")
    }

    private func presetButton(_ preset: MusicSoundPreset, _ sound: MusicSoundController) -> some View {
        Button { sound.choose(preset) } label: {
            if sound.settings.preset == preset.id { Label(MusicSoundController.title(preset), systemImage: "checkmark") }
            else { Text(MusicSoundController.title(preset)) }
        }
    }

    private func effect(_ title: String, _ detail: String, _ value: Binding<Double>, _ range: ClosedRange<Double>,
                        text: @escaping (Double) -> String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title)
                Spacer()
                Text(text(value.wrappedValue)).monospacedDigit().foregroundStyle(.secondary)
            }
            Slider(value: value, in: range, step: 0.05)
                .accessibilityLabel(title)
                .accessibilityValue(text(value.wrappedValue))
            Text(detail).font(.caption).foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }
}

/// Sound… in Now Playing's menu (Yingxia `MusicSoundMenuButton`,
/// `App/MusicSoundView.swift:500-510`, HEAD 1e1ac37). 1.0.106
/// wired the menu entry in `NowPlayingView` but never ported this
/// definition, so Build #393 failed with "cannot find
/// 'MusicSoundMenuButton' in scope" at the call site. Adaptation:
/// text reads through `L.string` (`sound.menu`, already in both
/// locales from 1.0.106).
struct MusicSoundMenuButton: View {
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Label(L.string("sound.menu"), systemImage: "slider.vertical.3")
            Text(MusicSoundController.shared.summary)
        }
        .accessibilityIdentifier("music.sound")
    }
}
