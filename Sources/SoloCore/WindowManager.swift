import AppKit
import CoreGraphics
import Foundation

@MainActor
public final class WindowManager {
    public private(set) var config: SoloConfig
    public private(set) var configError: String?
    public private(set) var isPaused: Bool = false
    public private(set) var activePrimaryPID: pid_t?
    public private(set) var lastInspection: WindowInspection?

    public var onStateChanged: (() -> Void)?

    private var constrainedWindowIDs: Set<CGWindowID> = []
    private var observers: [pid_t: AXAppObserver] = [:]
    private var workspaceTokens: [NSObjectProtocol] = []
    private var screenObserverToken: NSObjectProtocol?
    private var configWatcher: DispatchSourceFileSystemObject?
    private var configWatcherFD: Int32 = -1
    private var isStarted: Bool = false
    private var isApplyingLayout: Bool = false
    private var pendingActivationRetry: Task<Void, Never>?
    private var accessibilityPollTimer: Timer?
    private var lastLoggedSignature: String = ""

    public init() {
        let loaded = ConfigStore.loadOrCreate()
        self.config = loaded.config
        self.configError = loaded.error
        self.isPaused = !loaded.config.enabled
    }

    public var isEffectivelyActive: Bool {
        !isPaused && AXBridge.isAccessibilityTrusted(prompt: false)
    }

    public func start() {
        guard !isStarted else { return }
        isStarted = true
        SoloLogger.shared.log("Solo starting (config=\(ConfigStore.configFileURL.path), enabled=\(!isPaused))")

        startWorkspaceSubscriptions()
        startConfigWatcher()

        if AXBridge.isAccessibilityTrusted(prompt: true) {
            attachObserversToAllRegularApps()
            refitFrontmostApp(reason: "startup")
        } else {
            SoloLogger.shared.log("Accessibility permission not yet granted; waiting for trust")
            startAccessibilityTrustPolling()
        }
        onStateChanged?()
    }

    public func stop() {
        guard isStarted else { return }
        isStarted = false
        pendingActivationRetry?.cancel()
        pendingActivationRetry = nil
        accessibilityPollTimer?.invalidate()
        accessibilityPollTimer = nil

        let wsCenter = NSWorkspace.shared.notificationCenter
        for token in workspaceTokens {
            wsCenter.removeObserver(token)
        }
        workspaceTokens.removeAll()

        if let token = screenObserverToken {
            NotificationCenter.default.removeObserver(token)
            screenObserverToken = nil
        }

        for obs in observers.values {
            obs.stop()
        }
        observers.removeAll()

        stopConfigWatcher()
        SoloLogger.shared.log("Solo stopped")
    }

    public func togglePaused() {
        isPaused.toggle()
        SoloLogger.shared.log("Solo \(isPaused ? "paused" : "resumed")")
        if !isPaused {
            refitFrontmostApp(reason: "resume")
        }
        onStateChanged?()
    }

    public func setPaused(_ paused: Bool) {
        guard isPaused != paused else { return }
        togglePaused()
    }

    public func reloadConfig() {
        let loaded = ConfigStore.loadOrCreate()
        self.config = loaded.config
        self.configError = loaded.error
        if let err = loaded.error {
            SoloLogger.shared.log("Config reload error: \(err)")
        } else {
            SoloLogger.shared.log("Config reloaded cleanly")
            // Clear constrained cache on config reload in case user changed minExpansionRatio or rules.
            constrainedWindowIDs.removeAll()
        }
        if !isPaused {
            refitFrontmostApp(reason: "config-reload")
        }
        onStateChanged?()
    }

    public func addAppOverride(bundleId: String, mode: WindowRuleAction) {
        var updated = config
        updated.floatApps.removeAll { $0.caseInsensitiveCompare(bundleId) == .orderedSame }
        updated.manageApps.removeAll { $0.caseInsensitiveCompare(bundleId) == .orderedSame }
        updated.ignoreApps.removeAll { $0.caseInsensitiveCompare(bundleId) == .orderedSame }

        switch mode {
        case .float:
            updated.floatApps.append(bundleId)
        case .manage:
            updated.manageApps.append(bundleId)
        case .ignore:
            updated.ignoreApps.append(bundleId)
        }

        do {
            try ConfigStore.save(updated)
            self.config = updated
            self.configError = nil
            constrainedWindowIDs.removeAll()
            SoloLogger.shared.log("Updated override for \(bundleId) -> \(mode.rawValue)")
            if !isPaused {
                refitFrontmostApp(reason: "override-\(mode.rawValue)")
            }
            onStateChanged?()
        } catch {
            self.configError = "Failed to save config: \(error.localizedDescription)"
            SoloLogger.shared.log(self.configError!)
            onStateChanged?()
        }
    }

    public func clearAppOverride(bundleId: String) {
        var updated = config
        updated.floatApps.removeAll { $0.caseInsensitiveCompare(bundleId) == .orderedSame }
        updated.manageApps.removeAll { $0.caseInsensitiveCompare(bundleId) == .orderedSame }
        updated.ignoreApps.removeAll { $0.caseInsensitiveCompare(bundleId) == .orderedSame }

        do {
            try ConfigStore.save(updated)
            self.config = updated
            self.configError = nil
            constrainedWindowIDs.removeAll()
            SoloLogger.shared.log("Cleared override for \(bundleId)")
            if !isPaused {
                refitFrontmostApp(reason: "clear-override")
            }
            onStateChanged?()
        } catch {
            self.configError = "Failed to save config: \(error.localizedDescription)"
            onStateChanged?()
        }
    }

    private func activeDisplay() -> DisplayGeometry? {
        let displays = DisplayGeometry.currentDisplays()
        if let front = NSWorkspace.shared.frontmostApplication,
           AXBridge.isAccessibilityTrusted(prompt: false),
           let win = AXBridge.focusedWindow(for: AXBridge.appElement(for: front.processIdentifier)),
           let frame = AXBridge.frame(of: win) {
            return DisplayGeometry.bestDisplay(for: frame, in: displays)
        }
        return displays.first
    }

    public func currentEffectivePadding() -> Padding {
        guard let display = activeDisplay() else { return config.padding }
        return config.resolvedRules(
            forScreenWidth: Double(display.frame.width),
            displayName: display.name
        ).padding
    }

    public func setPadding(_ padding: Padding) {
        var updated = config
        updated.padding = padding

        // Clear any legacy explicit padding on the "default" profile so top-level padding wins cleanly.
        for idx in updated.displayProfiles.indices where updated.displayProfiles[idx].name == "default" {
            updated.displayProfiles[idx].padding = nil
        }

        // If the current display matches a custom non-default profile that explicitly overrides padding,
        // update that profile's padding too so menu-bar adjustments apply immediately.
        if let display = activeDisplay() {
            let resolved = updated.resolvedRules(
                forScreenWidth: Double(display.frame.width),
                displayName: display.name
            )
            if resolved.profileName != "default",
               let idx = updated.displayProfiles.firstIndex(where: { $0.name == resolved.profileName }),
               updated.displayProfiles[idx].padding != nil {
                updated.displayProfiles[idx].padding = padding
            }
        }

        do {
            try ConfigStore.save(updated)
            self.config = updated
            self.configError = nil
            constrainedWindowIDs.removeAll()
            SoloLogger.shared.log("Updated padding -> \(padding.shortLabel)")
            if !isPaused {
                refitFrontmostApp(reason: "padding-changed")
            }
            onStateChanged?()
        } catch {
            self.configError = "Failed to save config: \(error.localizedDescription)"
            SoloLogger.shared.log(self.configError!)
            onStateChanged?()
        }
    }

    public func adjustPadding(by delta: Double) {
        let next = currentEffectivePadding().adjusted(by: delta)
        setPadding(next)
    }

    public func refitFrontmostApp(reason: String = "manual") {
        guard let front = NSWorkspace.shared.frontmostApplication else { return }
        handleAppFocus(app: front, triggerWindow: nil, reason: reason, allowRetry: true)
    }

    public func inspectFocusedWindow() -> WindowInspection? {
        guard AXBridge.isAccessibilityTrusted(prompt: false),
              let front = NSWorkspace.shared.frontmostApplication
        else { return nil }

        let appEl = AXBridge.appElement(for: front.processIdentifier)
        guard let win = AXBridge.focusedWindow(for: appEl) ?? AXBridge.windows(for: appEl).first else {
            return nil
        }

        let cgTable = AXBridge.cgWindowTable(onScreenOnly: false)
        let snap = AXBridge.snapshot(window: win, app: front, cgTable: cgTable)
        let cls = WindowClassifier.classify(
            snapshot: snap,
            config: config,
            constrainedWindowIDs: constrainedWindowIDs
        )
        let inspection = WindowInspection(snapshot: snap, classification: cls)
        self.lastInspection = inspection
        return inspection
    }

    public func inspectAllVisibleWindows() -> [WindowInspection] {
        guard AXBridge.isAccessibilityTrusted(prompt: false) else { return [] }
        let cgTable = AXBridge.cgWindowTable(onScreenOnly: false)
        var results: [WindowInspection] = []

        for app in NSWorkspace.shared.runningApplications {
            if app.isTerminated { continue }
            let appEl = AXBridge.appElement(for: app.processIdentifier)
            let windows = AXBridge.windows(for: appEl)
            for win in windows {
                let snap = AXBridge.snapshot(window: win, app: app, cgTable: cgTable)
                let cls = WindowClassifier.classify(
                    snapshot: snap,
                    config: config,
                    constrainedWindowIDs: constrainedWindowIDs
                )
                results.append(WindowInspection(snapshot: snap, classification: cls))
            }
        }
        return results
    }

    // MARK: - Core Event Handling

    private func handleAppFocus(
        app: NSRunningApplication,
        triggerWindow: AXUIElement?,
        reason: String,
        allowRetry: Bool
    ) {
        guard !isApplyingLayout else { return }
        guard !isPaused else { return }
        guard AXBridge.isAccessibilityTrusted(prompt: false) else { return }
        guard !app.isTerminated else { return }

        let pid = app.processIdentifier
        if pid == ProcessInfo.processInfo.processIdentifier { return }

        // Layer 1 fast app gate before touching AX.
        if app.activationPolicy != .regular {
            logOnce("ignore:\(pid):policy:\(app.activationPolicy.rawValue)",
                    "Ignored non-regular app \(app.localizedName ?? "?") (\(app.bundleIdentifier ?? "nil")) [\(reason)]")
            return
        }
        if config.isIgnoredApp(bundleId: app.bundleIdentifier) {
            logOnce("ignore:\(pid):config",
                    "Ignored configured app \(app.localizedName ?? "?") (\(app.bundleIdentifier ?? "nil")) [\(reason)]")
            return
        }

        ensureObserver(for: app)

        let appEl = AXBridge.appElement(for: pid)
        guard let focusedWin = triggerWindow ?? AXBridge.focusedWindow(for: appEl) else {
            // App may still be unhiding or initializing its first window; retry once briefly.
            if allowRetry {
                scheduleActivationRetry(for: pid, reason: reason)
            }
            return
        }

        let cgTable = AXBridge.cgWindowTable(onScreenOnly: false)
        let focusedSnap = AXBridge.snapshot(window: focusedWin, app: app, cgTable: cgTable)
        let focusedClass = WindowClassifier.classify(
            snapshot: focusedSnap,
            config: config,
            constrainedWindowIDs: constrainedWindowIDs
        )

        self.lastInspection = WindowInspection(snapshot: focusedSnap, classification: focusedClass)

        switch focusedClass {
        case .ignore(let why):
            logOnce("ignore:\(pid):\(focusedSnap.windowID ?? 0):\(why)",
                    "Ignored window '\(focusedSnap.title ?? "")' of \(focusedSnap.appName ?? "?") (\(why)) [\(reason)]")
            onStateChanged?()
            return

        case .float(let why):
            // Leave popups, updaters, 1Password prompts, and Settings modals completely untouched
            // AND keep the currently focused primary app visible behind them!
            logOnce("float:\(pid):\(focusedSnap.windowID ?? 0):\(why)",
                    "Floating window '\(focusedSnap.title ?? "")' of \(focusedSnap.appName ?? "?") (\(why)) — keeping background app visible [\(reason)]")
            onStateChanged?()
            return

        case .manage(let why):
            let displays = DisplayGeometry.currentDisplays()
            guard let primaryDisplay = DisplayGeometry.bestDisplay(for: focusedSnap.frame, in: displays) else {
                return
            }

            let rules = config.resolvedRules(
                forScreenWidth: Double(primaryDisplay.frame.width),
                displayName: primaryDisplay.name
            )
            guard rules.enabled else {
                logOnce("profile-disabled:\(primaryDisplay.name)",
                        "Display profile '\(rules.profileName)' disabled on \(primaryDisplay.name)")
                return
            }

            isApplyingLayout = true
            defer { isApplyingLayout = false }

            // Fit the focused window with Layer 3 expansion-readback protection.
            let focusedResult = fitWindowIfExpandable(
                window: focusedWin,
                snapshot: focusedSnap,
                appElement: appEl,
                displays: displays
            )

            switch focusedResult {
            case .constrainedFloat:
                // Window refused to expand (e.g. maxSize-capped Settings modal).
                // It has been rolled back and cached as floating; do NOT hide the underlying app!
                let updatedClass = WindowClassification.float(reason: "constrained-size-rollback")
                self.lastInspection = WindowInspection(snapshot: focusedSnap, classification: updatedClass)
                onStateChanged?()
                return

            case .managed, .unchanged:
                break
            }

            // Focused window is genuinely managed!
            activePrimaryPID = pid
            logOnce("manage:\(pid):\(focusedSnap.windowID ?? 0):\(why)",
                    "Managed '\(focusedSnap.title ?? "")' of \(focusedSnap.appName ?? "?") (\(why), profile=\(rules.profileName)) [\(reason)]")

            // Pad-maximize all other standard windows of the focused app so none peek out behind it.
            if config.padAllStandardWindowsOfFocusedApp {
                let allWindows = AXBridge.windows(for: appEl)
                for win in allWindows {
                    let wid = AXBridge.windowID(for: win)
                    if let wid, wid == focusedSnap.windowID { continue }
                    let snap = AXBridge.snapshot(window: win, app: app, cgTable: cgTable)
                    let cls = WindowClassifier.classify(
                        snapshot: snap,
                        config: config,
                        constrainedWindowIDs: constrainedWindowIDs
                    )
                    if cls.isManaged {
                        _ = fitWindowIfExpandable(
                            window: win,
                            snapshot: snap,
                            appElement: appEl,
                            displays: displays
                        )
                    }
                }
            }

            // Hide all other visible regular apps so nothing bleeds through glass chrome.
            if rules.hideOtherApps {
                hideOtherRegularApps(except: pid)
            }

            onStateChanged?()
        }
    }

    private enum FitOutcome {
        case unchanged
        case managed
        case constrainedFloat
    }

    private func fitWindowIfExpandable(
        window: AXUIElement,
        snapshot: WindowSnapshot,
        appElement: AXUIElement,
        displays: [DisplayGeometry]
    ) -> FitOutcome {
        guard let display = DisplayGeometry.bestDisplay(for: snapshot.frame, in: displays) else {
            return .unchanged
        }
        let rules = config.resolvedRules(
            forScreenWidth: Double(display.frame.width),
            displayName: display.name
        )
        guard rules.enabled else { return .unchanged }

        let target = display.paddedFrame(padding: rules.padding)
        let original = snapshot.frame ?? AXBridge.frame(of: window)

        if let original, DisplayGeometry.isWithinTolerance(original, target: target, tolerance: 2.0) {
            return .unchanged
        }

        let actual = AXBridge.applyFrame(target, to: window, appElement: appElement)

        // Layer 3: Readback verification — if the window refused to expand to at least minExpansionRatio
        // of the padded frame, treat it as a maxSize-constrained dialog/Settings window and restore it.
        if let actual, !WindowClassifier.didExpandSufficiently(
            actualFrame: actual,
            targetFrame: target,
            minExpansionRatio: config.minExpansionRatio
        ) {
            if let wid = snapshot.windowID {
                constrainedWindowIDs.insert(wid)
            }
            let restoreTarget: CGRect
            if let original, original.width >= 80, original.height >= 60 {
                restoreTarget = original
            } else {
                restoreTarget = display.centeredFrame(forSize: actual.size)
            }
            _ = AXBridge.applyFrame(restoreTarget, to: window, appElement: appElement)
            SoloLogger.shared.log(
                "Window '\(snapshot.title ?? "")' of \(snapshot.appName ?? "?") (wid=\(snapshot.windowID ?? 0)) " +
                "only expanded to \(Int(actual.width))x\(Int(actual.height)) vs target \(Int(target.width))x\(Int(target.height)); " +
                "rolled back and cached as floating"
            )
            return .constrainedFloat
        }

        return .managed
    }

    private func hideOtherRegularApps(except focusedPID: pid_t) {
        let selfPID = ProcessInfo.processInfo.processIdentifier
        let visiblePIDs = AXBridge.pidsWithVisibleNormalWindows()

        for app in NSWorkspace.shared.runningApplications {
            let pid = app.processIdentifier
            if pid == focusedPID || pid == selfPID { continue }
            if app.isTerminated || app.isHidden { continue }
            if app.activationPolicy != .regular { continue }
            if config.isIgnoredApp(bundleId: app.bundleIdentifier) { continue }
            if config.isFloatApp(bundleId: app.bundleIdentifier) { continue }

            // Only hide apps that currently have an on-screen normal-layer window (avoids hiding
            // windowless apps like Finder desktop or triggering unnecessary AX wakeups).
            guard visiblePIDs.contains(pid) else { continue }

            app.hide()
        }
    }

    private func scheduleActivationRetry(for pid: pid_t, reason: String) {
        pendingActivationRetry?.cancel()
        pendingActivationRetry = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(70))
            guard !Task.isCancelled, let self else { return }
            guard let front = NSWorkspace.shared.frontmostApplication,
                  front.processIdentifier == pid
            else { return }
            self.handleAppFocus(app: front, triggerWindow: nil, reason: "\(reason)-retry", allowRetry: false)
        }
    }

    // MARK: - Workspace, Screen & AX Observer Wiring

    private func startWorkspaceSubscriptions() {
        let ws = NSWorkspace.shared.notificationCenter

        workspaceTokens.append(
            ws.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
                let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                MainActor.assumeIsolated {
                    guard let self, let app else { return }
                    self.handleAppFocus(app: app, triggerWindow: nil, reason: "app-activated", allowRetry: true)
                }
            }
        )

        workspaceTokens.append(
            ws.addObserver(forName: NSWorkspace.didUnhideApplicationNotification, object: nil, queue: .main) { [weak self] note in
                let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                MainActor.assumeIsolated {
                    guard let self, let app else { return }
                    if NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier {
                        self.handleAppFocus(app: app, triggerWindow: nil, reason: "app-unhidden", allowRetry: true)
                    }
                }
            }
        )

        workspaceTokens.append(
            ws.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { [weak self] note in
                let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                MainActor.assumeIsolated {
                    guard let self, let app else { return }
                    if app.activationPolicy == .regular {
                        self.ensureObserver(for: app)
                    }
                }
            }
        )

        workspaceTokens.append(
            ws.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] note in
                let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                MainActor.assumeIsolated {
                    guard let self, let app else { return }
                    self.removeObserver(for: app.processIdentifier)
                }
            }
        )

        screenObserverToken = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                SoloLogger.shared.log("Screen parameters changed; refitting frontmost app")
                self.refitFrontmostApp(reason: "screen-changed")
            }
        }
    }

    private func attachObserversToAllRegularApps() {
        for app in NSWorkspace.shared.runningApplications {
            if app.activationPolicy == .regular && !app.isTerminated {
                ensureObserver(for: app)
            }
        }
    }

    private func ensureObserver(for app: NSRunningApplication) {
        let pid = app.processIdentifier
        if pid == ProcessInfo.processInfo.processIdentifier { return }
        if observers[pid] != nil { return }
        guard AXBridge.isAccessibilityTrusted(prompt: false) else { return }

        if let obs = AXAppObserver(pid: pid, handler: { [weak self] notifPID, notification, element in
            self?.handleAXNotification(pid: notifPID, notification: notification, element: element)
        }) {
            observers[pid] = obs
        }
    }

    private func removeObserver(for pid: pid_t) {
        if let obs = observers.removeValue(forKey: pid) {
            obs.stop()
        }
    }

    private func handleAXNotification(pid: pid_t, notification: String, element: AXUIElement) {
        if notification == kAXUIElementDestroyedNotification {
            if let wid = AXBridge.windowID(for: element) {
                constrainedWindowIDs.remove(wid)
            }
            return
        }

        guard let front = NSWorkspace.shared.frontmostApplication,
              front.processIdentifier == pid
        else { return }

        switch notification {
        case kAXFocusedWindowChangedNotification, kAXMainWindowChangedNotification:
            // Prefer authoritative kAXFocusedWindowAttribute so background main-window notifications
            // never override a currently focused modal/dialog.
            handleAppFocus(app: front, triggerWindow: nil, reason: notification, allowRetry: false)
        case kAXWindowCreatedNotification:
            // New windows (including dialogs/Settings/new browser windows) often take ~20ms to
            // finish setting AXSubrole/AXModal/size-settable attributes. Check briefly after creation.
            Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(30))
                guard let self else { return }
                guard let currentFront = NSWorkspace.shared.frontmostApplication,
                      currentFront.processIdentifier == pid
                else { return }
                self.handleAppFocus(app: currentFront, triggerWindow: nil, reason: "window-created", allowRetry: false)
            }
        default:
            break
        }
    }

    private func startAccessibilityTrustPolling() {
        accessibilityPollTimer?.invalidate()
        accessibilityPollTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if AXBridge.isAccessibilityTrusted(prompt: false) {
                    SoloLogger.shared.log("Accessibility permission granted!")
                    self.accessibilityPollTimer?.invalidate()
                    self.accessibilityPollTimer = nil
                    self.attachObserversToAllRegularApps()
                    self.refitFrontmostApp(reason: "ax-granted")
                    self.onStateChanged?()
                }
            }
        }
    }

    // MARK: - Config File Hot-Reload

    private func startConfigWatcher() {
        stopConfigWatcher()
        let url = ConfigStore.configFileURL
        guard FileManager.default.fileExists(atPath: url.path) else { return }

        let fd = open(url.path, O_EVTONLY)
        guard fd >= 0 else { return }
        configWatcherFD = fd

        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .rename, .delete],
            queue: .main
        )
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                let flags = source.data
                self.reloadConfig()
                // Atomic saves (rename/delete) require re-opening the file descriptor.
                if flags.contains(.rename) || flags.contains(.delete) {
                    self.startConfigWatcher()
                }
            }
        }
        source.setCancelHandler {
            close(fd)
        }
        configWatcher = source
        source.resume()
    }

    private func stopConfigWatcher() {
        if let watcher = configWatcher {
            watcher.cancel()
            configWatcher = nil
            configWatcherFD = -1
        }
    }

    private func logOnce(_ signature: String, _ message: String) {
        if signature != lastLoggedSignature {
            lastLoggedSignature = signature
            SoloLogger.shared.log(message)
        }
    }
}
