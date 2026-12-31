#if os(macOS)
import Foundation
import Darwin

/// A display-only projection of a single remote observation. No raw provider
/// report, page content, cookies, scan URL, query string or scan ID is retained.
struct WebsiteReport: Sendable {
    typealias Object = [String: Any]
    enum Failure: Error {
        case malformed, mismatch, visibility, oversized, credentials, limit, timeout, denied, failed
    }

    struct Peer: Identifiable, Sendable {
        let ip: String
        let country: String?
        let region: String?
        let city: String?
        let asn: String?
        let network: String?
        let observed: Bool
        var id: String { ip }
        var family: String { ip.contains(":") ? "IPv6" : "IPv4" }
    }

    struct TLS: Sendable {
        let issuer: String?
        let subject: String?
        let version: String?
        let cipher: String?
        let state: String?
        let start: Date?
        let end: Date?
    }

    struct Hop: Sendable {
        let address: String
        let host: String
        let port: Int
        let status: Int?
        let peers: [Peer]
        let tls: TLS?
    }

    let hops: [Hop]
    let submitted: String
    let apex: String?
    let observedAt: Date?
    let findings: [String]
    let flagged: Bool?
    let incomplete: Bool
    var registered: Date?

    static let maxBytes = 12 * 1024 * 1024

    static func parse(_ data: Data, expected: RemoteDestination, id: UUID? = nil,
                      countries: EndpointCountries?) throws -> Self {
        guard data.count <= maxBytes else { throw Failure.oversized }
        guard let root = try JSONSerialization.jsonObject(with: data) as? Object,
              let task = root["task"] as? Object, let url = task["url"] as? String,
              let origin = try? RemoteDestination(url), !origin.removedParameters,
              origin.address == expected.address,
              let page = root["page"] as? Object, let finalURL = page["url"] as? String,
              let last = Destination(finalURL) else { throw Failure.mismatch }
        if let id {
            guard uuid(task) == id else { throw Failure.mismatch }
            guard (task["visibility"] as? String)?.lowercased() == "unlisted" else { throw Failure.visibility }
        }
        guard task["success"] as? Bool != false else { throw Failure.failed }
        guard let first = Destination(expected.address) else { throw Failure.malformed }
        let requests = (root["data"] as? Object)?["requests"] as? [Object] ?? []
        let processors = (root["meta"] as? Object)?["processors"] as? Object ?? [:]
        let metadata = Metadata(processors)
        var chain: [(Destination, Object, Object)] = []
        var frame: String?
        var incomplete = false
        // Only use the main document frame, never third-party frames or resource loads.
        for item in requests {
            guard let request = item["request"] as? Object,
                  (request["type"] as? String)?.lowercased() == "document" else { continue }
            let frameID = request["frameId"] as? String
            let outer = item["response"] as? Object ?? [:]
            let response = outer["response"] as? Object ?? [:]
            let current = response["url"] as? String ?? (request["request"] as? Object)?["url"] as? String
            let redirect = request["redirectResponse"] as? Object ?? [:]
            let prior = (redirect["url"] as? String).flatMap(Destination.init)
            let dest = current.flatMap(Destination.init)
            if frame == nil {
                guard prior?.address == first.address || dest?.address == first.address else { continue }
                frame = frameID
            }
            guard frameID == frame else { continue }
            if let prior {
                if chain.last?.0.address != prior.address {
                    chain.append((prior, redirect, [:]))
                } else if let previous = chain.last, previous.1["status"] == nil {
                    // Some reports keep the redirect only on the next request.
                    chain[chain.count - 1] = (prior, previous.1.merging(redirect) { old, _ in old }, previous.2)
                }
            }
            if let dest {
                // A query-only redirect has the same displayed, redacted URL.
                // Keep both HTTP responses when the scanner recorded a redirect.
                if prior == nil, chain.last?.0.address == dest.address, chain.last?.1["status"] == nil {
                    chain.removeLast()
                }
                chain.append((dest, response, outer))
            }
            // Without a frame ID it is unsafe to join unrelated documents.
            if frameID == nil { incomplete = true; break }
            if chain.count >= 30 { incomplete = true; break }
        }
        if chain.first?.0.address != first.address {
            chain.insert((first, [:], [:]), at: 0)
            incomplete = true
        }
        if chain.last?.0.address != last.address {
            chain.append((last, [:], [:]))
            incomplete = true
        }
        let hops = chain.enumerated().map { n, entry in
            let (destination, response, outer) = entry
            let final = n == chain.count - 1 ? page : [:]
            let port = integer(response["remotePort"], range: 1...65535) ?? destination.port
            let pageIP = ip(final["ip"])
            let current = ip(response["remoteIPAddress"]) ?? pageIP
            var addresses = current.map { [$0] } ?? []
            for address in metadata.dns[destination.host] ?? [] where !addresses.contains(address) {
                if addresses.count >= 32 { incomplete = true; break }
                addresses.append(address)
            }
            let peers = addresses.map { address -> Peer in
                let connected = address == current
                let source = connected && address == pageIP ? final : [:]
                let location = (connected ? outer["geoip"] as? Object : nil) ?? metadata.geo[address] ?? [:]
                let network = (connected ? outer["asn"] as? Object : nil) ?? metadata.asn[address] ?? [:]
                let socket = address.contains(":") ? "[\(address)]:443" : "\(address):443"
                let local = EndpointCountries.region(of: socket, using: countries)
                let iso = text(location["country"] ?? source["country"])?.uppercased()
                let code = iso.flatMap { $0.utf8.count == 2 && $0 != "ZZ" && $0.utf8.allSatisfy { (65...90).contains($0) } ? $0 : nil }
                let number = text(network["asn"] ?? source["asn"])
                return Peer(ip: address, country: local == .local ? nil : (code ?? local.code),
                            region: local == .local ? nil : text(location["region"]),
                            city: local == .local ? nil : text(location["city"] ?? source["city"]),
                            asn: number.map { $0.uppercased().hasPrefix("AS") ? $0 : "AS" + $0 },
                            network: text(network["org"] ?? network["name"] ?? network["description"] ?? source["asnname"]),
                            observed: connected)
            }
            return Hop(address: destination.address, host: destination.host, port: port,
                       status: integer(response["status"] ?? final["status"], range: 100...599),
                       peers: peers, tls: destination.secure ? tls(response, final) : nil)
        }
        let overall = (root["verdicts"] as? Object)?["overall"] as? Object
        let flagged = overall?["hasVerdicts"] as? Bool == false ? nil : overall?["malicious"] as? Bool
        var warnings: [String] = []
        if hops.contains(where: { $0.address.hasPrefix("http://") }) { warnings.append("The path includes unencrypted HTTP.") }
        if hops.contains(where: { $0.host != first.host }) { warnings.append("The page changed host during navigation.") }
        if hops.contains(where: { $0.host.split(separator: ".").contains { $0.hasPrefix("xn--") } }) {
            warnings.append("Check the internationalized hostname for lookalike letters.")
        }
        if hops.contains(where: { ["insecure", "broken"].contains($0.tls?.state ?? "") }) {
            warnings.append("The scanner reported a TLS security problem.")
        }
        let apex = text(task["apexDomain"])?.lowercased()
        let validated = apex.flatMap { candidate -> String? in
            guard first.host == candidate || first.host.hasSuffix("." + candidate),
                  let check = try? RemoteDestination("https://" + candidate), check.address == "https://\(candidate)/"
            else { return nil }
            return candidate
        }
        return Self(hops: hops, submitted: first.host, apex: validated, observedAt: date(task["time"]),
                    findings: warnings, flagged: flagged, incomplete: incomplete)
    }

    private struct Destination {
        let address: String
        let host: String
        let port: Int
        let secure: Bool
        init?(_ raw: String) {
            guard let parsed = try? LinkInspection.check(raw), let parts = URLComponents(string: raw),
                  parts.user == nil, parts.password == nil else { return nil }
            host = parsed.host
            port = parsed.port
            secure = parsed.scheme == "https"
            let suffix = port == (secure ? 443 : 80) ? "" : ":\(port)"
            address = "\(parsed.scheme)://\(host)\(suffix)" + (parts.percentEncodedPath.isEmpty ? "/" : parts.percentEncodedPath)
        }
    }

    private struct Metadata {
        var asn: [String: Object] = [:]
        var geo: [String: Object] = [:]
        var dns: [String: [String]] = [:]

        init(_ processors: Object) {
            func records(_ key: String) -> [Object] {
                (processors[key] as? Object)?["data"] as? [Object] ?? []
            }
            for item in records("dns") {
                if let name = text(item["name"])?.lowercased(), let address = ip(item["address"]) {
                    let host = name.hasSuffix(".") ? String(name.dropLast()) : name
                    dns[host, default: []].append(address)
                }
            }
            for item in records("geoip") { if let key = ip(item["ip"]) { geo[key] = item["geoip"] as? Object } }
            for item in records("asn") { if let key = ip(item["ip"]) { asn[key] = item } }
        }
    }

    private static func tls(_ response: Object, _ page: Object) -> TLS? {
        let details = response["securityDetails"] as? Object ?? [:]
        let start = date(details["validFrom"] ?? page["tlsValidFrom"])
        let days = integer(page["tlsValidDays"], range: 1...36500)
        let end = date(details["validTo"]) ?? days.flatMap { start?.addingTimeInterval(Double($0) * 86400) }
        let issuer = text(details["issuer"] ?? page["tlsIssuer"])
        guard issuer != nil || start != nil || !details.isEmpty || response["securityState"] != nil else { return nil }
        return TLS(issuer: issuer, subject: text(details["subjectName"]), version: text(details["protocol"]),
                   cipher: text(details["cipher"]), state: text(response["securityState"]), start: start, end: end)
    }

    static func uuid(_ fields: Object) -> UUID? {
        (fields["uuid"] as? String).flatMap(UUID.init(uuidString:))
    }

    private static func ip(_ raw: Any?) -> String? {
        guard let literal = raw as? String, literal.utf8.count <= 45, !literal.utf8.contains(0) else { return nil }
        let family = literal.contains(":") ? AF_INET6 : AF_INET
        var buffer = in6_addr()
        var output = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        guard inet_pton(family, literal, &buffer) == 1, inet_ntop(family, &buffer, &output, socklen_t(output.count)) != nil else { return nil }
        return String(cString: output)
    }

    static func date(_ raw: Any?) -> Date? {
        if let number = raw as? NSNumber, (1...4102444800).contains(number.doubleValue) {
            return Date(timeIntervalSince1970: number.doubleValue)
        }
        guard let string = raw as? String, string.count <= 40 else { return nil }
        let parser = ISO8601DateFormatter()
        if string.count == 10 { return parser.date(from: string + "T00:00:00Z") }
        if let date = parser.date(from: string) { return date }
        parser.formatOptions.insert(.withFractionalSeconds)
        return parser.date(from: string)
    }

    private static func integer(_ raw: Any?, range: ClosedRange<Int>) -> Int? {
        guard let number = text(raw).flatMap(Int.init), range.contains(number) else { return nil }
        return number
    }

    private static func text(_ raw: Any?) -> String? {
        if let number = raw as? NSNumber { return number.stringValue }
        guard let value = raw as? String, !value.isEmpty, value.utf8.count <= 256,
              !value.unicodeScalars.contains(where: { $0.properties.generalCategory == .format || $0.properties.generalCategory == .control }) else { return nil }
        return value
    }
}
#endif
