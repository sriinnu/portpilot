import CoreLocation
import SwiftUI
import UniformTypeIdentifiers

/// The dot map is a schematic. Place the country pin near its representative
/// point, never at the position of a person or a purported server address.
private enum CountryPoints {
    static let positions: [String: CGPoint] = {
        var result: [String: CGPoint] = [:]
        // The system zone table gives approximate coordinates even for small islands.
        if let source = try? String(contentsOfFile: "/usr/share/zoneinfo/zone.tab", encoding: .utf8) {
            for line in source.split(separator: "\n") where !line.hasPrefix("#") {
                let fields = line.split(separator: "\t")
                guard fields.count >= 2 else { continue }
                let code = String(fields[0]), pair = fields[1]
                guard result[code] == nil, let split = pair.dropFirst().firstIndex(where: { "+-".contains($0) }),
                      let lat = Double(pair[..<split].prefix(3)), let lon = Double(pair[split...].prefix(4))
                else { continue }
                result[code] = project(latitude: lat, longitude: lon)
            }
        }
        // Align large countries and clustered markers with the hand-drawn continents.
        for (code, x, y) in [
            ("US",126,82), ("CA",137,47), ("MX",140,107), ("BR",225,156), ("AR",211,190),
            ("GB",319,58), ("IE",309,62), ("DE",348,66), ("NL",337,61), ("FR",331,75),
            ("CH",342,74), ("AT",354,74), ("ES",317,85), ("IT",351,83), ("PL",362,63),
            ("FI",371,41), ("SE",355,46), ("NO",343,43), ("RU",490,42), ("TR",385,83),
            ("CN",523,83), ("IN",476,108), ("JP",604,80), ("KR",577,84), ("HK",547,101),
            ("SG",537,137), ("ID",557,146), ("AU",595,177), ("NZ",658,200), ("ZA",375,171),
            ("AE",438,100), ("IL",398,92), ("EG",385,102), ("TW",566,102), ("VN",535,115)
        ] { result[code] = CGPoint(x: x, y: y) }
        return result
    }()

    static func project(latitude: Double, longitude: Double) -> CGPoint {
        CGPoint(x: min(685, max(15, 329 + longitude * 1.94)),
                y: min(215, max(12, 134 - latitude * 1.31)))
    }
}

@MainActor
final class MacMapLocation: NSObject, ObservableObject, @preconcurrency CLLocationManagerDelegate {
    enum State: Equatable {
        case hidden, authorizing, locating, visible(CGPoint), permissionPending, denied, unavailable

        var inProgress: Bool { self == .authorizing || self == .locating }
    }

    @Published private(set) var state: State = .hidden
    private var manager: CLLocationManager?
    private var deadline: Task<Void, Never>?

    func show() {
        guard manager == nil else { return }
        state = .authorizing
        let manager = CLLocationManager()
        manager.desiredAccuracy = kCLLocationAccuracyThreeKilometers
        self.manager = manager
        manager.delegate = self
        if manager.authorizationStatus == .notDetermined {
            startDeadline(endingWith: .permissionPending)
            manager.requestWhenInUseAuthorization()
        } else {
            advance(manager)
        }
    }

    func hide() {
        finish(.hidden)
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        advance(manager)
    }

    private func advance(_ manager: CLLocationManager) {
        guard self.manager === manager else { return }
        switch manager.authorizationStatus {
        case .notDetermined:
            break
        case .authorizedAlways, .authorizedWhenInUse:
            guard state != .locating else { return }
            state = .locating
            startDeadline(endingWith: .unavailable)
            manager.requestLocation()
        case .denied, .restricted:
            finish(.denied)
        @unknown default:
            finish(.unavailable)
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard self.manager === manager else { return }
        let point = locations.last.flatMap { Self.mapPoint(for: $0, now: Date()) }
        finish(point.map(State.visible) ?? .unavailable)
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: any Error) {
        guard self.manager === manager else { return }
        finish((error as? CLError)?.code == .denied ? .denied : .unavailable)
    }

    static func mapPoint(for location: CLLocation, now: Date) -> CGPoint? {
        let coordinate = location.coordinate
        guard CLLocationCoordinate2DIsValid(coordinate), location.horizontalAccuracy >= 0,
              abs(location.timestamp.timeIntervalSince(now)) <= 60 else { return nil }
        let latitude = (coordinate.latitude * 4).rounded() / 4
        let longitude = (coordinate.longitude * 4).rounded() / 4
        return CountryPoints.project(latitude: latitude, longitude: longitude)
    }

    private func finish(_ state: State) {
        deadline?.cancel()
        deadline = nil
        manager?.delegate = nil
        manager?.stopUpdatingLocation()
        manager = nil
        self.state = state
    }

    private func startDeadline(endingWith outcome: State) {
        deadline?.cancel()
        deadline = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(30)) } catch { return }
            guard !Task.isCancelled else { return }
            self?.finish(outcome)
        }
    }
}

@MainActor
final class CountryStore: ObservableObject {
    lazy var macLocation = MacMapLocation()
    @Published private(set) var index: EndpointCountries?
    @Published private(set) var loading = false
    @Published var error: String?
    private var started = false

    func start() async {
        guard !started else { return }
        started = true
        // A bad or missing user override must leave the bundled map usable.
        if let asset = NSDataAsset(name: "CountryRanges") {
            index = try? EndpointCountries(bundled: asset.data)
        }
        await load()
    }

    func choose() {
        let picker = NSOpenPanel()
        picker.allowedContentTypes = [.commaSeparatedText]
        picker.message = "Choose an uncompressed DB-IP Country Lite CSV. PortPilot keeps a private copy for offline lookups."
        guard picker.runModal() == .OK, let file = picker.url else { return }
        Task { await load(from: file) }
    }

    private func load(from file: URL? = nil) async {
        guard !loading else { return }
        loading = true
        defer { loading = false }
        do {
            let value = try await Task.detached(priority: .utility) { () throws -> EndpointCountries? in
                let base = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                       appropriateFor: nil, create: false)
                let local = base.appendingPathComponent("PortPilot/Countries/ranges.csv")
                let chosen = file ?? local
                guard file != nil || FileManager.default.fileExists(atPath: local.path) else {
                    return nil
                }
                let flags = try chosen.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
                guard flags.isRegularFile == true, let size = flags.fileSize,
                      size > 0, size <= EndpointCountries.maxBytes else { throw EndpointCountries.Invalid.size }
                let input = try FileHandle(forReadingFrom: chosen)
                defer { try? input.close() }
                guard let data = try input.read(upToCount: size + 1), data.count == size else {
                    throw EndpointCountries.Invalid.file
                }
                let parsed = try EndpointCountries(csv: data)
                if file != nil { try SecureFilePermissions.writePrivateData(data, to: local) }
                return parsed
            }.value
            if let value { index = value }
        } catch {
            self.error = "Couldn’t load the country data. Choose a sorted DB-IP Country Lite CSV up to 96 MB. The previous map is unchanged."
        }
    }
}

struct MapViewport: Equatable {
    var zoom: CGFloat = 1
    var offset = CGSize.zero

    func panned(_ direction: MoveCommandDirection, within size: CGSize) -> Self {
        let step: CGSize
        switch direction {
        case .left: step = CGSize(width: size.width / 4, height: 0)
        case .right: step = CGSize(width: -size.width / 4, height: 0)
        case .up: step = CGSize(width: 0, height: size.height / 4)
        case .down: step = CGSize(width: 0, height: -size.height / 4)
        @unknown default: return self
        }
        return changed(translation: step, within: size)
    }

    func changed(factor: CGFloat = 1, translation: CGSize = .zero, within size: CGSize) -> Self {
        let scale = min(8, max(1, zoom * factor))
        func limit(_ distance: CGFloat, _ side: CGFloat) -> CGFloat {
            let bound = max(0, (scale - 1) * side / 2)
            return min(bound, max(-bound, distance))
        }
        return Self(zoom: scale, offset: CGSize(
            width: limit(offset.width * scale / zoom + translation.width, size.width),
            height: limit(offset.height * scale / zoom + translation.height, size.height)))
    }
}

struct MacCountryMap: View {
    let groups: [EndpointCountries.Group]
    let selected: EndpointCountries.Region?
    @ObservedObject var location: MacMapLocation
    let select: (EndpointCountries.Group) -> Void

    private var point: CGPoint? {
        if case let .visible(point) = location.state { return point }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                if point != nil || location.state.inProgress {
                    Button(point == nil ? "Cancel" : "Hide This Mac") { location.hide() }
                } else {
                    Button { location.show() } label: {
                        Label("Show This Mac", systemImage: "location")
                    }
                    .help("Ask macOS Location Services for a one-time approximate map pin.")
                }
                if let status {
                    Text(status).foregroundStyle(.secondary)
                }
            }
            .font(.caption)
            .controlSize(.small)
            CountryMap(groups: groups, selected: selected, macPoint: point, select: select)
        }
    }

    private var status: String? {
        switch location.state {
        case .hidden: return nil
        case .authorizing: return "Approve PortPilot’s location request in macOS."
        case .locating: return "Finding this Mac’s approximate location…"
        case .visible: return "Approximate location"
        case .permissionPending: return "Approve the macOS prompt or check Location Services in System Settings, then retry."
        case .denied: return "Allow PortPilot in System Settings → Privacy & Security → Location Services, then try again."
        case .unavailable: return "macOS couldn’t determine this Mac’s location. Try again."
        }
    }
}

struct CountryMap: View {
    typealias Region = EndpointCountries.Region
    struct Pin: Identifiable {
        let id: Region
        let count: Int
    }
    private let groups: [Pin]
    private let selected: Region?
    private let select: (Pin) -> Void
    private let route: [Region?]?
    private let macPoint: CGPoint?

    init(groups: [EndpointCountries.Group], selected: Region?, macPoint: CGPoint?,
         select: @escaping (EndpointCountries.Group) -> Void) {
        self.groups = groups.map { Pin(id: $0.id, count: $0.rows.count) }
        self.selected = selected
        self.select = { pin in
            if let group = groups.first(where: { $0.id == pin.id }) { select(group) }
        }
        route = nil
        self.macPoint = macPoint
    }

    init(pins: [Pin], route: [Region?], selected: Region?, onSelect: @escaping (Region) -> Void) {
        groups = pins
        self.route = route
        self.selected = selected
        select = { onSelect($0.id) }
        macPoint = nil
    }
    @State private var view = MapViewport()
    @GestureState private var pinch: CGFloat = 1
    @GestureState private var drag = CGSize.zero
    @State private var hovered: EndpointCountries.Region?

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let visible = view.changed(factor: pinch, translation: drag, within: size)
            let labels = labelCodes(visible, size)
            ZStack(alignment: .topTrailing) {
                Canvas { context, canvas in
                    var dots = Path()
                    let radius = min(2.6, visible.zoom * 0.4 + (canvas.height > 200 ? 1.1 : 0.65))
                    for point in ConnectionMap.world {
                        let spot = projected(point, visible, canvas)
                        guard CGRect(origin: .zero, size: canvas).contains(spot) else { continue }
                        dots.addEllipse(in: CGRect(x: spot.x - radius, y: spot.y - radius,
                                                   width: radius * 2, height: radius * 2))
                    }
                    context.fill(dots, with: .color(.primary.opacity(0.20)))
                    drawLinks(&context, canvas, visible)
                }
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 4)
                    .updating($drag) { value, state, _ in state = value.translation }
                    .onEnded { view = view.changed(translation: $0.translation, within: size) },
                         including: view.zoom > 1 ? .all : .none)
                .onTapGesture(count: 2) { view = MapViewport() }
                .focusable(view.zoom > 1)
                .onMoveCommand { direction in view = view.panned(direction, within: size) }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Country map")
                .accessibilityHint("Zoom in, then use the arrow keys to pan.")
                .accessibilityActions {
                    if view.zoom > 1 {
                        Button("Pan left") { view = view.panned(.left, within: size) }
                        Button("Pan right") { view = view.panned(.right, within: size) }
                        Button("Pan up") { view = view.panned(.up, within: size) }
                        Button("Pan down") { view = view.panned(.down, within: size) }
                    }
                }
                ForEach(groups.reversed()) { group in
                    if let code = group.id.code, let point = CountryPoints.positions[code] {
                        let spot = projected(point, visible, size)
                        if CGRect(origin: .zero, size: size).contains(spot) {
                            marker(group, code: code, labeled: labels.contains(code)).position(spot)
                                .zIndex(group.id == hovered || group.id == selected ? 2 : 1)
                        }
                    }
                }
                if let macPoint {
                    let spot = projected(macPoint, visible, size)
                    if CGRect(origin: .zero, size: size).contains(spot) {
                        Label("This Mac", systemImage: "laptopcomputer")
                            .font(.caption2.weight(.semibold)).padding(.horizontal, 6).padding(.vertical, 4)
                            .background(.regularMaterial, in: Capsule())
                            .overlay(Capsule().strokeBorder(Theme.paletteAccent))
                            .position(spot).allowsHitTesting(false).zIndex(2.5)
                            .accessibilityLabel("This Mac, approximate location")
                    }
                }
                HStack(spacing: 3) {
                    Button { view = view.changed(factor: 0.66, within: size) } label: { Image(systemName: "minus") }
                        .keyboardShortcut("-").disabled(view.zoom <= 1).help("Zoom out").accessibilityLabel("Zoom out")
                    Button { view = MapViewport() } label: {
                        Text("\(Int(visible.zoom * 100))%").monospacedDigit().frame(minWidth: 35)
                    }.keyboardShortcut("0").help("Reset zoom and pan").accessibilityLabel("Reset map").accessibilityValue("\(Int(visible.zoom * 100)) percent")
                    Button { view = view.changed(factor: 1.5, within: size) } label: { Image(systemName: "plus") }
                        .keyboardShortcut("=").disabled(view.zoom >= 8).help("Zoom in").accessibilityLabel("Zoom in")
                }
                .controlSize(.small).padding(4).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 9))
                .zIndex(3)
            }
            .clipped()
            .simultaneousGesture(MagnificationGesture()
                .updating($pinch) { value, state, _ in state = value }
                .onEnded { view = view.changed(factor: $0, within: size) })
            .onChange(of: size) { view = view.changed(within: $0) }
            .onChange(of: macPoint) { if $0 != nil { view = MapViewport() } }
        }
    }

    private func projected(_ point: CGPoint, _ view: MapViewport, _ size: CGSize) -> CGPoint {
        CGPoint(x: ((point.x / 700 - 0.5) * view.zoom + 0.5) * size.width + view.offset.width,
                y: ((point.y / 225 - 0.5) * view.zoom + 0.5) * size.height + view.offset.height)
    }

    private func color(_ id: EndpointCountries.Region) -> Color {
        let palette = [Theme.paletteAccent, Theme.Section.cloudflare, Theme.Section.proxy,
                       Theme.Section.local, Theme.Section.database]
        let index = groups.firstIndex { $0.id == id } ?? 0
        return palette[index % palette.count]
    }

    private func drawLinks(_ context: inout GraphicsContext, _ size: CGSize, _ viewport: MapViewport) {
        if let route {
            // A missing observation breaks the path. DNS answers have pins only.
            for (from, to) in zip(route, route.dropFirst()) {
                guard let a = from?.code, let dest = to, let b = dest.code, a != b,
                      let p = CountryPoints.positions[a], let q = CountryPoints.positions[b] else { continue }
                let start = projected(p, viewport, size), end = projected(q, viewport, size)
                var arc = Path()
                arc.move(to: start)
                arc.addQuadCurve(to: end, control: CGPoint(x: (start.x + end.x) / 2,
                    y: min(start.y, end.y) - min(45, abs(end.x - start.x) * 0.22)))
                context.stroke(arc, with: .color(color(dest).opacity(0.85)), style: StrokeStyle(lineWidth: 2, dash: [5, 3]))
            }
            return
        }
        guard let macPoint else { return }
        let start = projected(macPoint, viewport, size)
        for group in groups.prefix(12) {
            guard let code = group.id.code, let point = CountryPoints.positions[code] else { continue }
            let end = projected(point, viewport, size)
            var path = Path()
            path.move(to: start)
            let bend = CGPoint(x: (start.x + end.x) / 2, y: max(4, end.y - abs(start.x - end.x) * 0.28))
            path.addQuadCurve(to: end, control: bend)
            let active = group.id == hovered || group.id == selected
            context.stroke(path, with: .color(color(group.id).opacity(active ? 0.95 : 0.6)),
                           style: StrokeStyle(lineWidth: active ? 2 : 1.2, lineCap: .round))
        }
    }

    private func labelCodes(_ viewport: MapViewport, _ size: CGSize) -> Set<String> {
        var occupied: [CGRect] = []
        var labels: Set<String> = []
        for group in groups {
            guard let code = group.id.code, let point = CountryPoints.positions[code] else { continue }
            let end = projected(point, viewport, size)
            guard CGRect(origin: .zero, size: size).contains(end) else { continue }
            let frame = CGRect(x: end.x - 30, y: end.y - 12, width: 60, height: 24)
            if !occupied.contains(where: { $0.intersects(frame) }) {
                labels.insert(code)
                occupied.append(frame)
            }
        }
        return labels
    }

    private func marker(_ group: Pin, code: String, labeled: Bool) -> some View {
        let noun = route == nil ? "connections" : "addresses"
        let emphasized = selected == group.id || hovered == group.id
        return Button { select(group) } label: {
            HStack(spacing: 4) {
                Circle().fill(color(group.id))
                    .frame(width: 9, height: 9)
                    .overlay(Circle().stroke(.background, lineWidth: 1))
                if emphasized || labeled {
                    Text("\(code) \(group.count)").font(.caption.bold()).monospacedDigit()
                }
            }.padding(5).background(.regularMaterial, in: Capsule())
                .overlay(Capsule().strokeBorder(color(group.id).opacity(emphasized ? 0.95 : 0.55)))
        }
        .buttonStyle(.plain)
        .onHover { inside in hovered = inside ? group.id : nil }
        .help("\(group.id.name) · \(group.count) \(noun) · Show endpoints")
        .accessibilityLabel("\(group.id.name), \(group.count) \(noun), show endpoints")
    }
}
