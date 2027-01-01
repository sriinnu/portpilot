import Foundation
import XCTest
@testable import PortManagerLib

final class InterfaceSkinTests: XCTestCase {
    private func skin(_ edit: (inout [String: Any]) -> Void) throws -> InterfaceSkin {
        var root = try XCTUnwrap(try JSONSerialization.jsonObject(with: InterfaceSkin.padma.json()) as? [String: Any])
        edit(&root)
        return try InterfaceSkin.parse(JSONSerialization.data(withJSONObject: root))
    }

    func testDocumentedExampleAndRoundTrip() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        for skin in InterfaceSkin.examples {
            let path = root.appendingPathComponent("docs/skins/\(skin.name).json")
            XCTAssertEqual(try InterfaceSkin.read(from: path), skin)
            XCTAssertEqual(try InterfaceSkin.parse(skin.json()), skin)
        }
        let custom = try skin { json in
            json["name"] = "  పద్మ  "
            var dark = json["dark"] as? [String: String]
            dark?["accent"] = "#ddccff"
            json["dark"] = dark
        }
        XCTAssertEqual(custom.name, "పద్మ")
        XCTAssertEqual(custom.dark.accent, 0xDDCCFF)
        XCTAssertEqual(try InterfaceSkin.parse(custom.json()), custom)
    }

    func testInvalidHeadersAndUnknownFields() throws {
        for version in [true, "1", 0, 2, 1.1] as [Any] {
            XCTAssertThrowsError(try skin { $0["version"] = version })
        }
        for name in [" ", "two\nlines", "spoof\u{202E}", String(repeating: "a", count: 41)] {
            XCTAssertThrowsError(try skin { $0["name"] = name })
        }
        XCTAssertThrowsError(try skin { $0["font"] = "Menlo" })
        XCTAssertThrowsError(try skin { $0["light"] = nil })
        XCTAssertThrowsError(try InterfaceSkin.parse(Data("[]".utf8)))
        XCTAssertThrowsError(try InterfaceSkin.parse(Data("{".utf8)))
    }

    func testRejectsIncompleteUnsupportedOrIllegibleColorsInBothAppearances() throws {
        for mode in ["light", "dark"] {
            let foreground = mode == "dark" ? "#FFFFFF" : "#000000"
            let background = mode == "dark" ? "#101532" : "#E6EBFF"
            let cases: [(String, String?)] = [
                ("accent", nil), ("window", "#GG0000"), ("chrome", "#+F1234"),
                ("surface", "#123"), ("accent", "112233"), ("window", "#11223344"),
                ("error", "#00AA00"), ("surface", foreground), ("onAccent", foreground),
                ("accent", background)
            ]
            for (key, value) in cases {
                XCTAssertThrowsError(try skin { root in
                    var colors = root[mode] as? [String: String]
                    colors?[key] = value
                    if key == "accent" && value == background { colors?["onAccent"] = foreground }
                    root[mode] = colors
                }, "\(mode).\(key) \(value ?? "missing")")
            }
        }
    }

    func testRegularFileAndSizeLimits() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("test.json")
        let link = dir.appendingPathComponent("link.json")
        var data = try InterfaceSkin.padma.json()
        data += Data(repeating: 32, count: InterfaceSkin.byteLimit - data.count)
        try data.write(to: file)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        XCTAssertEqual(try InterfaceSkin.read(from: file), .padma)
        XCTAssertThrowsError(try InterfaceSkin.read(from: dir))
        XCTAssertThrowsError(try InterfaceSkin.read(from: link))
        XCTAssertThrowsError(try InterfaceSkin.read(from: XCTUnwrap(URL(string: "https://example.invalid/a.json"))))
        data.append(32)
        try data.write(to: file)
        XCTAssertThrowsError(try InterfaceSkin.read(from: file))
    }
}
