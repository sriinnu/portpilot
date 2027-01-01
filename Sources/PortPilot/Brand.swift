import SwiftUI
import AppKit

/// Typography from the offline design studies: system sans, SF Mono, and Georgia.
/// Use the local SF Mono faces when available, with a system mono fallback.
enum PortPilotTypography {
    static func font(
        direction: VisualTheme, size: CGFloat, weight: Font.Weight = .regular,
        design: Font.Design? = nil
    ) -> Font {
        if design == .serif {
            return .custom("Georgia", size: size).weight(weight)
        }
        if design == .monospaced || (design == nil && (direction == .relay || direction == .shell)) {
            let face: String
            switch weight {
            case .ultraLight, .thin, .light: face = "SFMono-Light"
            case .medium: face = "SFMono-Medium"
            case .semibold: face = "SFMono-Semibold"
            case .bold, .heavy, .black: face = "SFMono-Bold"
            default: face = "SFMono-Regular"
            }
            // Available on supported macOS versions; keep a system fallback.
            if NSFont(name: face, size: size) != nil { return .custom(face, size: size) }
            return .system(size: size, weight: weight, design: .monospaced)
        }
        return .system(size: size, weight: weight)
    }

    static func heading(direction: VisualTheme) -> Font {
        switch direction {
        case .fieldwork: return font(direction: direction, size: 32, design: .serif)
        case .relay: return font(direction: direction, size: 17, weight: .semibold)
        case .shell: return font(direction: direction, size: 27, weight: .medium)
        case .play: return font(direction: direction, size: 29, weight: .bold)
        case .orbit: return font(direction: direction, size: 35, weight: .medium)
        case .instrument, .focus: return font(direction: direction, size: 24, weight: .semibold)
        }
    }
}

/// The menu and in-app glyph use the same scalable asset at every display scale.
struct PortPilotMark: View {
    var body: some View {
        Image("MenuBarIcon").renderingMode(.template).resizable().scaledToFit()
    }
}

struct PortPilotIdentity: View {
    var compact = false
    var body: some View {
        HStack(spacing: 9) {
            PortPilotMark().frame(width: compact ? 20 : 25, height: compact ? 20 : 25)
                .foregroundStyle(Theme.paletteAccent)
            if !compact { Text("PortPilot").font(PortPilotTypography.font(direction: AppSettings.shared.visualTheme, size: 16, weight: .semibold, design: AppSettings.shared.visualTheme == .fieldwork ? .serif : nil)).tracking(-0.5) }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("PortPilot")
    }
}

enum PortPilotBrand {
    static func menuImage() -> NSImage {
        let image = (NSImage(named: "MenuBarIcon")?.copy() as? NSImage)
            ?? NSImage(systemSymbolName: "network", accessibilityDescription: "PortPilot")
            ?? NSImage(size: NSSize(width: 20, height: 20))
        image.size = NSSize(width: 20, height: 20)
        image.isTemplate = true
        image.accessibilityDescription = "PortPilot"
        return image
    }
}

enum PortPilotCommunity {
    static let project = URL(string: "https://github.com/sriinnu/portpilot")!
    static let sponsor = URL(string: "https://github.com/sponsors/sriinnu")!
}

/// Let people support the project for free or choose GitHub Sponsors.
struct PortPilotFooterLinks: View {
    var onSupport: (() -> Void)?
    var onStar: (() -> Void)?
    private let authorURL = URL(string: "https://github.com/sriinnu")!

    var body: some View {
        HStack(spacing: 12) {
            if let onStar {
                Button(action: onStar) { starLabel }.buttonStyle(.plain)
            } else {
                Link(destination: PortPilotCommunity.project) { starLabel }
            }
            if let onSupport {
                Button(action: onSupport) { supportLabel }.buttonStyle(.plain)
            } else {
                Link(destination: PortPilotCommunity.sponsor) { supportLabel }
            }
            Link("sriinnu", destination: authorURL)
                .foregroundStyle(.secondary)
                .help("sriinnu on GitHub")
        }
        .font(.system(size: 10, weight: .medium))
    }
    private var starLabel: some View {
        Label("Star on GitHub", systemImage: "star")
            .foregroundStyle(Theme.paletteAccent)
            .help("Open the PortPilot repository and choose Star on GitHub")
    }

    private var supportLabel: some View {
        Label("Sponsor", systemImage: "heart.fill")
            .foregroundStyle(Theme.Action.sponsors)
            .help("Support PortPilot on GitHub Sponsors")
    }
}
