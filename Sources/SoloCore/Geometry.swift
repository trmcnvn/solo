import AppKit
import CoreGraphics
import Foundation

/// Display geometry normalized into Quartz top-left coordinates (matching AXUIElement and CGWindow).
public struct DisplayGeometry: Equatable, Sendable {
    public let name: String
    /// Full display frame in Quartz top-left coordinates.
    public let frame: CGRect
    /// Visible usable frame (excluding menu bar and Dock) in Quartz top-left coordinates.
    public let visibleFrame: CGRect

    public init(name: String, frame: CGRect, visibleFrame: CGRect) {
        self.name = name
        self.frame = frame
        self.visibleFrame = visibleFrame
    }

    /// Convert a Cocoa bottom-left rect into Quartz top-left coordinates using primary screen height.
    public static func cocoaToQuartz(_ rect: CGRect, primaryScreenHeight: CGFloat) -> CGRect {
        CGRect(
            x: rect.origin.x,
            y: primaryScreenHeight - (rect.origin.y + rect.size.height),
            width: rect.size.width,
            height: rect.size.height
        )
    }

    /// Snapshot all currently attached macOS displays in Quartz top-left coordinates.
    @MainActor
    public static func currentDisplays() -> [DisplayGeometry] {
        let screens = NSScreen.screens
        guard let primaryHeight = screens.first?.frame.height else { return [] }
        return screens.map { screen in
            DisplayGeometry(
                name: screen.localizedName,
                frame: cocoaToQuartz(screen.frame, primaryScreenHeight: primaryHeight),
                visibleFrame: cocoaToQuartz(screen.visibleFrame, primaryScreenHeight: primaryHeight)
            )
        }
    }

    /// Compute the target padded frame inside this display's visible area.
    public func paddedFrame(padding: Padding) -> CGRect {
        let x = visibleFrame.origin.x + padding.left
        let y = visibleFrame.origin.y + padding.top
        let width = max(100, visibleFrame.width - padding.left - padding.right)
        let height = max(100, visibleFrame.height - padding.top - padding.bottom)
        return CGRect(x: round(x), y: round(y), width: round(width), height: round(height))
    }

    /// Pick the display that best owns `windowFrame` (largest intersection area, then center containment, then first).
    public static func bestDisplay(for windowFrame: CGRect?, in displays: [DisplayGeometry]) -> DisplayGeometry? {
        guard !displays.isEmpty else { return nil }
        guard let frame = windowFrame else { return displays.first }

        var best: DisplayGeometry?
        var bestArea: CGFloat = 0

        for display in displays {
            let intersection = display.frame.intersection(frame)
            if !intersection.isNull {
                let area = intersection.width * intersection.height
                if area > bestArea {
                    bestArea = area
                    best = display
                }
            }
        }
        if let best { return best }

        let center = CGPoint(x: frame.midX, y: frame.midY)
        if let containing = displays.first(where: { $0.frame.contains(center) }) {
            return containing
        }
        return displays.first
    }

    /// Check whether `actual` is already within `tolerance` points of `target` on all 4 attributes.
    public static func isWithinTolerance(_ actual: CGRect, target: CGRect, tolerance: CGFloat = 2.0) -> Bool {
        abs(actual.origin.x - target.origin.x) <= tolerance &&
        abs(actual.origin.y - target.origin.y) <= tolerance &&
        abs(actual.size.width - target.size.width) <= tolerance &&
        abs(actual.size.height - target.size.height) <= tolerance
    }

    /// Compute a centered rect of `size` inside this display's visible frame (clamped so it stays on-screen).
    public func centeredFrame(forSize size: CGSize) -> CGRect {
        let w = min(size.width, visibleFrame.width)
        let h = min(size.height, visibleFrame.height)
        let x = visibleFrame.origin.x + (visibleFrame.width - w) / 2.0
        let y = visibleFrame.origin.y + (visibleFrame.height - h) / 2.0
        return CGRect(x: round(x), y: round(y), width: round(w), height: round(h))
    }
}
