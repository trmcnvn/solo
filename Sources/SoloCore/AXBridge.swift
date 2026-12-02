import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

// Standard private macOS Accessibility function used by AeroSpace/yabai/Hammerspoon to get CGWindowID.
@_silgen_name("_AXUIElementGetWindow")
private func _AXUIElementGetWindow(_ element: AXUIElement, _ windowID: UnsafeMutablePointer<CGWindowID>) -> AXError

public struct CGWindowMetadata: Sendable {
    public let windowID: CGWindowID
    public let ownerPID: pid_t
    public let layer: Int
    public let bounds: CGRect
    public let isOnScreen: Bool
    public let alpha: Double
}

@MainActor
public enum AXBridge {
    public static func isAccessibilityTrusted(prompt: Bool) -> Bool {
        if prompt {
            let key = "AXTrustedCheckOptionPrompt" as CFString
            let options = [key: true] as CFDictionary
            return AXIsProcessTrustedWithOptions(options)
        }
        return AXIsProcessTrusted()
    }

    public static func windowID(for element: AXUIElement) -> CGWindowID? {
        var wid: CGWindowID = 0
        let err = _AXUIElementGetWindow(element, &wid)
        return (err == .success && wid != 0) ? wid : nil
    }

    /// Snapshot WindowServer metadata for all windows (or only on-screen windows).
    public static func cgWindowTable(onScreenOnly: Bool = false) -> [CGWindowID: CGWindowMetadata] {
        let options: CGWindowListOption = onScreenOnly
            ? [.optionOnScreenOnly, .excludeDesktopElements]
            : [.excludeDesktopElements]
        guard let list = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
            return [:]
        }

        var result: [CGWindowID: CGWindowMetadata] = [:]
        result.reserveCapacity(list.count)

        for info in list {
            guard let widNum = info[kCGWindowNumber as String] as? NSNumber,
                  let pidNum = info[kCGWindowOwnerPID as String] as? NSNumber,
                  let layerNum = info[kCGWindowLayer as String] as? NSNumber
            else { continue }

            let boundsDict = info[kCGWindowBounds as String] as? NSDictionary
            let bounds = boundsDict.flatMap { CGRect(dictionaryRepresentation: $0) } ?? .zero
            let isOnScreen = (info[kCGWindowIsOnscreen as String] as? NSNumber)?.boolValue ?? false
            let alpha = (info[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1.0

            let wid = CGWindowID(widNum.uint32Value)
            result[wid] = CGWindowMetadata(
                windowID: wid,
                ownerPID: pid_t(pidNum.int32Value),
                layer: layerNum.intValue,
                bounds: bounds,
                isOnScreen: isOnScreen,
                alpha: alpha
            )
        }
        return result
    }

    /// Return the set of PIDs that currently have at least one visible layer-0 window on screen.
    public static func pidsWithVisibleNormalWindows() -> Set<pid_t> {
        let table = cgWindowTable(onScreenOnly: true)
        var pids: Set<pid_t> = []
        for meta in table.values {
            if meta.layer == 0 && meta.alpha > 0 && meta.bounds.width >= 1 && meta.bounds.height >= 1 {
                pids.insert(meta.ownerPID)
            }
        }
        return pids
    }

    public static func appElement(for pid: pid_t) -> AXUIElement {
        AXUIElementCreateApplication(pid)
    }

    public static func focusedWindow(for appElement: AXUIElement) -> AXUIElement? {
        if let focused = copyElementAttribute(appElement, kAXFocusedWindowAttribute) {
            return focused
        }
        if let main = copyElementAttribute(appElement, kAXMainWindowAttribute) {
            return main
        }
        return nil
    }

    public static func windows(for appElement: AXUIElement) -> [AXUIElement] {
        var value: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(appElement, kAXWindowsAttribute as CFString, &value)
        guard err == .success, let list = value as? [AXUIElement] else { return [] }
        return list
    }

    public static func frame(of window: AXUIElement) -> CGRect? {
        guard let pos = copyPointAttribute(window, kAXPositionAttribute),
              let size = copySizeAttribute(window, kAXSizeAttribute)
        else { return nil }
        return CGRect(origin: pos, size: size)
    }

    public static func snapshot(
        window: AXUIElement,
        app: NSRunningApplication,
        cgTable: [CGWindowID: CGWindowMetadata]
    ) -> WindowSnapshot {
        let wid = windowID(for: window)
        let cgMeta = wid.flatMap { cgTable[$0] }

        let role = copyStringAttribute(window, kAXRoleAttribute)
        let subrole = copyStringAttribute(window, kAXSubroleAttribute)
        let title = copyStringAttribute(window, kAXTitleAttribute)
        let isModal = copyBoolAttribute(window, kAXModalAttribute) ?? false
        let isFullScreen = copyBoolAttribute(window, "AXFullScreen") ?? false
        let isMinimized = copyBoolAttribute(window, kAXMinimizedAttribute) ?? false
        let isMain = copyBoolAttribute(window, kAXMainAttribute) ?? false

        var parentIsWindow = false
        if let parent = copyElementAttribute(window, kAXParentAttribute),
           copyStringAttribute(parent, kAXRoleAttribute) == kAXWindowRole {
            parentIsWindow = true
        }

        let isSizeSettable = isAttributeSettable(window, kAXSizeAttribute)
        let isPositionSettable = isAttributeSettable(window, kAXPositionAttribute)

        let closeBtn = copyElementAttribute(window, kAXCloseButtonAttribute)
        let fullScreenBtn = copyElementAttribute(window, "AXFullScreenButton")
        let zoomBtn = copyElementAttribute(window, kAXZoomButtonAttribute)

        let fsEnabled = fullScreenBtn.flatMap { copyBoolAttribute($0, kAXEnabledAttribute) }
        let zoomEnabled = zoomBtn.flatMap { copyBoolAttribute($0, kAXEnabledAttribute) }

        let currentFrame = frame(of: window) ?? cgMeta?.bounds

        return WindowSnapshot(
            pid: app.processIdentifier,
            bundleId: app.bundleIdentifier,
            appName: app.localizedName,
            activationPolicy: AppActivationPolicyKind(app.activationPolicy),
            windowID: wid,
            windowLayer: cgMeta?.layer,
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
            hasCloseButton: closeBtn != nil,
            hasFullScreenButton: fullScreenBtn != nil,
            isFullScreenButtonEnabled: fsEnabled,
            hasZoomButton: zoomBtn != nil,
            isZoomButtonEnabled: zoomEnabled,
            frame: currentFrame
        )
    }

    /// Apply `target` frame to `window`, temporarily disabling `AXEnhancedUserInterface` to avoid
    /// sluggish/broken Electron & Chromium animations, then return the read-back actual frame.
    @discardableResult
    public static func applyFrame(_ target: CGRect, to window: AXUIElement, appElement: AXUIElement) -> CGRect? {
        let enhancedAttr = "AXEnhancedUserInterface" as CFString
        let wasEnhanced = copyBoolAttribute(appElement, "AXEnhancedUserInterface") == true
        if wasEnhanced {
            AXUIElementSetAttributeValue(appElement, enhancedAttr, kCFBooleanFalse)
        }
        defer {
            if wasEnhanced {
                AXUIElementSetAttributeValue(appElement, enhancedAttr, kCFBooleanTrue)
            }
        }

        // Set size -> position -> size so macOS doesn't clamp width/height against the old origin
        // or clamp origin against the old size when crossing displays.
        setSize(target.size, on: window)
        setPosition(target.origin, on: window)
        setSize(target.size, on: window)
        setPosition(target.origin, on: window)

        return frame(of: window)
    }

    // MARK: - Low-level AX attribute helpers

    private static func copyStringAttribute(_ element: AXUIElement, _ attribute: String) -> String? {
        var value: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        guard err == .success else { return nil }
        return value as? String
    }

    private static func copyBoolAttribute(_ element: AXUIElement, _ attribute: String) -> Bool? {
        var value: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        guard err == .success else { return nil }
        if let num = value as? NSNumber {
            return num.boolValue
        }
        return nil
    }

    private static func copyElementAttribute(_ element: AXUIElement, _ attribute: String) -> AXUIElement? {
        var value: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        guard err == .success, let ref = value else { return nil }
        guard CFGetTypeID(ref) == AXUIElementGetTypeID() else { return nil }
        return unsafeDowncast(ref, to: AXUIElement.self)
    }

    private static func copyPointAttribute(_ element: AXUIElement, _ attribute: String) -> CGPoint? {
        var value: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        guard err == .success, let ref = value, CFGetTypeID(ref) == AXValueGetTypeID() else { return nil }
        let axVal = unsafeDowncast(ref, to: AXValue.self)
        var pt = CGPoint.zero
        return AXValueGetValue(axVal, .cgPoint, &pt) ? pt : nil
    }

    private static func copySizeAttribute(_ element: AXUIElement, _ attribute: String) -> CGSize? {
        var value: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        guard err == .success, let ref = value, CFGetTypeID(ref) == AXValueGetTypeID() else { return nil }
        let axVal = unsafeDowncast(ref, to: AXValue.self)
        var sz = CGSize.zero
        return AXValueGetValue(axVal, .cgSize, &sz) ? sz : nil
    }

    private static func isAttributeSettable(_ element: AXUIElement, _ attribute: String) -> Bool {
        var settable = DarwinBoolean(false)
        let err = AXUIElementIsAttributeSettable(element, attribute as CFString, &settable)
        return err == .success && settable.boolValue
    }

    @discardableResult
    private static func setPosition(_ point: CGPoint, on element: AXUIElement) -> Bool {
        var pt = point
        guard let axVal = AXValueCreate(.cgPoint, &pt) else { return false }
        return AXUIElementSetAttributeValue(element, kAXPositionAttribute as CFString, axVal) == .success
    }

    @discardableResult
    private static func setSize(_ size: CGSize, on element: AXUIElement) -> Bool {
        var sz = size
        guard let axVal = AXValueCreate(.cgSize, &sz) else { return false }
        return AXUIElementSetAttributeValue(element, kAXSizeAttribute as CFString, axVal) == .success
    }
}

/// Wraps a per-application AXObserver on the Main RunLoop.
@MainActor
public final class AXAppObserver {
    public typealias Handler = @MainActor (_ pid: pid_t, _ notification: String, _ element: AXUIElement) -> Void

    public let pid: pid_t
    private var observer: AXObserver?
    private let appElement: AXUIElement
    private let handler: Handler
    private static let observedNotifications: [String] = [
        kAXFocusedWindowChangedNotification,
        kAXMainWindowChangedNotification,
        kAXWindowCreatedNotification,
        kAXUIElementDestroyedNotification
    ]

    public init?(pid: pid_t, handler: @escaping Handler) {
        self.pid = pid
        self.appElement = AXUIElementCreateApplication(pid)
        self.handler = handler

        var obs: AXObserver?
        let callback: AXObserverCallback = { _, element, notification, refcon in
            guard let refcon else { return }
            let instance = Unmanaged<AXAppObserver>.fromOpaque(refcon).takeUnretainedValue()
            let notifName = notification as String
            // AXObserver runs on the Main RunLoop where it was scheduled.
            MainActor.assumeIsolated {
                instance.handler(instance.pid, notifName, element)
            }
        }

        let err = AXObserverCreate(pid, callback, &obs)
        guard err == .success, let obs else { return nil }
        self.observer = obs

        let refcon = Unmanaged.passUnretained(self).toOpaque()
        for name in Self.observedNotifications {
            AXObserverAddNotification(obs, appElement, name as CFString, refcon)
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(obs), .defaultMode)
    }

    public func stop() {
        guard let obs = observer else { return }
        for name in Self.observedNotifications {
            AXObserverRemoveNotification(obs, appElement, name as CFString)
        }
        CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(obs), .defaultMode)
        observer = nil
    }

    deinit {
        // Callers must call stop() on MainActor before releasing.
    }
}
