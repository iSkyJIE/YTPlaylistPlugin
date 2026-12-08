import SwiftUI
import UIKit

// MARK: - Live window scene + orientation refresh (1.0.19)
//
// Copied from Yingxia (jo32/tvbox-silicon, GPL-3.0 — adapted;
// this plugin is AGPL-3.0), because the two public repos solve
// the Duo problem our own guesses did not:
//
// 1. `appWindowScene` (Yingxia App/ExternalDisplay.swift): the
//    app's OWN window scene — `connectedScenes.first` may be an
//    external display's scene, and on Duo the foreground-active
//    scene is the one the app is actually on. Role
//    `.windowApplication`, prefer `.foregroundActive`.
// 2. `WatchPage.isLargeDisplay` (Yingxia App/SitesView.swift):
//    "Reads the live window scene's size classes directly:
//    inside `onDisappear` after unfolding iPhone Duo, SwiftUI's
//    `@Environment` on the removed view can still hold the
//    outer display's compact size class (#1967, #1528, #2103)."
//    Our standard page read `@Environment` size classes — that
//    is why the same layout works in Yingxia and not here.
//    `LiveTraitsReader` below reads the traits off the live
//    scene of the view's own window.
// 3. `PlayerOrientation.refresh()` (Yingxia App/PlayerView.swift):
//    re-query the supported orientations without forcing a
//    direction — unfolding moves the window to the inner
//    display and UIKit can leave the app in the outer screen's
//    orientation, so ask it to re-evaluate on the fold (#3094).
//    The real implementation invalidates the whole controller
//    chain from the scene's key window root —
//    `UIViewController.attemptRotationToDeviceOrientation()`
//    (1.0.16–1.0.18) is weaker and never fixed the lock.

extension UIApplication {
    /// The app's own window scene, on the device's screen.
    var appWindowScene: UIWindowScene? {
        let scenes = connectedScenes.compactMap { $0 as? UIWindowScene }
            .filter { $0.session.role == .windowApplication }
        return scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
    }
}

/// Yingxia's orientation re-evaluation, adapted: invalidate the
/// whole controller chain, not only the topmost presented
/// controller (which may be dismissing). A refresh carries no
/// target orientation — it only asks UIKit to re-query what
/// the current window supports.
enum DuoOrientationRefresh {
    static func refresh() {
        guard let scene = UIApplication.shared.appWindowScene else { return }
        var controller = scene.keyWindow?.rootViewController
        while let current = controller {
            current.setNeedsUpdateOfSupportedInterfaceOrientations()
            controller = current.presentedViewController
        }
    }
}

/// Reads the live window scene's size classes off the view's
/// own window and reports them (Yingxia's `isLargeDisplay`
/// pattern). Fires on move-to-window and on every trait
/// change, deduplicated, so a fold/unfold updates the
/// reported classes the moment the scene does — the
/// `@Environment` classes can lag a fold behind.
struct LiveTraitsReader: UIViewRepresentable {
    var onTraits: (UserInterfaceSizeClass?, UserInterfaceSizeClass?) -> Void

    func makeUIView(context: Context) -> LiveTraitsView {
        let view = LiveTraitsView()
        view.onTraits = onTraits
        return view
    }

    func updateUIView(_ view: LiveTraitsView, context: Context) {
        view.onTraits = onTraits
    }

    final class LiveTraitsView: UIView {
        var onTraits: ((UserInterfaceSizeClass?, UserInterfaceSizeClass?) -> Void)?
        // Dedup state kept as two plain optionals, not a tuple:
        // Swift tuples do not conform to Equatable, so neither
        // `last != pair` nor `last != Optional(pair)` compiles for
        // an optional tuple (builds #202/#203 both failed here).
        private var lastHorizontal: UserInterfaceSizeClass?
        private var lastVertical: UserInterfaceSizeClass?
        private var hasReported = false

        override func didMoveToWindow() {
            super.didMoveToWindow()
            report()
        }

        override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
            super.traitCollectionDidChange(previousTraitCollection)
            report()
        }

        private func report() {
            guard let traits = window?.windowScene?.traitCollection else { return }
            let horizontal = sizeClass(traits.horizontalSizeClass)
            let vertical = sizeClass(traits.verticalSizeClass)
            if !hasReported || lastHorizontal != horizontal || lastVertical != vertical {
                hasReported = true
                lastHorizontal = horizontal
                lastVertical = vertical
                onTraits?(horizontal, vertical)
            }
        }

        /// UIKit and SwiftUI size classes are different types
        /// (`UIUserInterfaceSizeClass` vs `UserInterfaceSizeClass`) —
        /// map explicitly; `.unspecified` means "no value yet", which
        /// the caller treats like the pre-report state (fall back to
        /// `@Environment`). (1.0.19 build #201: the direct assignment
        /// failed to compile — 5 errors on these lines.)
        private func sizeClass(_ value: UIUserInterfaceSizeClass) -> UserInterfaceSizeClass? {
            switch value {
            case .compact: return .compact
            case .regular: return .regular
            case .unspecified: return nil
            @unknown default: return nil
            }
        }
    }
}
