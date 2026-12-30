import Foundation
import Combine
import AppKit
import SwiftUI
import ServiceManagement

private struct SystemLoginItemService: LoginItemService {
    var status: LoginItemStatus {
        switch SMAppService.mainApp.status {
        case .enabled: return .enabled
        case .requiresApproval: return .requiresApproval
        case .notRegistered: return .disabled
        case .notFound: return .unavailable
        @unknown default: return .unavailable
        }
    }

    func register() throws { try SMAppService.mainApp.register() }
    func unregister() throws { try SMAppService.mainApp.unregister() }
}

// MARK: - Appearance Mode
enum AppearanceMode: String, CaseIterable, Identifiable {
    case system = "System"
    case light = "Light"
    case dark = "Dark"

    var id: String { rawValue }
}

// MARK: - Visual Theme
typealias VisualTheme = InterfaceDirection

extension InterfaceDirection {
    var palette: ThemePalette { ThemePalette.direction(self) }
    var recommendedFont: String {
        switch self {
        case .relay, .shell: return "Menlo"
        case .fieldwork: return "Georgia"
        case .play: return "SF Pro Rounded"
        default: return "System Default"
        }
    }
    var recommendedMonoFont: String { "System Monospaced" }
    var subtitle: String {
        switch self {
        case .instrument: return "Quiet. Precise. Familiar."
        case .relay: return "The operational console."
        case .fieldwork: return "A workspace, not a list of numbers."
        case .focus: return "Understand one thing completely."
        case .shell: return "Your workspace. At the prompt."
        case .play: return "Serious tools can have a little soul."
        case .orbit: return "Everything has a place."
        }
    }
    var previewSurface: Color { palette.window!.color }
    var radius: CGFloat { self == .relay || self == .shell ? 4 : self == .play ? 16 : 10 }
}

// MARK: - Icon Pack
enum IconPack: String, CaseIterable, Identifiable {
    case filled = "Filled"
    case minimal = "Minimal"

    var id: String { rawValue }
}

// MARK: - Custom Program
struct CustomProgram: Codable, Identifiable, Hashable {
    var id: UUID
    var name: String
    var processNames: [String]
    var icon: String
    var colorHex: String

    var color: Color {
        Color(hex: colorHex) ?? .accentColor
    }

    init(id: UUID = UUID(), name: String, processNames: [String], icon: String = "app.fill", colorHex: String = "#007AFF") {
        self.id = id
        self.name = name
        self.processNames = processNames
        self.icon = icon
        self.colorHex = colorHex
    }
}

// MARK: - Color Hex Extension
extension Color {
    init?(hex: String) {
        var hexSanitized = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        hexSanitized = hexSanitized.replacingOccurrences(of: "#", with: "")

        var rgb: UInt64 = 0
        guard Scanner(string: hexSanitized).scanHexInt64(&rgb) else { return nil }

        let r = Double((rgb & 0xFF0000) >> 16) / 255.0
        let g = Double((rgb & 0x00FF00) >> 8) / 255.0
        let b = Double(rgb & 0x0000FF) / 255.0

        self.init(red: r, green: g, blue: b)
    }
}

// MARK: - App Settings
class AppSettings: ObservableObject {
    static let shared = AppSettings()

    private let defaults = UserDefaults.standard

    // Keys
    private enum Keys {
        static let showDockIcon = "ShowDockIcon"
        static let showMenuBarIcon = "ShowMenuBarIcon"
        static let launchAtLogin = "LaunchAtLogin"
        static let showNotifications = "ShowNotifications"
        static let backgroundMonitoring = "BackgroundMonitoring"
        static let autoRefreshInterval = "AutoRefreshInterval"
        static let autoRefresh = "autoRefresh"
        static let refreshInterval = "refreshInterval"
        static let confirmBeforeKill = "confirmBeforeKill"
        static let defaultForceKill = "defaultForceKill"
        static let appearanceMode = "AppearanceMode"
        static let visualTheme = "VisualTheme"
        static let colorSkin = "ColorSkin"
        static let iconPack = "IconPack"
        static let reservedPorts = "ReservedPorts"
        static let guardedPorts = "GuardedPorts"
        static let customPrograms = "CustomPrograms"
        static let selectedFont = "SelectedFont"
        static let selectedMonoFont = "SelectedMonoFont"
        static let fontSize = "FontSize"
    }

    // Published properties
    @Published var showDockIcon: Bool {
        didSet {
            defaults.set(showDockIcon, forKey: Keys.showDockIcon)
            applyDockIconPolicy()
        }
    }

    @Published var showMenuBarIcon: Bool {
        didSet {
            defaults.set(showMenuBarIcon, forKey: Keys.showMenuBarIcon)
            NotificationCenter.default.post(name: .menuBarIconVisibilityChanged, object: showMenuBarIcon)
            applyDockIconPolicy()
        }
    }

    @Published private(set) var loginItemStatus: LoginItemStatus = .disabled
    @Published private(set) var loginItemChangeInProgress = false
    @Published private(set) var loginItemError: String?

    var launchAtLogin: Bool {
        get { loginItemStatus.toggleValue }
        set { registerLaunchAtLogin(newValue) }
    }

    private func registerLaunchAtLogin(_ enabled: Bool) {
        guard !loginItemChangeInProgress else { return }
        loginItemChangeInProgress = true
        loginItemError = nil
        Task.detached(priority: .userInitiated) {
            let result = LoginItemChangeResult.apply(enabled: enabled, service: SystemLoginItemService())
            await MainActor.run {
                self.loginItemStatus = result.status
                self.loginItemError = result.errorMessage
                self.loginItemChangeInProgress = false
                self.defaults.set(result.status.toggleValue, forKey: Keys.launchAtLogin)
            }
        }
    }

    /// A user can change approval outside PortPilot while System Settings is
    /// open. Reading status never registers or unregisters the app.
    func refreshLaunchAtLoginStatus() {
        guard !loginItemChangeInProgress else { return }
        let actualStatus = SystemLoginItemService().status
        if actualStatus != loginItemStatus { loginItemError = nil }
        loginItemStatus = actualStatus
        defaults.set(loginItemStatus.toggleValue, forKey: Keys.launchAtLogin)
    }

    @Published var showNotifications: Bool {
        didSet {
            defaults.set(showNotifications, forKey: Keys.showNotifications)
            NotificationManager.shared.notificationsEnabled = showNotifications
        }
    }

    @Published var backgroundMonitoring: Bool {
        didSet {
            defaults.set(backgroundMonitoring, forKey: Keys.backgroundMonitoring)
            if backgroundMonitoring {
                NotificationManager.shared.startWatching()
            } else {
                NotificationManager.shared.stopWatching()
            }
        }
    }

    @Published var autoRefreshInterval: Int {
        didSet {
            defaults.set(autoRefreshInterval, forKey: Keys.autoRefreshInterval)
            // The status-item refresh timer observes this, even with the panel closed.
        }
    }

    @Published var autoRefresh: Bool {
        didSet {
            defaults.set(autoRefresh, forKey: Keys.autoRefresh)
            NotificationCenter.default.post(name: .autoRefreshChanged, object: autoRefresh)
        }
    }

    @Published var refreshInterval: Int {
        didSet {
            defaults.set(refreshInterval, forKey: Keys.refreshInterval)
            NotificationCenter.default.post(name: .autoRefreshChanged, object: nil)
        }
    }

    @Published var confirmBeforeKill: Bool {
        didSet {
            defaults.set(confirmBeforeKill, forKey: Keys.confirmBeforeKill)
        }
    }

    @Published var defaultForceKill: Bool {
        didSet {
            defaults.set(defaultForceKill, forKey: Keys.defaultForceKill)
        }
    }

    @Published var appearanceMode: AppearanceMode {
        didSet {
            defaults.set(appearanceMode.rawValue, forKey: Keys.appearanceMode)
            applyAppearance()
        }
    }

    @Published var colorSkin: InterfaceSkin? {
        didSet {
            if let colorSkin {
                defaults.set(try? colorSkin.json(), forKey: Keys.colorSkin)
            } else {
                defaults.removeObject(forKey: Keys.colorSkin)
            }
            refreshVisibleChrome()
        }
    }

    @Published var visualTheme: VisualTheme {
        didSet {
            defaults.set(visualTheme.rawValue, forKey: Keys.visualTheme)
            selectedFont = visualTheme.recommendedFont
            selectedMonoFont = visualTheme.recommendedMonoFont
            applyAppearance()
        }
    }

    @Published var iconPack: IconPack {
        didSet {
            defaults.set(iconPack.rawValue, forKey: Keys.iconPack)
            refreshVisibleChrome()
        }
    }

    @Published var selectedFont: String {
        didSet {
            defaults.set(selectedFont, forKey: Keys.selectedFont)
            refreshVisibleChrome()
        }
    }

    @Published var selectedMonoFont: String {
        didSet {
            defaults.set(selectedMonoFont, forKey: Keys.selectedMonoFont)
            refreshVisibleChrome()
        }
    }

    @Published var fontSize: Double {
        didSet {
            defaults.set(fontSize, forKey: Keys.fontSize)
            refreshVisibleChrome()
        }
    }

    @Published var reservedPorts: [Int] {
        didSet {
            defaults.set(reservedPorts, forKey: Keys.reservedPorts)
        }
    }

    /// Ports under active guard: current holders are grandfathered, and
    /// anything that binds afterwards gets evicted. Owned/written by
    /// PortGuardStore — this property only persists the list.
    @Published var guardedPorts: [Int] {
        didSet {
            defaults.set(guardedPorts, forKey: Keys.guardedPorts)
        }
    }

    @Published var customPrograms: [CustomProgram] {
        didSet {
            saveCustomPrograms()
        }
    }

    private init() {
        self.showDockIcon = defaults.object(forKey: Keys.showDockIcon) as? Bool ?? false
        self.showMenuBarIcon = defaults.object(forKey: Keys.showMenuBarIcon) as? Bool ?? true
        // OS truth wins, including a visible pending-approval state.
        let initialLoginStatus = SystemLoginItemService().status
        self.loginItemStatus = initialLoginStatus
        defaults.set(initialLoginStatus.toggleValue, forKey: Keys.launchAtLogin)
        self.showNotifications = defaults.object(forKey: Keys.showNotifications) as? Bool ?? true
        self.backgroundMonitoring = defaults.object(forKey: Keys.backgroundMonitoring) as? Bool ?? false
        self.autoRefreshInterval = defaults.object(forKey: Keys.autoRefreshInterval) as? Int ?? 5
        self.autoRefresh = defaults.object(forKey: Keys.autoRefresh) as? Bool ?? false
        self.refreshInterval = defaults.object(forKey: Keys.refreshInterval) as? Int ?? 30
        self.confirmBeforeKill = defaults.object(forKey: Keys.confirmBeforeKill) as? Bool ?? true
        self.defaultForceKill = defaults.object(forKey: Keys.defaultForceKill) as? Bool ?? false

        let modeString = defaults.string(forKey: Keys.appearanceMode) ?? "System"
        self.appearanceMode = AppearanceMode(rawValue: modeString) ?? .system
        let restoredTheme = VisualTheme.restoring(defaults.string(forKey: Keys.visualTheme))
        self.colorSkin = defaults.data(forKey: Keys.colorSkin).flatMap { try? InterfaceSkin.parse($0) }
        self.visualTheme = restoredTheme
        defaults.set(restoredTheme.rawValue, forKey: Keys.visualTheme)
        let iconPackString = defaults.string(forKey: Keys.iconPack) ?? IconPack.filled.rawValue
        self.iconPack = IconPack(rawValue: iconPackString) ?? .filled

        self.selectedFont = defaults.string(forKey: Keys.selectedFont) ?? "System Default"
        self.selectedMonoFont = defaults.string(forKey: Keys.selectedMonoFont) ?? "System Monospaced"
        self.fontSize = defaults.object(forKey: Keys.fontSize) as? Double ?? 12.0

        self.reservedPorts = defaults.array(forKey: Keys.reservedPorts) as? [Int] ?? []
        self.guardedPorts = defaults.array(forKey: Keys.guardedPorts) as? [Int] ?? []

        self.customPrograms = Self.loadCustomPrograms()

        NotificationManager.shared.notificationsEnabled = showNotifications
    }

    // MARK: - Apply Actions

    func applyAppearance() {
        DispatchQueue.main.async {
            let appearance: NSAppearance?
            switch self.visualTheme.isDarkNative ? AppearanceMode.dark : self.appearanceMode {
            case .system:
                appearance = nil
            case .light:
                appearance = NSAppearance(named: .aqua)
            case .dark:
                appearance = NSAppearance(named: .darkAqua)
            }

            NSApp.appearance = appearance
            self.refreshVisibleChrome(using: appearance)
        }
    }

    func applyDockIconPolicy() {
        DispatchQueue.main.async {
            // I only surface the Dock icon when the menu bar icon is hidden.
            if self.showDockIcon && !self.showMenuBarIcon {
                NSApp.setActivationPolicy(.regular)
            } else {
                NSApp.setActivationPolicy(.accessory)
            }
        }
    }

    /// Call on app launch to apply saved settings
    func applyAllOnLaunch() {
        // Initialize FontManager first so custom fonts are available before appearance applies
        _ = FontManager.shared
        applyAppearance()
        applyDockIconPolicy()
        if backgroundMonitoring {
            NotificationManager.shared.startWatching()
        }
    }

    /// I refresh the visible chrome so theme and icon changes land immediately on existing windows.
    private func refreshVisibleChrome(using appearance: NSAppearance? = NSApp.appearance) {
        for window in NSApp.windows {
            window.appearance = appearance
            (window as? PortPilotWindow)?.refreshTheme()
            window.invalidateShadow()
            window.contentView?.needsLayout = true
            window.contentView?.needsDisplay = true
            if let menuBarPanel = window as? MenuBarPanel {
                menuBarPanel.refreshTheme()
            }
        }
    }

    // MARK: - Custom Programs Persistence

    private static func loadCustomPrograms() -> [CustomProgram] {
        guard let data = UserDefaults.standard.data(forKey: Keys.customPrograms) else {
            return defaultCustomPrograms()
        }
        do {
            return try JSONDecoder().decode([CustomProgram].self, from: data)
        } catch {
            print("Failed to decode custom programs: \(error)")
            return defaultCustomPrograms()
        }
    }

    private func saveCustomPrograms() {
        do {
            let data = try JSONEncoder().encode(customPrograms)
            UserDefaults.standard.set(data, forKey: Keys.customPrograms)
        } catch {
            print("Failed to encode custom programs: \(error)")
        }
    }

    private static func defaultCustomPrograms() -> [CustomProgram] {
        [
            CustomProgram(
                name: "PostgreSQL",
                processNames: ["postgres", "postmaster", "pg_ctl"],
                icon: "cylinder.fill",
                colorHex: "#336791"
            ),
            CustomProgram(
                name: "Redis",
                processNames: ["redis-server", "redis-cli", "redis-sentinel"],
                icon: "square.stack.3d.up.fill",
                colorHex: "#DC382D"
            ),
            CustomProgram(
                name: "MongoDB",
                processNames: ["mongod", "mongos"],
                icon: "leaf.fill",
                colorHex: "#47A248"
            ),
            CustomProgram(
                name: "Node.js",
                processNames: ["node", "node.exe"],
                icon: "chevron.left.forwardslash.chevron.right",
                colorHex: "#339933"
            ),
            CustomProgram(
                name: "Docker",
                processNames: ["docker", "dockerd", "containerd"],
                icon: "shippingbox.fill",
                colorHex: "#2496ED"
            ),
        ]
    }
}

// MARK: - Settings Notification Names
extension Notification.Name {
    static let openSecurityCenter = Notification.Name("openSecurityCenter")
    static let menuBarIconVisibilityChanged = Notification.Name("menuBarIconVisibilityChanged")
    static let appPolicyChanged = Notification.Name("appPolicyChanged")
    static let autoRefreshChanged = Notification.Name("autoRefreshChanged")
    static let setupMenuBar = Notification.Name("setupMenuBar")
}
