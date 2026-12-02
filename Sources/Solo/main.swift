import AppKit
import Foundation
import SoloCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var windowManager: WindowManager?
    private var menuBarController: MenuBarController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let manager = WindowManager()
        let menuBar = MenuBarController(windowManager: manager)
        self.windowManager = manager
        self.menuBarController = menuBar
        manager.start()
    }

    func applicationWillTerminate(_ notification: Notification) {
        windowManager?.stop()
    }
}

@MainActor
private func runCLI(arguments: [String]) -> Int32? {
    if arguments.contains("--help") || arguments.contains("-h") {
        print("""
        Solo — Single-app padded window manager for macOS

        Usage:
          Solo                  Launch the menu bar daemon
          Solo --inspect        Print all currently accessible windows and their classifications
          Solo --inspect-focused Print the currently focused window and its classification
          Solo --config-path    Print the path to Solo's config.json
          Solo --help           Show this help message
        """)
        return 0
    }

    if arguments.contains("--config-path") {
        print(ConfigStore.configFileURL.path)
        return 0
    }

    if arguments.contains("--inspect") || arguments.contains("--inspect-focused") {
        guard AXBridge.isAccessibilityTrusted(prompt: false) else {
            fputs("Error: Accessibility permission is not granted for this process.\n", stderr)
            fputs("Grant Accessibility access to Solo.app (or your terminal) in System Settings -> Privacy & Security -> Accessibility.\n", stderr)
            return 1
        }
        let manager = WindowManager()
        if arguments.contains("--inspect-focused") {
            if let inspection = manager.inspectFocusedWindow() {
                print(inspection.formattedSummary())
            } else {
                print("No focused window detected.")
            }
        } else {
            let all = manager.inspectAllVisibleWindows()
            if all.isEmpty {
                print("No accessible windows found.")
            } else {
                for (idx, item) in all.enumerated() {
                    if idx > 0 { print("---") }
                    print(item.formattedSummary())
                }
            }
        }
        return 0
    }

    return nil
}

@MainActor
private func mainEntry() {
    if let exitCode = runCLI(arguments: CommandLine.arguments) {
        exit(exitCode)
    }

    // Prevent accidental duplicate menu bar instances.
    let myPID = ProcessInfo.processInfo.processIdentifier
    if let bundleId = Bundle.main.bundleIdentifier {
        let existing = NSRunningApplication.runningApplications(withBundleIdentifier: bundleId)
            .filter { $0.processIdentifier != myPID && !$0.isTerminated }
        if !existing.isEmpty {
            fputs("Solo is already running (pid \(existing[0].processIdentifier)).\n", stderr)
            exit(0)
        }
    }

    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let delegate = AppDelegate()
    app.delegate = delegate
    app.run()
}

MainActor.assumeIsolated {
    mainEntry()
}
