import SwiftUI
import UniformTypeIdentifiers

struct SkinControls: View {
    @Environment(\.colorScheme) private var colorScheme
    @Binding var active: InterfaceSkin?
    let darkOnly: Bool
    @State private var draft: InterfaceSkin?
    @State private var importing = false
    @State private var exporting = false
    @State private var failure: String?
    @AccessibilityFocusState private var announceStatus: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(active.map { "Active theme · \($0.name)" } ?? "Using interface colors")
                    .font(.headline)
                    .accessibilityFocused($announceStatus)
                Spacer()
                if active != nil {
                    Button("Restore interface colors") {
                        active = nil
                        announceStatus = true
                    }
                }
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 103), spacing: 10)], spacing: 10) {
                ForEach(InterfaceSkin.examples, id: \.name) { preset in
                    let selected = active == preset
                    Button { draft = preset } label: {
                        VStack(spacing: 6) {
                            SkinMiniature(colors: darkOnly || colorScheme == .dark ? preset.dark : preset.light)
                            HStack(spacing: 4) {
                                if selected { Image(systemName: "checkmark.circle.fill") }
                                Text(preset.name)
                            }.font(.caption.weight(selected ? .bold : .medium))
                        }
                        .padding(4)
                        .contentShape(Rectangle())
                        .overlay(RoundedRectangle(cornerRadius: 10)
                            .stroke(selected ? Theme.paletteAccent : .clear, lineWidth: 2))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Preview \(preset.name) theme")
                    .accessibilityValue(selected ? "Selected" : "")
                }
            }
            if let active, !InterfaceSkin.examples.contains(active) { samples(active) }
            ViewThatFits(in: .horizontal) {
                HStack { actions }
                VStack(alignment: .leading) { actions }
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { result in
            do {
                let url = try result.get()
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                draft = try InterfaceSkin.read(from: url)
            } catch { report(error) }
        }
        .fileExporter(isPresented: $exporting, document: SkinFile(skin: active ?? .padma),
                      contentType: .json, defaultFilename: active == nil ? "Padma" : "PortPilot-skin") {
            if case .failure(let error) = $0 { report(error) }
        }
        .alert("Skin file error", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("OK") { failure = nil }
        } message: { Text(failure ?? "") }
        .themedSheet(isPresented: Binding(get: { draft != nil }, set: { if !$0 { draft = nil } })) {
            if let skin = draft {
                VStack(alignment: .leading, spacing: 16) {
                    Text("Preview · \(skin.name)").font(.title2.bold())
                    samples(skin)
                    Text(darkOnly ? "This interface uses the dark colors. Both sets are saved." :
                            "The colors follow your appearance setting. Layout and fonts stay the same.")
                        .fixedSize(horizontal: false, vertical: true)
                    if let active, active != skin {
                        Text("Applying replaces “\(active.name)” on this Mac.").foregroundStyle(.secondary)
                    }
                    HStack {
                        Spacer()
                        Button("Cancel") { draft = nil }.keyboardShortcut(.cancelAction)
                        Button("Apply theme") {
                            active = skin
                            draft = nil
                            announceStatus = true
                        }.keyboardShortcut(.defaultAction)
                    }
                }
                .padding(22)
                .frame(width: 460)
            }
        }
    }

    @ViewBuilder private var actions: some View {
        Button("Import JSON…") { importing = true }
        Button(active == nil ? "Export Padma…" : "Export skin…") { exporting = true }
    }

    private func report(_ error: Error) {
        if (error as? CocoaError)?.code != .userCancelled { failure = error.localizedDescription }
    }

    private func color(_ rgb: UInt32) -> Color { ThemeColorPair.hex(rgb).color }

    private func samples(_ skin: InterfaceSkin) -> some View {
        HStack(spacing: 10) {
            sample("Light", skin.light, dark: false)
            sample("Dark", skin.dark, dark: true)
        }
    }

    private func sample(_ title: String, _ colors: InterfaceSkin.Colors, dark: Bool) -> some View {
        VStack(spacing: 0) {
            HStack {
                Image(systemName: dark ? "moon.fill" : "sun.max.fill")
                Text(title).font(.headline)
                Spacer()
            }
            .padding(9).background(color(colors.chrome))
            HStack {
                Label("8080", systemImage: "network").font(.body.monospaced())
                Spacer()
                Text("TCP").font(.caption.bold()).foregroundStyle(color(colors.onAccent))
                    .padding(.horizontal, 7).padding(.vertical, 3)
                    .background(color(colors.accent), in: Capsule())
            }
            .foregroundStyle(color(colors.accent))
            .padding(9).background(color(colors.surface), in: RoundedRectangle(cornerRadius: 7))
            .padding(9)
        }
        .foregroundStyle(dark ? Color.white : .black)
        .background(color(colors.window), in: RoundedRectangle(cornerRadius: 10))
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(.secondary.opacity(0.35)))
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isStaticText)
        .accessibilityLabel(String(format: "%@ preview. Accent #%06X on surface #%06X.", title, colors.accent, colors.surface))
    }
}

struct SkinMiniature: View {
    let colors: InterfaceSkin.Colors?

    private func color(_ rgb: UInt32) -> Color { ThemeColorPair.hex(rgb).color }

    var body: some View {
        let accent = colors.map { color($0.accent) } ?? Theme.paletteAccent
        let chrome = colors.map { color($0.chrome) } ?? Theme.Surface.chromeTint
        VStack(spacing: 0) {
            HStack(spacing: 3) {
                ForEach(0..<3) { _ in Circle().fill(accent.opacity(0.65)).frame(width: 4, height: 4) }
                Spacer()
                Capsule().fill(accent).frame(width: 16, height: 4)
            }.padding(6).background(chrome)
            HStack(spacing: 0) {
                VStack(spacing: 5) {
                    Capsule().fill(accent)
                    Capsule().fill(accent.opacity(0.28))
                    Capsule().fill(accent.opacity(0.28))
                }
                .frame(width: 18, height: 21)
                .padding(.horizontal, 4)
                .frame(maxHeight: .infinity).background(chrome)
                VStack(spacing: 4) {
                    RoundedRectangle(cornerRadius: 4).fill(accent)
                        .overlay(Capsule().fill(colors.map { color($0.onAccent) } ?? Theme.Badge.accentText).frame(width: 18, height: 3))
                    RoundedRectangle(cornerRadius: 4).fill(colors.map { color($0.surface) } ?? Theme.Surface.controlBackground)
                        .overlay(Capsule().fill(accent.opacity(0.7)).frame(width: 18, height: 3))
                }.padding(5)
            }.frame(height: 40).background(colors.map { color($0.window) } ?? Theme.Surface.windowBackground)
        }
        .clipShape(RoundedRectangle(cornerRadius: 7))
        .overlay(RoundedRectangle(cornerRadius: 7).stroke(.secondary.opacity(0.25)))
    }
}

private struct SkinFile: FileDocument {
    static let readableContentTypes: [UTType] = [.json]
    let skin: InterfaceSkin
    init(skin: InterfaceSkin) { self.skin = skin }
    init(configuration: ReadConfiguration) throws {
        skin = try InterfaceSkin.parse(configuration.file.regularFileContents ?? Data())
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        try FileWrapper(regularFileWithContents: skin.json())
    }
}
