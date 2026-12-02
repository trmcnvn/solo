import CoreGraphics
import Foundation
import Testing
@testable import SoloCore

private func makeSnapshot(
    pid: pid_t = 1000,
    selfPID: pid_t = 9999,
    bundleId: String? = "com.brave.Browser.origin",
    appName: String? = "Brave Origin",
    activationPolicy: AppActivationPolicyKind = .regular,
    windowID: CGWindowID? = 42,
    windowLayer: Int? = 0,
    title: String? = "Main Window",
    role: String? = "AXWindow",
    subrole: String? = "AXStandardWindow",
    isModal: Bool = false,
    isFullScreen: Bool = false,
    isMinimized: Bool = false,
    isMain: Bool = true,
    parentIsWindow: Bool = false,
    isSizeSettable: Bool = true,
    isPositionSettable: Bool = true,
    hasCloseButton: Bool = true,
    hasFullScreenButton: Bool = true,
    isFullScreenButtonEnabled: Bool? = true,
    hasZoomButton: Bool = true,
    isZoomButtonEnabled: Bool? = true,
    frame: CGRect? = CGRect(x: 100, y: 100, width: 1200, height: 800)
) -> WindowSnapshot {
    WindowSnapshot(
        pid: pid,
        selfPID: selfPID,
        bundleId: bundleId,
        appName: appName,
        activationPolicy: activationPolicy,
        windowID: windowID,
        windowLayer: windowLayer,
        title: title,
        role: role,
        subrole: subrole,
        isModal: isModal,
        isFullScreen: isFullScreen,
        isMinimized: isMinimized,
        isMain: isMain,
        parentIsWindow: parentIsWindow,
        isSizeSettable: isSizeSettable,
        isPositionSettable: isPositionSettable,
        hasCloseButton: hasCloseButton,
        hasFullScreenButton: hasFullScreenButton,
        isFullScreenButtonEnabled: isFullScreenButtonEnabled,
        hasZoomButton: hasZoomButton,
        isZoomButtonEnabled: isZoomButtonEnabled,
        frame: frame
    )
}

@Suite("WindowClassifier")
struct WindowClassifierTests {
    let config = SoloConfig.default

    @Test("Manages standard resizable macOS windows")
    func standardWindowManaged() {
        let snap = makeSnapshot()
        let result = WindowClassifier.classify(snapshot: snap, config: config)
        #expect(result == .manage(reason: "standard-window"))
    }

    @Test("Manages borderless custom-chrome windows with no traffic lights")
    func borderlessWindowManaged() {
        let snap = makeSnapshot(
            bundleId: "com.superlogical.rex",
            appName: "Rex",
            hasCloseButton: false,
            hasFullScreenButton: false,
            isFullScreenButtonEnabled: nil,
            hasZoomButton: false,
            isZoomButtonEnabled: nil
        )
        let result = WindowClassifier.classify(snapshot: snap, config: config)
        #expect(result == .manage(reason: "standard-window"))
    }

    @Test("Ignores accessory and prohibited apps like 1Password Quick Access, Raycast, Touch ID")
    func ignoresAccessoryAndProhibitedApps() {
        let accessory = makeSnapshot(
            bundleId: "com.raycast.macos",
            appName: "Raycast",
            activationPolicy: .accessory
        )
        #expect(WindowClassifier.classify(snapshot: accessory, config: config) == .ignore(reason: "activation-policy:accessory"))

        let prohibited = makeSnapshot(
            bundleId: "com.apple.SecurityAgent",
            appName: "SecurityAgent",
            activationPolicy: .prohibited
        )
        #expect(WindowClassifier.classify(snapshot: prohibited, config: config) == .ignore(reason: "activation-policy:prohibited"))
    }

    @Test("Floats Sparkle/update dialogs and modal sheets")
    func floatsDialogsAndModals() {
        let dialog = makeSnapshot(
            title: "Software Update",
            subrole: "AXDialog",
            hasFullScreenButton: false,
            isFullScreenButtonEnabled: nil,
            hasZoomButton: false,
            isZoomButtonEnabled: nil
        )
        #expect(WindowClassifier.classify(snapshot: dialog, config: config) == .float(reason: "subrole:AXDialog"))

        let disabledFsDialog = makeSnapshot(
            title: "Software Update",
            subrole: "AXDialog",
            hasFullScreenButton: true,
            isFullScreenButtonEnabled: false
        )
        #expect(WindowClassifier.classify(snapshot: disabledFsDialog, config: config) == .float(reason: "subrole:AXDialog"))

        let modal = makeSnapshot(title: "Unlock 1Password", isModal: true)
        #expect(WindowClassifier.classify(snapshot: modal, config: config) == .float(reason: "modal"))

        let nonResizable = makeSnapshot(title: "About App", isSizeSettable: false)
        #expect(WindowClassifier.classify(snapshot: nonResizable, config: config) == .float(reason: "non-resizable"))
    }

    @Test("Manages custom-titlebar primary windows that report AXDialog with enabled fullscreen button")
    func managesFullscreenableCustomTitlebarWindows() {
        let rex = makeSnapshot(
            bundleId: "com.superlogical.rex",
            appName: "Rex",
            subrole: "AXDialog",
            isModal: false,
            isSizeSettable: true,
            hasCloseButton: true,
            hasFullScreenButton: true,
            isFullScreenButtonEnabled: true,
            hasZoomButton: true,
            isZoomButtonEnabled: true
        )
        #expect(WindowClassifier.classify(snapshot: rex, config: config) == .manage(reason: "fullscreenable-window"))
    }

    @Test("Floats Settings windows that disable zoom/fullscreen buttons")
    func floatsSettingsWithDisabledZoom() {
        let settings = makeSnapshot(
            title: "Settings",
            subrole: "AXStandardWindow",
            isSizeSettable: true,
            hasCloseButton: true,
            hasFullScreenButton: true,
            isFullScreenButtonEnabled: false,
            hasZoomButton: true,
            isZoomButtonEnabled: false
        )
        #expect(WindowClassifier.classify(snapshot: settings, config: config) == .float(reason: "cannot-zoom-or-fullscreen"))
    }

    @Test("Floats non-normal WindowServer layers like PiP and overlays")
    func floatsElevatedLayerWindows() {
        let pip = makeSnapshot(windowLayer: 3, title: "Picture in Picture")
        #expect(WindowClassifier.classify(snapshot: pip, config: config) == .float(reason: "non-normal-layer:3"))
    }

    @Test("Floats child windows whose AXParent is another AXWindow")
    func floatsChildWindows() {
        let child = makeSnapshot(parentIsWindow: true)
        #expect(WindowClassifier.classify(snapshot: child, config: config) == .float(reason: "child-of-window"))
    }

    @Test("Floats windows previously cached as maxSize-constrained")
    func floatsCachedConstrainedWindow() {
        let snap = makeSnapshot(windowID: 777)
        let result = WindowClassifier.classify(
            snapshot: snap,
            config: config,
            constrainedWindowIDs: [777]
        )
        #expect(result == .float(reason: "cached-constrained-size"))
    }

    @Test("Layer 3 expansion readback accepts cell-snapped terminals and rejects capped Settings modals")
    func expansionReadbackCheck() {
        let target = CGRect(x: 20, y: 58, width: 1472, height: 904)
        let terminal = CGRect(x: 20, y: 58, width: 1464, height: 896)
        let settingsModal = CGRect(x: 20, y: 58, width: 720, height: 904)

        #expect(WindowClassifier.didExpandSufficiently(actualFrame: terminal, targetFrame: target, minExpansionRatio: 0.85))
        #expect(!WindowClassifier.didExpandSufficiently(actualFrame: settingsModal, targetFrame: target, minExpansionRatio: 0.85))
    }

    @Test("Respects user windowRules and app overrides")
    func respectsUserOverrides() {
        var custom = SoloConfig.default
        custom.windowRules = [
            WindowRule(bundleId: "com.example.app", titleContains: "Inspector", action: .float),
            WindowRule(bundleId: "com.example.custom", subrole: "AXUnknown", action: .manage)
        ]

        let inspector = makeSnapshot(bundleId: "com.example.app", title: "Element Inspector")
        #expect(WindowClassifier.classify(snapshot: inspector, config: custom) == .float(reason: "window-rule"))

        let forcedManage = makeSnapshot(bundleId: "com.example.custom", subrole: "AXUnknown")
        #expect(WindowClassifier.classify(snapshot: forcedManage, config: custom) == .manage(reason: "window-rule"))
    }
}

@Suite("Geometry and DisplayProfiles")
struct GeometryAndConfigTests {
    @Test("Converts Cocoa frames to Quartz top-left coordinates across multi-monitor layouts")
    func cocoaToQuartzConversion() {
        let primaryHeight: CGFloat = 982
        // Built-in 14" display with 38pt menu bar and hidden dock
        let visibleCocoa = CGRect(x: 0, y: 0, width: 1512, height: 944)
        let visibleQuartz = DisplayGeometry.cocoaToQuartz(visibleCocoa, primaryScreenHeight: primaryHeight)
        #expect(visibleQuartz == CGRect(x: 0, y: 38, width: 1512, height: 944))

        let display = DisplayGeometry(
            name: "Built-in Retina Display",
            frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
            visibleFrame: visibleQuartz
        )
        let padded = display.paddedFrame(padding: Padding(top: 20, right: 20, bottom: 20, left: 20))
        #expect(padded == CGRect(x: 20, y: 58, width: 1472, height: 904))

        // External display stacked above primary
        let externalVisibleCocoa = CGRect(x: 0, y: 982, width: 2560, height: 1415)
        let externalVisibleQuartz = DisplayGeometry.cocoaToQuartz(externalVisibleCocoa, primaryScreenHeight: primaryHeight)
        #expect(externalVisibleQuartz == CGRect(x: 0, y: -1415, width: 2560, height: 1415))
    }

    @Test("Resolves most specific display profile by screen width and name")
    func displayProfileResolution() {
        let cfg = SoloConfig(
            displayProfiles: [
                DisplayProfile(name: "laptop", minWidth: 0, padding: Padding(top: 20, right: 20, bottom: 20, left: 20), hideOtherApps: true),
                DisplayProfile(name: "ultrawide", minWidth: 2560, padding: Padding(top: 32, right: 80, bottom: 32, left: 80), hideOtherApps: false),
                DisplayProfile(name: "studio", minWidth: 2000, displayNameContains: "Studio Display", padding: Padding(top: 24, right: 24, bottom: 24, left: 24), hideOtherApps: true)
            ]
        )

        let laptop = cfg.resolvedRules(forScreenWidth: 1512, displayName: "Built-in Retina Display")
        #expect(laptop.profileName == "laptop")
        #expect(laptop.padding == Padding(top: 20, right: 20, bottom: 20, left: 20))
        #expect(laptop.hideOtherApps == true)

        let ultrawide = cfg.resolvedRules(forScreenWidth: 3440, displayName: "LG UltraWide")
        #expect(ultrawide.profileName == "ultrawide")
        #expect(ultrawide.padding == Padding(top: 32, right: 80, bottom: 32, left: 80))
        #expect(ultrawide.hideOtherApps == false)

        let studio = cfg.resolvedRules(forScreenWidth: 2560, displayName: "Apple Studio Display")
        #expect(studio.profileName == "studio")
        #expect(studio.hideOtherApps == true)
    }

    @Test("Decodes partial JSON configs cleanly with defaults")
    func partialConfigDecoding() throws {
        let json = """
        {
          "padding": { "top": 16, "right": 16, "bottom": 16, "left": 16 }
        }
        """
        let decoded = try JSONDecoder().decode(SoloConfig.self, from: Data(json.utf8))
        #expect(decoded.enabled == true)
        #expect(decoded.padding == Padding(top: 16, right: 16, bottom: 16, left: 16))
        #expect(decoded.hideOtherApps == true)
        #expect(decoded.minExpansionRatio == 0.85)
        #expect(!decoded.ignoreApps.isEmpty)

        // Default display profile must inherit top-level padding rather than overriding it.
        let resolved = decoded.resolvedRules(forScreenWidth: 1512, displayName: "Built-in Retina Display")
        #expect(resolved.padding == Padding(uniform: 16))
    }

    @Test("Parses uniform, 2-value, and 4-value padding strings and clamps adjustments")
    func paddingParsingAndAdjustment() {
        #expect(Padding.parse("24") == Padding(uniform: 24))
        #expect(Padding.parse("16 28") == Padding(top: 16, right: 28, bottom: 16, left: 28))
        #expect(Padding.parse("10, 20, 30, 40") == Padding(top: 10, right: 20, bottom: 30, left: 40))
        #expect(Padding.parse("-5") == nil)
        #expect(Padding.parse("10 20 30") == nil)
        #expect(Padding.parse("abc") == nil)

        #expect(Padding(uniform: 2).adjusted(by: -4) == Padding(uniform: 0))
        #expect(Padding(uniform: 16).adjusted(by: 4) == Padding(uniform: 20))
        #expect(Padding(uniform: 20).shortLabel == "20 pt")
        #expect(Padding(top: 12, right: 20, bottom: 16, left: 20).shortLabel == "12/20/16/20")
    }
}
