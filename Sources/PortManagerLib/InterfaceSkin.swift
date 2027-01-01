import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// A skin changes colors only. No paths, resources or actions are evaluated.
public struct InterfaceSkin: Equatable, Sendable {
    public static let byteLimit = 16 * 1024
    public let name: String
    public let light: Colors
    public let dark: Colors

    public struct Colors: Equatable, Sendable {
        public let window, surface, chrome, accent, onAccent: UInt32

        fileprivate var fields: [String: String] {
            ["window": window, "surface": surface, "chrome": chrome,
             "accent": accent, "onAccent": onAccent].mapValues { String(format: "#%06X", $0) }
        }
    }

    public static let padma = InterfaceSkin(
        name: "Padma",
        light: Colors(window: 0xF2F4FF, surface: 0xFFFFFF, chrome: 0xE6EBFF,
                      accent: 0x4136BD, onAccent: 0xFFFFFF),
        dark: Colors(window: 0x090D24, surface: 0x161D40, chrome: 0x101532,
                     accent: 0x77F1D2, onAccent: 0x07182A)
    )

    public static let monsoon = InterfaceSkin(
        name: "Monsoon",
        light: Colors(window: 0xECF7FA, surface: 0xFFFFFF, chrome: 0xDDF0F3,
                      accent: 0x005C65, onAccent: 0xFFFFFF),
        dark: Colors(window: 0x081C22, surface: 0x102B33, chrome: 0x0B2229,
                     accent: 0x7ED8FA, onAccent: 0x06242D)
    )

    public static let sandalwood = InterfaceSkin(
        name: "Sandalwood",
        light: Colors(window: 0xFFF8EA, surface: 0xFFFEFA, chrome: 0xF8ECD3,
                      accent: 0x823917, onAccent: 0xFFFFFF),
        dark: Colors(window: 0x21170F, surface: 0x33241C, chrome: 0x2B1D13,
                     accent: 0xF8C47A, onAccent: 0x2C1609)
    )

    public static let amethyst = InterfaceSkin(
        name: "Amethyst",
        light: Colors(window: 0xFBF4FF, surface: 0xFFFCFF, chrome: 0xF1E3F8,
                      accent: 0x802475, onAccent: 0xFFFFFF),
        dark: Colors(window: 0x1B1023, surface: 0x2F1D38, chrome: 0x24152E,
                     accent: 0xF8ADDF, onAccent: 0x321331)
    )

    public static let astra = InterfaceSkin(
        name: "Astra",
        light: Colors(window: 0xEAF1FF, surface: 0xF8FAFF, chrome: 0xDDE6FA,
                      accent: 0x263FA5, onAccent: 0xFFFFFF),
        dark: Colors(window: 0x070D1E, surface: 0x101A35, chrome: 0x171C3F,
                     accent: 0x80E7FF, onAccent: 0x081526)
    )

    public static let examples: [Self] = [.astra, .padma, .monsoon, .sandalwood, .amethyst]

    private struct Invalid: LocalizedError {
        let errorDescription: String?
        init(_ reason: String) { errorDescription = reason }
    }

    private struct Document: Codable {
        let version: Int
        let name: String
        let light, dark: [String: String]
    }

    public func json() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(Document(version: 1, name: name, light: light.fields, dark: dark.fields))
    }

    public static func parse(_ data: Data) throws -> Self {
        guard data.count <= byteLimit else { throw Invalid("Choose a JSON file of 16 KB or less.") }
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              Set(root.keys) == ["version", "name", "light", "dark"],
              let document = try? JSONDecoder().decode(Document.self, from: data) else {
            throw Invalid("Use only version, name, light and dark. Export a skin for an example.")
        }
        guard document.version == 1 else { throw Invalid("Set the skin version to 1.") }
        let name = document.name.trimmingCharacters(in: .whitespaces)
        guard (1...40).contains(name.count), name.utf8.count <= 256,
              name.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil else {
            throw Invalid("Use a single-line name of 1 to 40 characters.")
        }
        return try Self(name: name, light: colors(document.light, dark: false),
                        dark: colors(document.dark, dark: true))
    }

    private static func colors(_ fields: [String: String], dark: Bool) throws -> Colors {
        let mode = dark ? "dark" : "light"
        func rgb(_ key: String) throws -> UInt32 {
            guard let text = fields[key], text.utf8.count == 7, text.first == "#",
                  text.dropFirst().allSatisfy({ $0.isHexDigit && $0.isASCII }),
                  let value = UInt32(text.dropFirst(), radix: 16) else {
                throw Invalid("Set \(mode).\(key) to a six-digit color such as #5544CC.")
            }
            return value
        }
        let palette = try Colors(window: rgb("window"), surface: rgb("surface"), chrome: rgb("chrome"),
                                 accent: rgb("accent"), onAccent: rgb("onAccent"))
        guard fields.count == 5 else {
            throw Invalid("Use only window, surface, chrome, accent and onAccent in \(mode).")
        }
        guard contrast(palette.accent, palette.onAccent) >= 4.5 else {
            throw Invalid("Increase \(mode) accent and onAccent contrast to at least 4.5 to 1.")
        }
        for (key, color) in [("window", palette.window), ("surface", palette.surface), ("chrome", palette.chrome)] {
            guard contrast(color, dark ? 0xFFFFFF : 0x000000) >= 7 else {
                throw Invalid("\(dark ? "Darken" : "Lighten") \(mode).\(key) for readable text.")
            }
            guard contrast(color, palette.accent) >= 4.5 else {
                throw Invalid("Increase \(mode) accent contrast against \(key) to at least 4.5 to 1.")
            }
        }
        return palette
    }

    private static func contrast(_ a: UInt32, _ b: UInt32) -> Double {
        func luminance(_ color: UInt32) -> Double {
            func channel(_ shift: Int) -> Double {
                let v = Double((color >> shift) & 255) / 255
                return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * channel(16) + 0.7152 * channel(8) + 0.0722 * channel(0)
        }
        let x = luminance(a), y = luminance(b)
        return (max(x, y) + 0.05) / (min(x, y) + 0.05)
    }

    #if canImport(Darwin) || canImport(Glibc)
    public static func read(from url: URL) throws -> Self {
        let invalid = Invalid("Choose a readable, regular JSON file on this Mac.")
        guard url.isFileURL, (url.host ?? "").isEmpty else { throw invalid }
        let fd = open(url.path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw invalid }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw invalid }
        return try parse(handle.read(upToCount: byteLimit + 1) ?? Data())
    }
    #endif
}
