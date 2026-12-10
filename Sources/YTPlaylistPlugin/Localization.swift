import Combine
import Foundation
import GnoixPluginKit

// MARK: - Localization
//
// Language follows the system / host setting, never hardcoded Chinese.
//
// How it works:
//   1. The host's `LanguageManager` owns the effective language
//      (`AppLanguage.system` / `zh-Hans` / `en`, default `system`) and
//      posts `.languageDidChange` (`GnoixLanguageDidChangeNotification`)
//      whenever it changes. `LanguageManager.isCurrentlyEnglish()` is
//      the public, thread-safe way to ask which language is in effect
//      right now (system -> `Locale.preferredLanguages`).
//   2. This plugin ships its own `Localizable.strings` in
//      `Resources/zh-Hans.lproj` and `Resources/en.lproj` inside the
//      plugin framework bundle, and resolves keys against the matching
//      `.lproj`. The host swizzles `Bundle.main` only, so the plugin
//      must NOT rely on `Bundle.main.localizedString` — it reads its
//      own bundle explicitly.
//   3. Views observe `.languageDidChange` through `LanguageRefresh` so
//      the UI re-renders immediately when the user switches language in
//      the host settings (no restart needed).
//
// Fallback chain: matching .lproj string -> the other language -> the
// key itself, so the UI never shows an empty label.

/// The plugin framework bundle (contains Resources/*.lproj).
private enum PluginBundle {
    static let bundle: Bundle = {
        // The framework's own bundle. Falls back to main only if the
        // framework bundle cannot be located (should not happen in the host).
        Bundle(for: AlohaModule.self)
    }()

    static func localizedBundle(for language: String) -> Bundle? {
        guard let path = bundle.path(forResource: language, ofType: "lproj") else { return nil }
        return Bundle(path: path)
    }
}

public enum L {
    /// Localised string for `key`, following the host language.
    public static func string(_ key: String) -> String {
        let english = LanguageManager.isCurrentlyEnglish()
        let language = english ? "en" : "zh-Hans"
        if let bundle = PluginBundle.localizedBundle(for: language) {
            let value = bundle.localizedString(forKey: key, value: nil, table: nil)
            if value != key { return value }
        }
        // Fallback: the other language, then the key itself.
        let fallbackLanguage = english ? "zh-Hans" : "en"
        if let bundle = PluginBundle.localizedBundle(for: fallbackLanguage) {
            let value = bundle.localizedString(forKey: key, value: nil, table: nil)
            if value != key { return value }
        }
        return key
    }

    /// Localised display name for a music platform (QQ / NetEase /
    /// Kuwo / Migu). The key is picked from the enum, never built
    /// from a free string, so every possible key is a literal here
    /// and `check-project.py` can verify it.
    public static func platformName(_ platform: MusicPlatform) -> String {
        switch platform {
        case .qq: return string("music.platform.qq")
        case .netease: return string("music.platform.netease")
        case .kuwo: return string("music.platform.kuwo")
        case .migu: return string("music.platform.migu")
        case .ext: return string("music.platform.ext")
        case .server: return string("music.platform.server")
        case .local: return string("music.platform.local")
        }
    }
}

/// Observable language ticker: views subscribe to it and re-render when
/// the host language changes.
public final class LanguageRefresh: ObservableObject {
    @Published public private(set) var tick = 0

    private var cancellable: AnyCancellable?

    public init() {
        cancellable = NotificationCenter.default
            .publisher(for: .languageDidChange)
            .sink { [weak self] _ in self?.tick += 1 }
    }
}
