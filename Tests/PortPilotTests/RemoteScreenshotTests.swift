#if os(macOS)
import XCTest
import ImageIO
@testable import PortManagerLib

final class RemoteScreenshotTests: XCTestCase {
    let account = String(repeating: "a", count: 32)

    func testReviewedDestinationIsTheOnlySubmittedURL() throws {
        let target = try RemoteDestination("https://Example.org:443/report?token=private#identity")
        XCTAssertTrue(target.removedParameters)
        XCTAssertEqual(target.address, "https://example.org/report")
        let request = try target.request(account: account, token: "fixture")
        XCTAssertEqual(request.url?.absoluteString, "https://api.cloudflare.com/client/v4/accounts/\(account)/browser-run/screenshot")
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertFalse(request.httpShouldHandleCookies)
        let body = try XCTUnwrap(request.httpBody)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
        XCTAssertEqual(object["url"] as? String, target.address)
        XCTAssertEqual(Set(object.keys), ["url", "viewport", "screenshotOptions"])
        let text = String(decoding: body, as: UTF8.self)
        XCTAssertFalse(["private", "identity", "fixture", account].contains { text.contains($0) })
        XCTAssertThrowsError(try target.request(account: "example.org/path", token: "fixture"))
        let invalidHeader = "example" + "\r\n" + "injected"
        XCTAssertThrowsError(try target.request(account: account, token: invalidHeader))
    }

    func testNoLocalURLsOrLoginInformation() {
        for address in ["file:///tmp/private", "ftp://example.org", "http://localhost", "http://localhost.local",
                        "http://localhost.localhost", "http://127.0.0.1", "https://10.0.1.1",
                        "https://[::1]", "https://127.1", "http://2130706433", "https://db.internal",
                        "https://trusted.org@elsewhere.org", "https://a:b@example.org", "https://example.org:8443",
                        "https://example.org/%5c%5celsewhere.org"] {
            XCTAssertThrowsError(try RemoteDestination(address), address)
        }
    }

    func testEphemeralNoRedirectNoCookies() throws {
        let config = RemoteScreenshot.configuration()
        XCTAssertNil(config.urlCache)
        XCTAssertNil(config.httpCookieStorage)
        XCTAssertNil(config.urlCredentialStorage)
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let source = try XCTUnwrap(URL(string: "https://example.invalid"))
        let redirect = try XCTUnwrap(HTTPURLResponse(url: source, statusCode: 302, httpVersion: nil, headerFields: nil))
        let destination = URLRequest(url: try XCTUnwrap(URL(string: "https://other.invalid")))
        var called = false
        let suspended = session.dataTask(with: source)
        RemoteScreenshot().urlSession(session, task: suspended, willPerformHTTPRedirection: redirect, newRequest: destination) {
            called = true
            XCTAssertNil($0)
        }
        XCTAssertTrue(called)
        XCTAssertEqual(suspended.state, .suspended)
        suspended.cancel()
    }

    func testScreenshotMustBeBoundedPNG() throws {
        let source = try XCTUnwrap(URL(string: "https://example.invalid"))
        func check(_ mime: String, _ size: Int) throws {
            let response = try XCTUnwrap(HTTPURLResponse(url: source, statusCode: 200, httpVersion: nil,
                headerFields: ["Content-Type": mime, "Content-Length": String(size)]))
            try RemoteScreenshot.validate(response, expected: source)
        }
        XCTAssertNoThrow(try check("image/png", 100))
        XCTAssertThrowsError(try check("image/png", RemoteScreenshot.maxBytes + 1))
        XCTAssertThrowsError(try check("text/html", 12))
        XCTAssertThrowsError(try RemoteScreenshot.decode(Data("<html>".utf8)))
        XCTAssertThrowsError(try RemoteScreenshot.decode(Data([137,80,78,71,13,10,26,10])))
        let png = NSMutableData()
        let context = try XCTUnwrap(CGContext(data: nil, width: 4, height: 3, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let image = try XCTUnwrap(context.makeImage())
        let output = try XCTUnwrap(CGImageDestinationCreateWithData(png, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(output, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(output))
        let decoded = try RemoteScreenshot.decode(png as Data)
        XCTAssertEqual(decoded.width, 4)
        XCTAssertEqual(decoded.height, 3)
    }
}
#endif
