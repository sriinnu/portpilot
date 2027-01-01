import SwiftUI
import AppKit

// MARK: - Adaptive Color Extension

extension Color {
    /// I create an adaptive SwiftUI color that respects the active macOS appearance.
    init(light: NSColor, dark: NSColor) {
        self.init(nsColor: NSColor(name: nil, dynamicProvider: { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return isDark ? dark : light
        }))
    }
}

// MARK: - Theme

enum Theme {
    private static var palette: ThemePalette {
        ThemePalette.current
    }

    /// I expose the active theme's character as single-expression checks so
    /// tokens (surfaces, radii, strokes) can branch without plumbing
    /// AppSettings through every view.
    /// A skin is palette + fonts + geometry together — a case here is what
    /// makes a theme read as a different object rather than a recolor.

    /// Console directions keep compact, squared geometry.
    static var usesTightGeometry: Bool {
        switch AppSettings.shared.visualTheme {
        case .relay, .shell: return true
        default: return false
        }
    }

    /// I resolve the symbol variant from the selected icon pack.
    private static func icon(_ filled: String, _ minimal: String) -> String {
        switch AppSettings.shared.iconPack {
        case .filled:
            return filled
        case .minimal:
            return minimal
        }
    }

    static var paletteAccent: Color { palette.accent.color }

    // MARK: - Section Colors (per ConnectionType)

    enum Section {
        static var cloudflare: Color { Theme.palette.cloudflare.color }
        static var kubernetes: Color { Theme.palette.kubernetes.color }
        static var local: Color { Theme.palette.local.color }
        static var database: Color { Theme.palette.database.color }
        static var ssh: Color { Theme.palette.ssh.color }
        static var orbstack: Color { Theme.palette.orbstack.color }
        static var proxy: Color { Theme.palette.proxy.color }
    }

    // MARK: - Status Colors

    enum Status {
        static var connected: Color { Theme.palette.connected.color }
        /// Success green — the semantic twin of error/warning. Views used to
        /// hardcode Color.green and drift off-palette in dark mode.
        static var success: Color { Theme.palette.connected.color }
        static var error: Color { Theme.palette.error.color }
        static var warning: Color { Theme.palette.warning.color }
    }

    // MARK: - Severity Colors (threat engine)
    //
    // FIXED semantic colors — deliberately NOT palette-derived. A critical
    // finding must read as critical under Papercraft cream and Terminal
    // phosphor alike; deriving severity from per-theme accents lets a theme
    // accidentally mute the one signal that must never be muted. Light/dark
    // pairs are contrast-checked against both system appearances.

    enum Severity {
        static let critical = Color(light: NSColor(red: 0.80, green: 0.16, blue: 0.16, alpha: 1),
                                    dark: NSColor(red: 1.00, green: 0.38, blue: 0.38, alpha: 1))
        static let warning = Color(light: NSColor(red: 0.75, green: 0.45, blue: 0.05, alpha: 1),
                                   dark: NSColor(red: 1.00, green: 0.70, blue: 0.25, alpha: 1))
        static let info = Color(light: NSColor(red: 0.15, green: 0.42, blue: 0.80, alpha: 1),
                                dark: NSColor(red: 0.45, green: 0.68, blue: 1.00, alpha: 1))
        static let quiet = Color(light: NSColor(red: 0.20, green: 0.62, blue: 0.30, alpha: 1),
                                 dark: NSColor(red: 0.35, green: 0.80, blue: 0.45, alpha: 1))

        /// Severity icon names — one table so badges, cards, and the menubar
        /// never drift into three different vocabularies.
        static func icon(for severity: ThreatSeverity) -> String {
            switch severity {
            case .critical: return "shield.fill"
            case .warning: return "exclamationmark.triangle.fill"
            case .info: return "info.circle.fill"
            }
        }

        static func color(for severity: ThreatSeverity) -> Color {
            switch severity {
            case .critical: return critical
            case .warning: return warning
            case .info: return info
            }
        }
    }

    // MARK: - Alert Colors

    enum Alert {
        static var criticalBackground: Color { Theme.palette.error.color }
        static let criticalText = Color.white
        static var dotActive: Color { Theme.palette.connected.color }
        static var dotWarning: Color { Theme.palette.warning.color }
        static var dotCritical: Color { Theme.palette.error.color }
    }

    // MARK: - Action Colors

    enum Action {
        static var refresh: Color { Theme.palette.connected.color }
        static var kill: Color { Theme.palette.error.color }
        static var sponsors: Color { Theme.palette.sponsors.color }
        static var add: Color { Theme.palette.connected.color }
        static var importAction: Color { Theme.palette.accent.color }
        static var treeView: Color { Theme.palette.treeView.color }
    }

    // MARK: - Badge Colors

    enum Badge {
        static var accentBackground: Color { Theme.palette.accent.color }
        /// Text on the accent uses the paired foreground for readable chips.
        static var accentText: Color { Theme.palette.onAccent?.color ?? .white }
        static var connectedBackground: Color { Theme.palette.connectedBackground.color }
        static var connectedText: Color { Theme.palette.connected.color }
    }

    // MARK: - Log Source Colors

    enum LogSource {
        static func color(for source: String) -> Color {
            switch source.lowercased() {
            case "kubectl":
                return Theme.Action.treeView
            case "socat":
                return Theme.Status.warning
            case "kill":
                return Theme.Action.kill
            case "pause":
                return Theme.Status.warning
            case "resume":
                return Theme.Status.connected
            case "proxy":
                return Theme.Section.proxy
            default:
                return Theme.Classification.other
            }
        }

        static func backgroundColor(for source: String) -> Color {
            color(for: source).opacity(0.14)
        }
    }

    // MARK: - Classification Colors

    enum Classification {
        static var system: Color { Theme.palette.system.color }
        static var userApp: Color { Theme.palette.userApp.color }
        static var developerTool: Color { Theme.palette.developerTool.color }
        static var other: Color { Theme.palette.other.color }
    }

    // MARK: - Surface Colors

    enum Surface {
        private static let windowBase = ThemeColorPair(
            light: NSColor(calibratedRed: 0.975, green: 0.978, blue: 0.985, alpha: 1),
            dark: NSColor(calibratedRed: 0.112, green: 0.118, blue: 0.132, alpha: 1)
        )

        private static let controlBase = ThemeColorPair(
            light: NSColor(calibratedRed: 0.945, green: 0.950, blue: 0.960, alpha: 1),
            dark: NSColor(calibratedRed: 0.148, green: 0.156, blue: 0.178, alpha: 1)
        )

        private static let chromeBase = ThemeColorPair(
            light: NSColor(calibratedRed: 0.905, green: 0.915, blue: 0.932, alpha: 1),
            dark: NSColor(calibratedRed: 0.182, green: 0.192, blue: 0.220, alpha: 1)
        )

        private static func blend(
            _ base: ThemeColorPair,
            with tint: ThemeColorPair,
            lightFraction: CGFloat,
            darkFraction: CGFloat
        ) -> ThemeColorPair {
            ThemeColorPair(
                light: base.light.blendedSafely(with: tint.light, fraction: lightFraction),
                dark: base.dark.blendedSafely(with: tint.dark, fraction: darkFraction)
            )
        }

        private static func isDark(_ appearance: NSAppearance) -> Bool {
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        }

        private static var themedWindow: ThemeColorPair {
            blend(windowBase, with: Theme.palette.accent, lightFraction: 0.05, darkFraction: 0.18)
        }

        private static var themedControl: ThemeColorPair {
            blend(controlBase, with: Theme.palette.accent, lightFraction: 0.07, darkFraction: 0.20)
        }

        private static var themedChrome: ThemeColorPair {
            blend(chromeBase, with: Theme.palette.accent, lightFraction: 0.08, darkFraction: 0.16)
        }

        private static var themedHeader: ThemeColorPair {
            blend(chromeBase, with: Theme.palette.accent, lightFraction: 0.06, darkFraction: 0.12)
        }

        private static var themedGroupedFill: ThemeColorPair {
            if AppSettings.shared.colorSkin != nil, let surface = Theme.palette.surface { return surface }
            return blend(controlBase, with: Theme.palette.accent, lightFraction: 0.02, darkFraction: 0.06)
        }

        private static var themedRowHover: ThemeColorPair {
            ThemeColorPair(
                light: controlBase.light.blendedSafely(with: NSColor.white, fraction: 0.45),
                dark: controlBase.dark.blendedSafely(with: NSColor.white, fraction: 0.06)
            )
        }

        static var controlBackground: Color { Theme.palette.surface?.color ?? (themedControl.color) }
        static var windowBackground: Color { Theme.palette.window?.color ?? (themedWindow.color) }
        static var chromeTint: Color { Theme.palette.chrome?.color ?? (themedChrome.color.opacity(0.95)) }
        static var headerTint: Color { Theme.palette.chrome?.color ?? (themedHeader.color.opacity(0.92)) }
        static var hover: Color { Theme.palette.accent.color.opacity(0.08) }
        static var rowHover: Color { themedRowHover.color.opacity(0.92) }
        static var groupedFill: Color { themedGroupedFill.color.opacity(0.94) }
        static var groupedStroke: Color { Theme.palette.accent.color.opacity(0.07) }
        static var selected: Color { Theme.palette.accent.color.opacity(0.18) }

        static func panelFill(for appearance: NSAppearance) -> NSColor {
            (Theme.palette.surface ?? themedControl).resolved(for: appearance)
        }

        static func panelBorder(for appearance: NSAppearance) -> NSColor {
            Theme.palette.accent.resolved(for: appearance).withAlphaComponent(isDark(appearance) ? 0.34 : 0.16)
        }

        /// The active theme's layered paper strata, nil on flat themes —
        /// callers fall back to their usual solid fill.
        static var strata: LinearGradient? { Theme.palette.strataGradient }

        /// The strata laid as stacked paper: each color holds a band,
        /// then gives way over a seam built like a real cut sheet — the
        /// upper sheet's cast shadow first, then the lower sheet's lit
        /// lip, like cut layers of a paper diorama. A continuous gradient
        /// smears into a single tint; held bands with shadowed seams are
        /// what read as layered paper. The shadow matters most on pale
        /// sheets: cream lightened toward white has no headroom, so the
        /// lip alone vanishes — the shadow line is what makes the seam
        /// read there. Stops stay translucent so it tints the base like
        /// colored paper over cream/charcoal rather than wallpaper.
        /// Takes a palette so preview cards can render each theme's own
        /// strata — the active one would paint every card the same sunset.
        /// Dark bases swallow tints, so dark keeps its own strength.
        static func strataOverlay(
            for palette: ThemePalette,
            strength: Double = 0.70,
            darkStrength: Double = 0.68
        ) -> LinearGradient? {
            guard let topPair = palette.strataTop, let bottomPair = palette.strataBottom else { return nil }
            func wash(_ pair: ThemeColorPair) -> Color {
                ThemeColorPair(
                    light: pair.light.withAlphaComponent(strength),
                    dark: pair.dark.withAlphaComponent(darkStrength)
                ).color
            }
            func paperEdge(_ pair: ThemeColorPair) -> Color {
                wash(ThemeColorPair(
                    light: pair.light.blendedSafely(with: .white, fraction: 0.45),
                    dark: pair.dark.blendedSafely(with: .white, fraction: 0.35)
                ))
            }
            func paperShadow(_ pair: ThemeColorPair) -> Color {
                wash(ThemeColorPair(
                    light: pair.light.blendedSafely(with: .black, fraction: 0.26),
                    dark: pair.dark.blendedSafely(with: .black, fraction: 0.46)
                ))
            }
            // Hairline — shadow + lip together span ~18px on the panel,
            // ~2px on the preview cards. The dark shadow runs deep because
            // the seam must dip below BOTH sheets' values — dusk-teal
            // dimmed only a little is the same luminance as the teal band
            // above it, and the seam dissolves into a gradient.
            func appendSeam(of lowerPair: ThemeColorPair, at start: Double, to stops: inout [Gradient.Stop]) {
                let shadowWidth = 0.008
                let lipWidth = 0.009
                let shadow = paperShadow(lowerPair)
                stops.append(.init(color: shadow, location: start))
                stops.append(.init(color: shadow, location: start + shadowWidth))
                let lip = paperEdge(lowerPair)
                stops.append(.init(color: lip, location: start + shadowWidth))
                stops.append(.init(color: lip, location: start + shadowWidth + lipWidth))
            }
            let topBand = wash(topPair)
            let bottomBand = wash(bottomPair)
            var stops: [Gradient.Stop] = [
                .init(color: topBand, location: 0.00),
                .init(color: topBand, location: 0.345)
            ]
            if let middlePair = palette.strataMiddle {
                let middleBand = wash(middlePair)
                appendSeam(of: middlePair, at: 0.352, to: &stops)
                stops.append(.init(color: middleBand, location: 0.376))
                stops.append(.init(color: middleBand, location: 0.645))
                appendSeam(of: bottomPair, at: 0.652, to: &stops)
                stops.append(.init(color: bottomBand, location: 0.676))
            } else {
                stops.append(.init(color: bottomBand, location: 0.40))
            }
            stops.append(.init(color: bottomBand, location: 1.00))
            return LinearGradient(stops: stops, startPoint: .top, endPoint: .bottom)
        }

        /// The active theme's muted strata, for surfaces that render now.
        static var strataOverlay: LinearGradient? {
            strataOverlay(for: Theme.palette)
        }
    }

    // MARK: - SF Symbol Constants

    enum Icon {
        // Connection types
        static var local: String { Theme.icon("desktopcomputer", "desktopcomputer") }
        static var database: String { Theme.icon("cylinder.fill", "cylinder") }
        static var kubernetes: String { Theme.icon("cube.fill", "cube") }
        static var cloudflare: String { Theme.icon("cloud.fill", "cloud") }
        static var ssh: String { Theme.icon("terminal.fill", "terminal") }
        static var orbstack: String { Theme.icon("shippingbox.fill", "shippingbox") }
        static var tunnels: String { Theme.icon("point.3.connected.trianglepath.dotted", "point.3.connected.trianglepath.dotted") }

        // Navigation / tabs
        static var appLogo: String { "network" }
        static var portsTab: String { Theme.icon("network", "network") }
        static var socketsTab: String { Theme.icon("point.3.connected.trianglepath.dotted", "point.3.connected.trianglepath.dotted") }

        // Actions
        static var refresh: String { Theme.icon("arrow.clockwise.circle.fill", "arrow.clockwise") }
        static var kill: String { Theme.icon("stop.circle.fill", "stop.circle") }
        static var killAll: String { Theme.icon("xmark.circle.fill", "xmark.circle") }
        static var add: String { Theme.icon("plus.circle.fill", "plus.circle") }
        static var importFile: String { Theme.icon("square.and.arrow.down.fill", "square.and.arrow.down") }
        static var copy: String { Theme.icon("doc.on.doc.fill", "doc.on.doc") }
        static var trash: String { Theme.icon("trash.fill", "trash") }
        static var settings: String { Theme.icon("gearshape.fill", "gearshape") }
        static var quit: String { Theme.icon("power.circle.fill", "power.circle") }
        static var openWindow: String { Theme.icon("macwindow.on.rectangle", "macwindow") }
        static var sponsors: String { Theme.icon("heart.fill", "heart") }
        static var treeView: String { Theme.icon("list.bullet.indent", "list.bullet.indent") }
        static var appearance: String { Theme.icon("paintpalette.fill", "paintpalette") }
        static var systemMode: String { Theme.icon("circle.lefthalf.filled", "circle.lefthalf.filled") }
        static var lightMode: String { Theme.icon("sun.max.fill", "sun.max") }
        static var darkMode: String { Theme.icon("moon.stars.fill", "moon.stars") }

        // Status
        static var connected: String { Theme.icon("antenna.radiowaves.left.and.right.circle.fill", "antenna.radiowaves.left.and.right") }
        static var globe: String { Theme.icon("globe.americas.fill", "globe.americas") }
        static var notification: String { Theme.icon("bell.fill", "bell") }
        static var notificationOff: String { Theme.icon("bell.slash.fill", "bell.slash") }
        static var checkmark: String { Theme.icon("checkmark.circle.fill", "checkmark.circle") }

        // Config field icons
        static var name: String { Theme.icon("link.circle.fill", "link.circle") }
        static var type: String { Theme.icon("display", "display") }
        static var process: String { Theme.icon("terminal.fill", "terminal") }
        static var pid: String { Theme.icon("number.circle.fill", "number.circle") }
        static var user: String { Theme.icon("person.fill", "person") }
        static var ppid: String { Theme.icon("person.2.fill", "person.2") }
        static var uptime: String { Theme.icon("clock.fill", "clock") }
        static var workingDirectory: String { Theme.icon("folder.fill", "folder") }

        // Options icons
        static var autoReconnect: String { refresh }
        static var enabled: String { checkmark }
        static var notifyConnect: String { notification }
        static var notifyDisconnect: String { notificationOff }

        // Proxy
        static var proxy: String { Theme.icon("arrow.left.arrow.right.circle", "arrow.left.arrow.right.circle") }
        static var proxyActive: String { Theme.icon("arrow.left.arrow.right.circle.fill", "arrow.left.arrow.right.circle") }

        // Port mapping
        static var portArrow: String { Theme.icon("arrow.left.arrow.right", "arrow.left.arrow.right") }

        // Search / nav
        static var search: String { Theme.icon("magnifyingglass.circle.fill", "magnifyingglass") }
        static var clearSearch: String { Theme.icon("xmark.circle.fill", "xmark.circle") }
        static var chevronDown: String { Theme.icon("chevron.down", "chevron.down") }
        static var chevronRight: String { Theme.icon("chevron.right", "chevron.right") }

        // Process classification
        static var hideSystem: String { Theme.icon("eye.slash.fill", "eye.slash") }
        static var showSystem: String { Theme.icon("eye.fill", "eye") }
    }

    // MARK: - Config Field Icon Colors

    enum ConfigIcon {
        static var name: Color { Theme.Action.treeView }
        static var type: Color { Theme.Action.add }
        static var process: Color { Theme.Section.kubernetes }
        static var pid: Color { Theme.Classification.system }
        static var user: Color { Theme.Section.ssh }
        static var ppid: Color { Theme.Section.orbstack }
        static var uptime: Color { Theme.Status.warning }
        static var workingDirectory: Color { Theme.Action.treeView }
    }

    // MARK: - Port Mapping Colors
    enum PortMapping {
        static var localStroke: Color { Theme.Action.treeView.opacity(0.5) }
        static var localFill: Color { Theme.Action.treeView.opacity(0.08) }
        static var protocolStroke: Color { Theme.Status.warning.opacity(0.5) }
        static var protocolFill: Color { Theme.Status.warning.opacity(0.08) }
        static var remoteStroke: Color { Theme.Action.add.opacity(0.5) }
        static var remoteFill: Color { Theme.Action.add.opacity(0.08) }
    }

    // MARK: - Size Constants
    enum Size {
        static let statusDotLarge: CGFloat = 8
        static let statusDotSmall: CGFloat = 6
        static let cornerRadius: CGFloat = 8
        static let cornerRadiusSmall: CGFloat = 4
        static let cornerRadiusLarge: CGFloat = 12
        static let cornerRadiusPill: CGFloat = 99
        static let sectionIconSize: CGFloat = 14
        static let actionIconSize: CGFloat = 12
        static let badgeIconSize: CGFloat = 11
        static let hitTargetMin: CGFloat = 24
    }

    // MARK: - Spacing (8pt grid)
    enum Spacing {
        static let xs: CGFloat = 4
        static let sm: CGFloat = 8
        static let md: CGFloat = 12
        static let lg: CGFloat = 16
        static let xl: CGFloat = 20
        static let xxl: CGFloat = 24

        /// Standard content inset from panel/window edges
        static let contentInset: CGFloat = 12
        /// Section-level horizontal inset
        static let sectionInset: CGFloat = 16
    }

    // MARK: - Opacity Tiers
    enum Opacity {
        /// Disabled / hidden elements
        static let disabled: Double = 0.4
        /// Secondary information
        static let secondary: Double = 0.6
        /// Subtle / de-emphasized
        static let subtle: Double = 0.8
        /// Hover overlay
        static let hover: Double = 0.08
    }

    // MARK: - Liquid Display (Menu Bar Dropdown)
    // All colors derive from the user's selected theme for consistency.
    enum Liquid {
        // Surfaces — derived from existing theme surfaces
        static var panelBackground: Color { Surface.windowBackground }
        static var cardBackground: Color { Surface.controlBackground }
        static var cardBorder: Color { Surface.groupedStroke }
        static var sectionBackground: Color { Surface.groupedFill }
        static var searchBackground: Color { Surface.headerTint }
        static var searchBorder: Color { Surface.groupedStroke }

        // Filter chips — use theme accent
        static var chipBackground: Color { Surface.groupedFill }
        static var chipSelectedBackground: Color { Badge.accentBackground }
        static var chipSelectedText: Color { Badge.accentText }
        static var chipBorder: Color { Surface.groupedStroke }

        // Accent — use the theme's accent color
        static var accentPurple: Color { Theme.palette.accent.color }
        static var accentPurpleMuted: Color { Theme.palette.accent.color.opacity(0.12) }

        // Header & branding — use theme accent for icon, primary for text
        static var headerIcon: Color { Theme.palette.accent.color }
        static var headerText: Color { Color.primary }
        static var subtitleText: Color { Color.secondary }

        // Stats
        static var statLabel: Color { Color.secondary }
        static var statValue: Color { Color.primary }

        // Badges
        static var badgeBackground: Color { Surface.headerTint }
        static var badgeText: Color { Color.primary.opacity(0.8) }

        // Footer
        static var footerBackground: Color { Surface.chromeTint }
        static var footerBorder: Color { Surface.groupedStroke }

        // Separator
        static var separator: Color { Color.primary.opacity(0.08) }

        // Panel sizing — Retro's index cards and Terminal's CRT tighten radii
        // significantly; other themes stay soft.
        static let panelWidth: CGFloat = 420
        static let panelHeight: CGFloat = 680
        static var panelCornerRadius: CGFloat { Theme.usesTightGeometry ? 10 : 20 }
        static var cardCornerRadius: CGFloat { Theme.usesTightGeometry ? 4 : 12 }
        static var tileCornerRadius: CGFloat { Theme.usesTightGeometry ? 4 : 10 }
        static var chipCornerRadius: CGFloat { Theme.usesTightGeometry ? 3 : 7 }
        static var cardStrokeWidth: CGFloat { Theme.usesTightGeometry ? 1.0 : 0.5 }

        // Live traffic strip — tile + sparkline chrome for the new header
        static var metricTileBackground: Color { Surface.groupedFill.opacity(0.85) }
        static var metricTileStroke: Color { Surface.groupedStroke.opacity(1.1) }
        static var metricValue: Color { Color.primary }
        static var metricLabel: Color { Color.secondary }
        static var sparklineStroke: Color { Theme.palette.accent.color.opacity(0.85) }
        static var sparklineFill: Color { Theme.palette.accent.color.opacity(0.18) }
        static var sparklinePulse: Color { Theme.palette.connected.color }
        static var rowSparkline: Color { Theme.palette.connected.color.opacity(0.75) }
    }
}
