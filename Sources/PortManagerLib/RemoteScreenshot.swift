#if os(macOS)
import Foundation
import ImageIO

/// Constructed before approval. Only the exact ASCII destination displayed in
/// the review step can be sent, even if the source text changes afterward.
struct RemoteDestination: Equatable, Sendable {
    enum Failure: Error { case unsuitable, credentials, response, size, image }
    let address: String
    let removedParameters: Bool

    init(_ input: String) throws {
        let info = try LinkInspection.check(input)
        let labels = info.host.split(separator: ".")
        let privateSuffixes = ["local", "localhost", "internal", "lan", "home", "corp", "onion", "arpa", "invalid", "test"]
        guard labels.count > 1, let suffix = labels.last,
              suffix.count >= 2, suffix.utf8.allSatisfy({ (97...122).contains($0) }),
              !privateSuffixes.contains(String(suffix)), !info.host.contains(":"),
              info.port == (info.scheme == "https" ? 443 : 80),
              let parts = URLComponents(string: input), parts.user == nil, parts.password == nil,
              !parts.percentEncodedPath.lowercased().contains("%5c") else { throw Failure.unsuitable }
        address = "\(info.scheme)://\(info.host)" + (parts.percentEncodedPath.isEmpty ? "/" : parts.percentEncodedPath)
        removedParameters = parts.query != nil || parts.fragment != nil
    }

    func request(account: String, token: String) throws -> URLRequest {
        guard account.utf8.count == 32, account.allSatisfy({ $0.isASCII && $0.isHexDigit }),
              (1...512).contains(token.utf8.count), token.utf8.allSatisfy({ (33...126).contains($0) }),
              let provider = URL(string: "https://api.cloudflare.com/client/v4/accounts/\(account)/browser-run/screenshot")
        else { throw Failure.credentials }
        var request = URLRequest(url: provider, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        request.httpMethod = "POST"
        request.httpShouldHandleCookies = false
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("image/png", forHTTPHeaderField: "Accept")
        request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "url": address, "viewport": ["width": 1280, "height": 800],
            "screenshotOptions": ["type": "png", "fullPage": false] as [String: Any]
        ])
        return request
    }
}

final class RemoteScreenshot: NSObject, URLSessionTaskDelegate {
    static let maxBytes = 6 * 1024 * 1024
    typealias Failure = RemoteDestination.Failure

    // A redirect from the API must never send the Mac to the submitted site.
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    static func configuration() -> URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForResource = 35
        return config
    }

    static func capture(_ destination: RemoteDestination, account: String, token: String) async throws -> CGImage {
        let request = try destination.request(account: account, token: token)
        try Task.checkCancellation()
        let session = URLSession(configuration: configuration())
        defer { session.invalidateAndCancel() }
        let (bytes, response) = try await session.bytes(for: request, delegate: RemoteScreenshot())
        try validate(response, expected: request.url)
        var data = Data()
        for try await byte in bytes {
            guard data.count < maxBytes else { throw Failure.size }
            if data.count.isMultiple(of: 16384) { try Task.checkCancellation() }
            data.append(byte)
        }
        try Task.checkCancellation()
        return try decode(data)
    }

    static func validate(_ response: URLResponse, expected: URL?) throws {
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              http.url == expected, http.mimeType == "image/png" else { throw Failure.response }
        guard response.expectedContentLength <= maxBytes else { throw Failure.size }
    }

    static func decode(_ data: Data) throws -> CGImage {
        guard data.count <= maxBytes, data.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]),
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(source) == 1, CGImageSourceGetStatus(source) == .statusComplete,
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = info[kCGImagePropertyPixelWidth] as? Int, (1...2560).contains(width),
              let height = info[kCGImagePropertyPixelHeight] as? Int, (1...1600).contains(height),
              let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary),
              CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete else { throw Failure.image }
        return image
    }
}
#endif
