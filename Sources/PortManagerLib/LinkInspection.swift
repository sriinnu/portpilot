import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// Structural checks only. The result deliberately cannot reconstruct the
/// original URL or expose its path, query, credentials or fragment.
struct LinkInspection: Equatable {
    let host: String
    let scheme: String
    let port: Int
    let warnings: [String]
    let matchesExpected: Bool?

    enum Problem: String, Error {
        case malformed = "Paste a complete HTTP or HTTPS address without spaces or hidden characters."
        case ambiguous = "The destination is ambiguous. Check the spelling and encoding of the host and port."
        case expected = "Enter only the expected domain, for example example.org."
    }

    static func check(_ input: String, expecting domain: String = "") throws -> Self {
        guard input.utf8.count <= 8192, !input.contains("\\"),
              !input.unicodeScalars.contains(where: {
                  CharacterSet.whitespacesAndNewlines.contains($0) || CharacterSet.controlCharacters.contains($0)
              }), let separator = input.range(of: "://") else { throw Problem.malformed }
        let scheme = input[..<separator.lowerBound].lowercased()
        guard scheme == "http" || scheme == "https" else { throw Problem.malformed }
        let authority = input[separator.upperBound...].prefix { !"/?#".contains($0) }
        let fields = authority.split(separator: "@", omittingEmptySubsequences: false)
        guard fields.count <= 2, let destination = fields.last, !destination.isEmpty,
              !destination.contains("%"), !destination.hasSuffix(":"),
              let components = URLComponents(string: input), components.scheme?.lowercased() == scheme,
              let parsed = components.url?.host?.lowercased(), !parsed.isEmpty,
              parsed.utf8.allSatisfy({ $0 < 128 }) else { throw Problem.ambiguous }
        // Foundation versions differ on retaining IPv6 brackets in URL.host.
        let ascii = parsed.contains(":") && !parsed.hasPrefix("[") ? "[\(parsed)]" : parsed

        let standardPort = scheme == "https" ? 443 : 80
        let port = components.port ?? standardPort
        guard (1...65535).contains(port) else { throw Problem.ambiguous }
        let rawHost: Substring
        if let colon = destination.lastIndex(of: ":"), !destination.hasSuffix("]") {
            let digits = destination[destination.index(after: colon)...]
            guard digits.utf8.allSatisfy({ (48...57).contains($0) }),
                  Int(digits) == components.port else { throw Problem.ambiguous }
            rawHost = destination[..<colon]
        } else {
            rawHost = destination
        }

        let host = ascii.hasSuffix(".") ? String(ascii.dropLast()) : ascii
        let isIP = isAddress(host)
        guard isIP || validDomain(host) else { throw Problem.ambiguous }
        if rawHost.isASCIIHost && rawHost.lowercased() != ascii { throw Problem.ambiguous }
        var warnings: [String] = []
        var matches: Bool?
        if !domain.isEmpty {
            let expected = domain.lowercased()
            guard validDomain(expected), expected.contains("."), !isAddress(expected) else { throw Problem.expected }
            matches = host == expected || host.hasSuffix("." + expected)
            if matches == false { warnings.append("The host is outside the domain you expected.") }
        }
        if fields.count == 2 { warnings.append("Anything before @ is login information, not the destination.") }
        if !rawHost.isASCIIHost || host.split(separator: ".").contains(where: { $0.hasPrefix("xn--") }) {
            warnings.append("Internationalized name. Check the ASCII spelling for lookalike characters.")
        }
        if isIP { warnings.append("The link goes directly to an IP address.") }
        if scheme == "http" { warnings.append("HTTP sends data without TLS encryption.") }
        if port != standardPort { warnings.append("Unusual port for \(scheme.uppercased()).") }
        if let query = components.percentEncodedQuery?.removingPercentEncoding?.lowercased(), query.contains("://") {
            warnings.append("The query contains another address. It may redirect elsewhere.")
        }
        return Self(host: host, scheme: scheme, port: port, warnings: warnings, matchesExpected: matches)
    }

    private static func validDomain(_ name: String) -> Bool {
        let labels = name.split(separator: ".", omittingEmptySubsequences: false)
        guard name.utf8.count <= 253, let last = labels.last,
              last.utf8.contains(where: { (97...122).contains($0) }),
              !(last.hasPrefix("0x") && last.dropFirst(2).allSatisfy(\.isHexDigit)) else { return false }
        return labels.allSatisfy { part in
            (1...63).contains(part.utf8.count) && part.first != "-" && part.last != "-" &&
                part.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }
        }
    }

    private static func isAddress(_ host: String) -> Bool {
        var v4 = in_addr()
        var v6 = in6_addr()
        if host.hasPrefix("["), host.hasSuffix("]") {
            return inet_pton(AF_INET6, String(host.dropFirst().dropLast()), &v6) == 1
        }
        return inet_pton(AF_INET, host, &v4) == 1
    }
}

private extension Substring {
    var isASCIIHost: Bool { utf8.allSatisfy { $0 < 128 } }
}
