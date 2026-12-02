import Foundation

public struct Padding: Codable, Equatable, Sendable {
    public var top: Double
    public var right: Double
    public var bottom: Double
    public var left: Double

    public init(top: Double = 20, right: Double = 20, bottom: Double = 20, left: Double = 20) {
        self.top = top
        self.right = right
        self.bottom = bottom
        self.left = left
    }

    public init(uniform value: Double) {
        let clamped = max(0, value)
        self.top = clamped
        self.right = clamped
        self.bottom = clamped
        self.left = clamped
    }

    public static let `default` = Padding(uniform: 20)

    public var isUniform: Bool {
        top == right && right == bottom && bottom == left
    }

    public var shortLabel: String {
        if isUniform {
            return "\(Int(round(top))) pt"
        }
        return "\(Int(round(top)))/\(Int(round(right)))/\(Int(round(bottom)))/\(Int(round(left)))"
    }

    public func adjusted(by delta: Double) -> Padding {
        Padding(
            top: max(0, top + delta),
            right: max(0, right + delta),
            bottom: max(0, bottom + delta),
            left: max(0, left + delta)
        )
    }

    /// Parses "20" (uniform), "16 24" (vertical horizontal), or "12 20 16 20" (top right bottom left).
    public static func parse(_ raw: String) -> Padding? {
        let tokens = raw
            .replacingOccurrences(of: ",", with: " ")
            .split(whereSeparator: { $0.isWhitespace })
        let nums = tokens.compactMap { Double($0) }
        guard nums.count == tokens.count, nums.allSatisfy({ $0.isFinite && $0 >= 0 }) else {
            return nil
        }
        switch nums.count {
        case 1:
            return Padding(uniform: nums[0])
        case 2:
            return Padding(top: nums[0], right: nums[1], bottom: nums[0], left: nums[1])
        case 4:
            return Padding(top: nums[0], right: nums[1], bottom: nums[2], left: nums[3])
        default:
            return nil
        }
    }
}

public struct DisplayProfile: Codable, Equatable, Sendable {
    public var name: String
    /// Minimum logical screen width in points (inclusive).
    public var minWidth: Double
    /// Optional maximum logical screen width in points (inclusive).
    public var maxWidth: Double?
    /// Optional case-insensitive substring matched against NSScreen.localizedName.
    public var displayNameContains: String?
    /// Override outer padding for matching displays.
    public var padding: Padding?
    /// Override whether switching apps hides other regular apps.
    public var hideOtherApps: Bool?
    /// Override whether Solo actively manages windows on matching displays.
    public var enabled: Bool?

    public init(
        name: String,
        minWidth: Double = 0,
        maxWidth: Double? = nil,
        displayNameContains: String? = nil,
        padding: Padding? = nil,
        hideOtherApps: Bool? = nil,
        enabled: Bool? = nil
    ) {
        self.name = name
        self.minWidth = minWidth
        self.maxWidth = maxWidth
        self.displayNameContains = displayNameContains
        self.padding = padding
        self.hideOtherApps = hideOtherApps
        self.enabled = enabled
    }

    public func matches(screenWidth: Double, displayName: String) -> Bool {
        if screenWidth < minWidth { return false }
        if let maxWidth, screenWidth > maxWidth { return false }
        if let needle = displayNameContains, !needle.isEmpty {
            if !displayName.localizedCaseInsensitiveContains(needle) {
                return false
            }
        }
        return true
    }

    /// Higher score wins when multiple profiles match.
    fileprivate var specificityScore: (Int, Double) {
        let nameBonus = (displayNameContains?.isEmpty == false) ? 1 : 0
        return (nameBonus, minWidth)
    }
}

public enum WindowRuleAction: String, Codable, Equatable, Sendable {
    case manage
    case float
    case ignore
}

public struct WindowRule: Codable, Equatable, Sendable {
    public var bundleId: String?
    public var titleContains: String?
    public var titleRegex: String?
    public var subrole: String?
    public var action: WindowRuleAction

    public init(
        bundleId: String? = nil,
        titleContains: String? = nil,
        titleRegex: String? = nil,
        subrole: String? = nil,
        action: WindowRuleAction
    ) {
        self.bundleId = bundleId
        self.titleContains = titleContains
        self.titleRegex = titleRegex
        self.subrole = subrole
        self.action = action
    }

    public func matches(bundleId: String?, title: String?, subrole: String?) -> Bool {
        if let expectedBundle = self.bundleId, !expectedBundle.isEmpty {
            guard bundleId?.caseInsensitiveCompare(expectedBundle) == .orderedSame else { return false }
        }
        if let expectedSubrole = self.subrole, !expectedSubrole.isEmpty {
            guard subrole == expectedSubrole else { return false }
        }
        if let needle = self.titleContains, !needle.isEmpty {
            guard let title, title.localizedCaseInsensitiveContains(needle) else { return false }
        }
        if let pattern = self.titleRegex, !pattern.isEmpty {
            guard let title,
                  let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
            else { return false }
            let range = NSRange(title.startIndex..<title.endIndex, in: title)
            guard regex.firstMatch(in: title, options: [], range: range) != nil else { return false }
        }
        return true
    }
}

public struct ResolvedDisplayRules: Equatable, Sendable {
    public let profileName: String
    public let enabled: Bool
    public let padding: Padding
    public let hideOtherApps: Bool

    public init(profileName: String, enabled: Bool, padding: Padding, hideOtherApps: Bool) {
        self.profileName = profileName
        self.enabled = enabled
        self.padding = padding
        self.hideOtherApps = hideOtherApps
    }
}

public struct SoloConfig: Codable, Equatable, Sendable {
    public var enabled: Bool
    public var padding: Padding
    public var hideOtherApps: Bool
    public var padAllStandardWindowsOfFocusedApp: Bool
    public var minExpansionRatio: Double
    public var displayProfiles: [DisplayProfile]
    public var ignoreApps: [String]
    public var floatApps: [String]
    public var manageApps: [String]
    public var windowRules: [WindowRule]

    public init(
        enabled: Bool = true,
        padding: Padding = .default,
        hideOtherApps: Bool = true,
        padAllStandardWindowsOfFocusedApp: Bool = true,
        minExpansionRatio: Double = 0.85,
        displayProfiles: [DisplayProfile] = Self.defaultDisplayProfiles,
        ignoreApps: [String] = Self.defaultIgnoreApps,
        floatApps: [String] = Self.defaultFloatApps,
        manageApps: [String] = [],
        windowRules: [WindowRule] = []
    ) {
        self.enabled = enabled
        self.padding = padding
        self.hideOtherApps = hideOtherApps
        self.padAllStandardWindowsOfFocusedApp = padAllStandardWindowsOfFocusedApp
        self.minExpansionRatio = minExpansionRatio
        self.displayProfiles = displayProfiles
        self.ignoreApps = ignoreApps
        self.floatApps = floatApps
        self.manageApps = manageApps
        self.windowRules = windowRules
    }

    public static let defaultDisplayProfiles: [DisplayProfile] = [
        DisplayProfile(
            name: "default",
            minWidth: 0
        )
    ]

    public static let defaultIgnoreApps: [String] = [
        "com.apple.SecurityAgent",
        "com.apple.CoreServicesUIAgent",
        "com.apple.UserNotificationCenter",
        "com.apple.Spotlight",
        "com.apple.notificationcenterui",
        "com.apple.controlcenter",
        "com.apple.dock",
        "com.apple.WindowManager",
        "com.apple.loginwindow",
        "com.raycast.macos",
        "com.1password.1password-launcher",
        "com.agilebits.onepassword7-helper",
        "com.1password.browser-support"
    ]

    public static let defaultFloatApps: [String] = [
        "com.dmitrynikolaev.numi",
        "com.apple.calculator"
    ]

    public static let `default` = SoloConfig()

    // Resilient decoding so partial user configs fall back to sane defaults.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        self.padding = try c.decodeIfPresent(Padding.self, forKey: .padding) ?? .default
        self.hideOtherApps = try c.decodeIfPresent(Bool.self, forKey: .hideOtherApps) ?? true
        self.padAllStandardWindowsOfFocusedApp =
            try c.decodeIfPresent(Bool.self, forKey: .padAllStandardWindowsOfFocusedApp) ?? true
        self.minExpansionRatio = try c.decodeIfPresent(Double.self, forKey: .minExpansionRatio) ?? 0.85
        self.displayProfiles = try c.decodeIfPresent([DisplayProfile].self, forKey: .displayProfiles)
            ?? Self.defaultDisplayProfiles
        self.ignoreApps = try c.decodeIfPresent([String].self, forKey: .ignoreApps) ?? Self.defaultIgnoreApps
        self.floatApps = try c.decodeIfPresent([String].self, forKey: .floatApps) ?? Self.defaultFloatApps
        self.manageApps = try c.decodeIfPresent([String].self, forKey: .manageApps) ?? []
        self.windowRules = try c.decodeIfPresent([WindowRule].self, forKey: .windowRules) ?? []
    }

    public func resolvedRules(forScreenWidth width: Double, displayName: String) -> ResolvedDisplayRules {
        let matching = displayProfiles
            .filter { $0.matches(screenWidth: width, displayName: displayName) }
            .max { lhs, rhs in
                lhs.specificityScore < rhs.specificityScore
            }

        guard let profile = matching else {
            return ResolvedDisplayRules(
                profileName: "fallback",
                enabled: enabled,
                padding: padding,
                hideOtherApps: hideOtherApps
            )
        }

        return ResolvedDisplayRules(
            profileName: profile.name,
            enabled: enabled && (profile.enabled ?? true),
            padding: profile.padding ?? padding,
            hideOtherApps: profile.hideOtherApps ?? hideOtherApps
        )
    }

    public func isIgnoredApp(bundleId: String?) -> Bool {
        guard let bundleId else { return false }
        return ignoreApps.contains { $0.caseInsensitiveCompare(bundleId) == .orderedSame }
    }

    public func isFloatApp(bundleId: String?) -> Bool {
        guard let bundleId else { return false }
        return floatApps.contains { $0.caseInsensitiveCompare(bundleId) == .orderedSame }
    }

    public func isManageApp(bundleId: String?) -> Bool {
        guard let bundleId else { return false }
        return manageApps.contains { $0.caseInsensitiveCompare(bundleId) == .orderedSame }
    }
}

public enum ConfigStore {
    public static var configDirectoryURL: URL {
        if let xdg = ProcessInfo.processInfo.environment["XDG_CONFIG_HOME"], !xdg.isEmpty {
            return URL(fileURLWithPath: xdg, isDirectory: true).appendingPathComponent("solo", isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config", isDirectory: true)
            .appendingPathComponent("solo", isDirectory: true)
    }

    public static var configFileURL: URL {
        configDirectoryURL.appendingPathComponent("config.json", isDirectory: false)
    }

    public static func loadOrCreate(at url: URL = configFileURL) -> (config: SoloConfig, error: String?) {
        let fm = FileManager.default
        if !fm.fileExists(atPath: url.path) {
            let config = SoloConfig.default
            try? save(config, to: url)
            return (config, nil)
        }

        do {
            let data = try Data(contentsOf: url)
            let decoder = JSONDecoder()
            let config = try decoder.decode(SoloConfig.self, from: data)
            return (config, nil)
        } catch {
            return (SoloConfig.default, "Failed to parse \(url.path): \(error.localizedDescription)")
        }
    }

    public static func save(_ config: SoloConfig, to url: URL = configFileURL) throws {
        let fm = FileManager.default
        let dir = url.deletingLastPathComponent()
        if !fm.fileExists(atPath: dir.path) {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        var data = try encoder.encode(config)
        data.append(0x0A) // trailing newline
        try data.write(to: url, options: .atomic)
    }
}
