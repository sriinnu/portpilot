import Foundation

public struct HTTPHandshake: Sendable {
    public let version: String
    public let cipherSuite: String
    public let applicationProtocol: String?
}

/// Kept separately from HTTPInspectionSnapshot so summary readers never get content.
public struct HTTPExchangeDetails: Sendable {
    public let id: UUID
    public let clientTLS: HTTPHandshake?
    public let serviceTLS: HTTPHandshake?
    public internal(set) var request: HTTPMessageDetail
    public internal(set) var informational: [HTTPMessageDetail] = []
    public internal(set) var omittedInformational = 0
    public internal(set) var response: HTTPMessageDetail?

    var retainedBytes: Int { request.body.count + (response?.body.count ?? 0) }
}

public struct HTTPMessageDetail: Sendable {
    public enum State: Sendable { case receiving, complete, interrupted }

    public struct Field: Sendable, Equatable {
        public let name: String
        public let value: String

        init(name: String, value: String) {
            self.name = name
            if Self.isSensitive(name) {
                self.value = "[redacted]"
            } else if ["location", "referer", "content-location"].contains(name.lowercased()) {
                self.value = Self.maskQuery(value)
            } else {
                self.value = value
            }
        }

        private static func isSensitive(_ key: String) -> Bool {
            let key = (key.removingPercentEncoding ?? key).lowercased().filter(\.isLetter)
            return ["auth", "cookie", "token", "secret", "password", "passwd", "apikey", "accesskey",
                    "privatekey", "credential", "session", "csrf", "xsrf", "signature"].contains {
                key.contains($0)
            } || ["key", "code", "sig", "pwd"].contains(key)
        }

        static func maskQuery(_ target: String) -> String {
            guard let mark = target.firstIndex(of: "?") else { return target }
            let pairs = target[target.index(after: mark)...].split(separator: "&", omittingEmptySubsequences: false)
            let filtered = pairs.map { pair -> String in
                guard let separator = pair.firstIndex(of: "=") else { return String(pair) }
                let key = String(pair[..<separator])
                return isSensitive(key) ? key + "=[redacted]" : String(pair)
            }
            return String(target[...mark]) + filtered.joined(separator: "&")
        }
    }

    public static let bodyLimit = 1_048_576
    public let startLine: String
    public let headers: [Field]
    public internal(set) var trailers: [Field] = []
    /// Transfer framing removed. Content encoding is preserved.
    public internal(set) var body = Data()
    public internal(set) var bodyByteCount = 0
    public internal(set) var state: State = .receiving
    public var isTruncated: Bool { body.count < bodyByteCount }
}
