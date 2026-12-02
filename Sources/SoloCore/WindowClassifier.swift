import AppKit
import CoreGraphics
import Foundation

public enum AppActivationPolicyKind: String, Codable, Equatable, Sendable {
    case regular
    case accessory
    case prohibited
    case unknown

    public init(_ policy: NSApplication.ActivationPolicy) {
        switch policy {
        case .regular: self = .regular
        case .accessory: self = .accessory
        case .prohibited: self = .prohibited
        @unknown default: self = .unknown
        }
    }
}

public struct WindowSnapshot: Equatable, Sendable {
    public let pid: pid_t
    public let selfPID: pid_t
    public let bundleId: String?
    public let appName: String?
    public let activationPolicy: AppActivationPolicyKind
    public let windowID: CGWindowID?
    public let windowLayer: Int?
    public let title: String?
    public let role: String?
    public let subrole: String?
    public let isModal: Bool
    public let isFullScreen: Bool
    public let isMinimized: Bool
    public let isMain: Bool
    public let parentIsWindow: Bool
    public let isSizeSettable: Bool
    public let isPositionSettable: Bool
    public let hasCloseButton: Bool
    public let hasFullScreenButton: Bool
    public let isFullScreenButtonEnabled: Bool?
    public let hasZoomButton: Bool
    public let isZoomButtonEnabled: Bool?
    public let frame: CGRect?

    public init(
        pid: pid_t,
        selfPID: pid_t = ProcessInfo.processInfo.processIdentifier,
        bundleId: String?,
        appName: String?,
        activationPolicy: AppActivationPolicyKind,
        windowID: CGWindowID?,
        windowLayer: Int?,
        title: String?,
        role: String?,
        subrole: String?,
        isModal: Bool,
        isFullScreen: Bool,
        isMinimized: Bool,
        isMain: Bool,
        parentIsWindow: Bool,
        isSizeSettable: Bool,
        isPositionSettable: Bool,
        hasCloseButton: Bool,
        hasFullScreenButton: Bool,
        isFullScreenButtonEnabled: Bool?,
        hasZoomButton: Bool,
        isZoomButtonEnabled: Bool?,
        frame: CGRect?
    ) {
        self.pid = pid
        self.selfPID = selfPID
        self.bundleId = bundleId
        self.appName = appName
        self.activationPolicy = activationPolicy
        self.windowID = windowID
        self.windowLayer = windowLayer
        self.title = title
        self.role = role
        self.subrole = subrole
        self.isModal = isModal
        self.isFullScreen = isFullScreen
        self.isMinimized = isMinimized
        self.isMain = isMain
        self.parentIsWindow = parentIsWindow
        self.isSizeSettable = isSizeSettable
        self.isPositionSettable = isPositionSettable
        self.hasCloseButton = hasCloseButton
        self.hasFullScreenButton = hasFullScreenButton
        self.isFullScreenButtonEnabled = isFullScreenButtonEnabled
        self.hasZoomButton = hasZoomButton
        self.isZoomButtonEnabled = isZoomButtonEnabled
        self.frame = frame
    }
}

public enum WindowClassification: Equatable, Sendable {
    case manage(reason: String)
    case float(reason: String)
    case ignore(reason: String)

    public var kindLabel: String {
        switch self {
        case .manage: return "manage"
        case .float: return "float"
        case .ignore: return "ignore"
        }
    }

    public var reason: String {
        switch self {
        case .manage(let r), .float(let r), .ignore(let r):
            return r
        }
    }

    public var isManaged: Bool {
        if case .manage = self { return true }
        return false
    }
}

public enum WindowClassifier {
    public static func classify(
        snapshot: WindowSnapshot,
        config: SoloConfig,
        constrainedWindowIDs: Set<CGWindowID> = []
    ) -> WindowClassification {
        // Layer 1: App-level & process-level gates.
        if snapshot.pid == snapshot.selfPID {
            return .ignore(reason: "self")
        }
        if snapshot.activationPolicy != .regular {
            return .ignore(reason: "activation-policy:\(snapshot.activationPolicy.rawValue)")
        }
        if config.isIgnoredApp(bundleId: snapshot.bundleId) {
            return .ignore(reason: "config-ignore-app")
        }

        // Explicit per-window user rules take precedence over heuristics (except native fullscreen/minimized).
        if let rule = config.windowRules.first(where: {
            $0.matches(bundleId: snapshot.bundleId, title: snapshot.title, subrole: snapshot.subrole)
        }) {
            switch rule.action {
            case .ignore:
                return .ignore(reason: "window-rule")
            case .float:
                return .float(reason: "window-rule")
            case .manage:
                if snapshot.isMinimized { return .float(reason: "minimized") }
                if snapshot.isFullScreen { return .float(reason: "native-fullscreen") }
                return .manage(reason: "window-rule")
            }
        }

        // Never fight macOS native fullscreen or minimized windows.
        if snapshot.isMinimized {
            return .float(reason: "minimized")
        }
        if snapshot.isFullScreen {
            return .float(reason: "native-fullscreen")
        }

        // App-level float list (e.g. Numi, Calculator).
        if config.isFloatApp(bundleId: snapshot.bundleId) {
            return .float(reason: "config-float-app")
        }

        // Layer 3 cache: previously failed to expand due to maxSize constraints.
        if let wid = snapshot.windowID, constrainedWindowIDs.contains(wid) {
            return .float(reason: "cached-constrained-size")
        }

        // WindowServer layer check: anything above/below normal layer 0 is an overlay, PiP, popover, or HUD.
        if let layer = snapshot.windowLayer, layer != 0 {
            return .float(reason: "non-normal-layer:\(layer)")
        }

        // Layer 2: Accessibility role, subrole, modal, parent, resizability, and window chrome.
        if snapshot.role != "AXWindow" {
            return .float(reason: "role:\(snapshot.role ?? "nil")")
        }

        if snapshot.isModal {
            return .float(reason: "modal")
        }

        if snapshot.parentIsWindow {
            return .float(reason: "child-of-window")
        }

        if !snapshot.isSizeSettable {
            return .float(reason: "non-resizable")
        }

        if !snapshot.isPositionSettable {
            return .float(reason: "non-movable")
        }

        // App-level forced manage override (bypasses subrole/chrome heuristics for custom toolkits).
        if config.isManageApp(bundleId: snapshot.bundleId) {
            return .manage(reason: "config-manage-app")
        }

        // Reject sheets, system dialogs, floating utility windows, popovers, and unknown subroles.
        // Note: Some custom-titlebar primary apps (e.g. Rex, Ladybird, Qt/winit windows) report
        // AXSubrole = AXDialog even though they are full resizable primary windows with an explicitly
        // enabled macOS fullscreen button. Real dialogs, updaters, 1Password prompts, and Settings
        // modals never enable AXFullScreenButton.
        if snapshot.subrole == "AXDialog" {
            let hasExplicitFullScreen = snapshot.hasFullScreenButton && (snapshot.isFullScreenButtonEnabled == true)
            if hasExplicitFullScreen {
                return .manage(reason: "fullscreenable-window")
            }
            return .float(reason: "subrole:AXDialog")
        }

        if snapshot.subrole != "AXStandardWindow" {
            return .float(reason: "subrole:\(snapshot.subrole ?? "nil")")
        }

        // If the window has standard macOS window chrome (close button) but disables both fullscreen
        // and zoom buttons, macOS is signaling a Settings window, Sparkle updater, About dialog, or utility panel.
        if snapshot.hasCloseButton {
            let canFullScreen = snapshot.hasFullScreenButton && (snapshot.isFullScreenButtonEnabled ?? true)
            let canZoom = snapshot.hasZoomButton && (snapshot.isZoomButtonEnabled ?? true)
            if !canFullScreen && !canZoom {
                return .float(reason: "cannot-zoom-or-fullscreen")
            }
        }

        return .manage(reason: "standard-window")
    }

    /// Evaluates whether a window expanded sufficiently to fill `targetFrame`.
    /// Returns false when macOS / the app clamped the window's maxSize (e.g. a Settings modal).
    public static func didExpandSufficiently(
        actualFrame: CGRect,
        targetFrame: CGRect,
        minExpansionRatio: Double
    ) -> Bool {
        guard targetFrame.width > 0, targetFrame.height > 0 else { return true }
        let widthRatio = Double(actualFrame.width / targetFrame.width)
        let heightRatio = Double(actualFrame.height / targetFrame.height)
        return widthRatio >= minExpansionRatio && heightRatio >= minExpansionRatio
    }
}

public struct WindowInspection: Sendable {
    public let snapshot: WindowSnapshot
    public let classification: WindowClassification

    public init(snapshot: WindowSnapshot, classification: WindowClassification) {
        self.snapshot = snapshot
        self.classification = classification
    }

    public func formattedSummary() -> String {
        let frameStr: String
        if let f = snapshot.frame {
            frameStr = "(\(Int(f.origin.x)), \(Int(f.origin.y)), \(Int(f.width))x\(Int(f.height)))"
        } else {
            frameStr = "nil"
        }
        return """
        App: \(snapshot.appName ?? "?") (\(snapshot.bundleId ?? "nil"), pid=\(snapshot.pid), policy=\(snapshot.activationPolicy.rawValue))
        Title: \(snapshot.title ?? "")
        WindowID: \(snapshot.windowID.map(String.init) ?? "nil"), Layer: \(snapshot.windowLayer.map(String.init) ?? "nil")
        AX: role=\(snapshot.role ?? "nil"), subrole=\(snapshot.subrole ?? "nil"), modal=\(snapshot.isModal), fullscreen=\(snapshot.isFullScreen), minimized=\(snapshot.isMinimized), parentIsWindow=\(snapshot.parentIsWindow)
        Resize/Chrome: sizeSettable=\(snapshot.isSizeSettable), posSettable=\(snapshot.isPositionSettable), close=\(snapshot.hasCloseButton), fsBtn=\(snapshot.hasFullScreenButton)(\(snapshot.isFullScreenButtonEnabled.map(String.init) ?? "nil")), zoomBtn=\(snapshot.hasZoomButton)(\(snapshot.isZoomButtonEnabled.map(String.init) ?? "nil"))
        Frame: \(frameStr)
        Decision: \(classification.kindLabel) (\(classification.reason))
        """
    }
}
