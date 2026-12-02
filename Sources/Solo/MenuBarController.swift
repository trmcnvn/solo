import AppKit
import ServiceManagement
import SoloCore

@MainActor
final class MenuBarController: NSObject, NSMenuDelegate {
    private let windowManager: WindowManager
    private let statusItem: NSStatusItem
    private let menu = NSMenu()

    private var lastInspectedForMenu: WindowInspection?

    init(windowManager: WindowManager) {
        self.windowManager = windowManager
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        super.init()

        menu.delegate = self
        statusItem.menu = menu

        windowManager.onStateChanged = { [weak self] in
            self?.updateStatusIcon()
        }
        updateStatusIcon()
    }

    func updateStatusIcon() {
        guard let button = statusItem.button else { return }

        let trusted = AXBridge.isAccessibilityTrusted(prompt: false)
        let symbolName: String
        let tooltip: String

        if !trusted {
            symbolName = "exclamationmark.triangle"
            tooltip = "Solo — Accessibility permission required"
        } else if windowManager.isPaused {
            symbolName = "rectangle.dashed"
            tooltip = "Solo — Paused"
        } else {
            symbolName = "rectangle.inset.filled"
            tooltip = "Solo — Active"
        }

        if let image = NSImage(systemSymbolName: symbolName, accessibilityDescription: tooltip) {
            image.isTemplate = true
            button.image = image
            button.title = ""
        } else {
            button.title = windowManager.isPaused ? "S (off)" : "S"
        }
        button.toolTip = tooltip
    }

    func menuWillOpen(_ menu: NSMenu) {
        menu.removeAllItems()
        updateStatusIcon()

        let trusted = AXBridge.isAccessibilityTrusted(prompt: false)

        // Status header
        let statusTitle: String
        if !trusted {
            statusTitle = "Accessibility Permission Required"
        } else if windowManager.isPaused {
            statusTitle = "Solo — Paused"
        } else {
            statusTitle = "Solo — Active"
        }
        let headerItem = NSMenuItem(title: statusTitle, action: nil, keyEquivalent: "")
        headerItem.isEnabled = false
        menu.addItem(headerItem)

        if let err = windowManager.configError {
            let errItem = NSMenuItem(title: "Config Error: \(err)", action: nil, keyEquivalent: "")
            errItem.isEnabled = false
            menu.addItem(errItem)
        }

        if !trusted {
            let grantItem = NSMenuItem(
                title: "Open Accessibility Settings…",
                action: #selector(openAccessibilitySettings),
                keyEquivalent: ""
            )
            grantItem.target = self
            menu.addItem(grantItem)
        }

        menu.addItem(.separator())

        let toggleItem = NSMenuItem(
            title: windowManager.isPaused ? "Resume Solo" : "Pause Solo",
            action: #selector(togglePaused),
            keyEquivalent: "p"
        )
        toggleItem.target = self
        toggleItem.isEnabled = trusted
        menu.addItem(toggleItem)

        let refitItem = NSMenuItem(
            title: "Refit Focused App",
            action: #selector(refitFocusedApp),
            keyEquivalent: "r"
        )
        refitItem.target = self
        refitItem.isEnabled = trusted && !windowManager.isPaused
        menu.addItem(refitItem)

        // Padding submenu
        let currentPadding = windowManager.currentEffectivePadding()
        let paddingMenu = NSMenu()
        let presets: [(String, Double)] = [
            ("0 pt (Flush)", 0),
            ("8 pt", 8),
            ("12 pt", 12),
            ("16 pt", 16),
            ("20 pt", 20),
            ("24 pt", 24),
            ("32 pt", 32)
        ]
        for (label, value) in presets {
            let item = NSMenuItem(
                title: label,
                action: #selector(selectPaddingPreset(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = value
            if currentPadding.isUniform && abs(currentPadding.top - value) < 0.5 {
                item.state = .on
            }
            paddingMenu.addItem(item)
        }

        paddingMenu.addItem(.separator())

        let incItem = NSMenuItem(
            title: "Increase (+4 pt)",
            action: #selector(increasePadding),
            keyEquivalent: ""
        )
        incItem.target = self
        paddingMenu.addItem(incItem)

        let decItem = NSMenuItem(
            title: "Decrease (-4 pt)",
            action: #selector(decreasePadding),
            keyEquivalent: ""
        )
        decItem.target = self
        paddingMenu.addItem(decItem)

        paddingMenu.addItem(.separator())

        let customPaddingItem = NSMenuItem(
            title: "Custom Padding…",
            action: #selector(promptCustomPadding),
            keyEquivalent: ""
        )
        customPaddingItem.target = self
        paddingMenu.addItem(customPaddingItem)

        let paddingRootItem = NSMenuItem(
            title: "Padding (\(currentPadding.shortLabel))",
            action: nil,
            keyEquivalent: ""
        )
        paddingRootItem.submenu = paddingMenu
        menu.addItem(paddingRootItem)

        // Live Focused Window Inspector
        if trusted {
            menu.addItem(.separator())
            let inspection = windowManager.inspectFocusedWindow() ?? windowManager.lastInspection
            self.lastInspectedForMenu = inspection

            if let inspection {
                let snap = inspection.snapshot
                let appLabel = snap.appName ?? snap.bundleId ?? "Unknown App"
                let titleSnippet = (snap.title ?? "").isEmpty
                    ? ""
                    : " — \(String((snap.title ?? "").prefix(36)))"

                let winHeader = NSMenuItem(title: "Focused: \(appLabel)\(titleSnippet)", action: nil, keyEquivalent: "")
                winHeader.isEnabled = false
                menu.addItem(winHeader)

                let decisionItem = NSMenuItem(
                    title: "Decision: \(inspection.classification.kindLabel) (\(inspection.classification.reason))",
                    action: nil,
                    keyEquivalent: ""
                )
                decisionItem.isEnabled = false
                menu.addItem(decisionItem)

                let copyItem = NSMenuItem(
                    title: "Copy Window Diagnostic",
                    action: #selector(copyWindowDiagnostic),
                    keyEquivalent: ""
                )
                copyItem.target = self
                menu.addItem(copyItem)

                if let bundleId = snap.bundleId, !bundleId.isEmpty {
                    let isFloating = windowManager.config.isFloatApp(bundleId: bundleId)
                    let isManaged = windowManager.config.isManageApp(bundleId: bundleId)
                    let isIgnored = windowManager.config.isIgnoredApp(bundleId: bundleId)

                    let floatItem = NSMenuItem(
                        title: "Always Float \"\(appLabel)\"",
                        action: #selector(alwaysFloatInspectedApp),
                        keyEquivalent: ""
                    )
                    floatItem.target = self
                    floatItem.state = isFloating ? .on : .off
                    menu.addItem(floatItem)

                    let manageItem = NSMenuItem(
                        title: "Always Manage \"\(appLabel)\"",
                        action: #selector(alwaysManageInspectedApp),
                        keyEquivalent: ""
                    )
                    manageItem.target = self
                    manageItem.state = isManaged ? .on : .off
                    menu.addItem(manageItem)

                    if isFloating || isManaged || isIgnored {
                        let autoItem = NSMenuItem(
                            title: "Reset \"\(appLabel)\" to Automatic",
                            action: #selector(resetInspectedAppOverride),
                            keyEquivalent: ""
                        )
                        autoItem.target = self
                        menu.addItem(autoItem)
                    }
                }
            } else {
                let noneItem = NSMenuItem(title: "Focused: (no active window)", action: nil, keyEquivalent: "")
                noneItem.isEnabled = false
                menu.addItem(noneItem)
            }
        }

        menu.addItem(.separator())

        // Start at Login (only available when running as a proper .app bundle)
        if Bundle.main.bundleURL.pathExtension == "app" {
            let loginItem = NSMenuItem(
                title: "Start at Login",
                action: #selector(toggleStartAtLogin),
                keyEquivalent: ""
            )
            loginItem.target = self
            loginItem.state = (SMAppService.mainApp.status == .enabled) ? .on : .off
            menu.addItem(loginItem)
        }

        let openConfigItem = NSMenuItem(
            title: "Open Config…",
            action: #selector(openConfig),
            keyEquivalent: ","
        )
        openConfigItem.target = self
        menu.addItem(openConfigItem)

        let reloadConfigItem = NSMenuItem(
            title: "Reload Config",
            action: #selector(reloadConfig),
            keyEquivalent: ""
        )
        reloadConfigItem.target = self
        menu.addItem(reloadConfigItem)

        let openLogItem = NSMenuItem(
            title: "Open Log…",
            action: #selector(openLog),
            keyEquivalent: ""
        )
        openLogItem.target = self
        menu.addItem(openLogItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(
            title: "Quit Solo",
            action: #selector(quitApp),
            keyEquivalent: "q"
        )
        quitItem.target = self
        menu.addItem(quitItem)
    }

    // MARK: - Actions

    @objc private func openAccessibilitySettings() {
        _ = AXBridge.isAccessibilityTrusted(prompt: true)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func togglePaused() {
        windowManager.togglePaused()
    }

    @objc private func refitFocusedApp() {
        windowManager.refitFrontmostApp(reason: "menu-refit")
    }

    @objc private func selectPaddingPreset(_ sender: NSMenuItem) {
        guard let value = sender.representedObject as? Double else { return }
        windowManager.setPadding(Padding(uniform: value))
    }

    @objc private func increasePadding() {
        windowManager.adjustPadding(by: 4)
    }

    @objc private func decreasePadding() {
        windowManager.adjustPadding(by: -4)
    }

    @objc private func promptCustomPadding() {
        let current = windowManager.currentEffectivePadding()
        let alert = NSAlert()
        alert.messageText = "Custom Window Padding"
        alert.informativeText = "Enter points as a single value (e.g. 20), vertical/horizontal (e.g. 16 24), or top right bottom left (e.g. 12 20 16 20)."
        alert.addButton(withTitle: "Apply")
        alert.addButton(withTitle: "Cancel")

        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 220, height: 24))
        field.stringValue = current.isUniform
            ? "\(Int(round(current.top)))"
            : "\(Int(round(current.top))) \(Int(round(current.right))) \(Int(round(current.bottom))) \(Int(round(current.left)))"
        alert.accessoryView = field
        alert.window.initialFirstResponder = field

        NSApp.activate(ignoringOtherApps: true)
        let response = alert.runModal()
        guard response == .alertFirstButtonReturn else { return }

        if let parsed = Padding.parse(field.stringValue) {
            windowManager.setPadding(parsed)
        } else {
            let errAlert = NSAlert()
            errAlert.messageText = "Invalid Padding"
            errAlert.informativeText = "Use 1, 2, or 4 non-negative numbers separated by spaces or commas."
            errAlert.runModal()
        }
    }

    @objc private func copyWindowDiagnostic() {
        guard let inspection = lastInspectedForMenu else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(inspection.formattedSummary(), forType: .string)
    }

    @objc private func alwaysFloatInspectedApp() {
        guard let bundleId = lastInspectedForMenu?.snapshot.bundleId else { return }
        windowManager.addAppOverride(bundleId: bundleId, mode: .float)
    }

    @objc private func alwaysManageInspectedApp() {
        guard let bundleId = lastInspectedForMenu?.snapshot.bundleId else { return }
        windowManager.addAppOverride(bundleId: bundleId, mode: .manage)
    }

    @objc private func resetInspectedAppOverride() {
        guard let bundleId = lastInspectedForMenu?.snapshot.bundleId else { return }
        windowManager.clearAppOverride(bundleId: bundleId)
    }

    @objc private func toggleStartAtLogin() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
                SoloLogger.shared.log("Unregistered Start at Login")
            } else {
                try SMAppService.mainApp.register()
                SoloLogger.shared.log("Registered Start at Login")
            }
        } catch {
            SoloLogger.shared.log("Start at Login toggle failed: \(error.localizedDescription)")
        }
    }

    @objc private func openConfig() {
        _ = ConfigStore.loadOrCreate()
        NSWorkspace.shared.open(ConfigStore.configFileURL)
    }

    @objc private func reloadConfig() {
        windowManager.reloadConfig()
    }

    @objc private func openLog() {
        NSWorkspace.shared.open(SoloLogger.shared.logFileURL)
    }

    @objc private func quitApp() {
        windowManager.stop()
        NSApp.terminate(nil)
    }
}
