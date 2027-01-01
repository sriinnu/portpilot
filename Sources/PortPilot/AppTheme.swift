import AppKit
import SwiftUI

/// Only PortPilot's own document and settings windows draw a themed title bar.
/// Save panels, alerts and system dialogs keep their platform appearance.
final class PortPilotWindow: NSWindow {
    func refreshTheme() {
        titlebarAppearsTransparent = true
        backgroundColor = NSColor(Theme.Surface.chromeTint)
    }
}

/// Keep view identity, selection, and in-progress edits when switching themes.
private struct AppSurface: ViewModifier {
    @ObservedObject private var settings = AppSettings.shared
    let panel: Bool

    func body(content: Content) -> some View {
        let palette = ThemePalette.direction(settings.visualTheme, skin: settings.colorSkin)
        content
            .tint(palette.accent.color)
            .accentColor(palette.accent.color)
            .scrollContentBackground(.hidden)
            .background(panel ? Theme.Surface.controlBackground : Theme.Surface.windowBackground)
    }
}

extension View {
    func portPilotSurface(panel: Bool = false) -> some View {
        modifier(AppSurface(panel: panel))
    }

    /// Sheets have their own presentation root, including those opened from other sheets.
    func themedSheet<Sheet: View>(isPresented: Binding<Bool>, @ViewBuilder content: @escaping () -> Sheet) -> some View {
        sheet(isPresented: isPresented) { content().portPilotSurface() }
    }

    func themedSheet<Item: Identifiable, Sheet: View>(item: Binding<Item?>,
                                                       @ViewBuilder content: @escaping (Item) -> Sheet) -> some View {
        sheet(item: item) { value in content(value).portPilotSurface() }
    }
}
