#if canImport(Network)
import Foundation
import Network

struct ProxyCIDR {
    let bytes: Data
    let prefixLength: Int

    init?(_ value: String) {
        let parts = value.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
        guard let hostPart = parts.first, !hostPart.isEmpty else { return nil }
        let host = String(hostPart)

        if let address = IPv4Address(host) {
            let prefix = parts.count == 2 ? Int(parts[1]) : 32
            guard let prefix, (0...32).contains(prefix) else { return nil }
            self.bytes = address.rawValue
            self.prefixLength = prefix
        } else if let address = IPv6Address(host) {
            let prefix = parts.count == 2 ? Int(parts[1]) : 128
            guard let prefix, (0...128).contains(prefix) else { return nil }
            self.bytes = address.rawValue
            self.prefixLength = prefix
        } else {
            return nil
        }
    }

    func contains(_ host: String) -> Bool {
        let candidate: Data
        if bytes.count == 4, let address = IPv4Address(host) {
            candidate = address.rawValue
        } else if bytes.count == 16, let address = IPv6Address(host) {
            candidate = address.rawValue
        } else {
            return false
        }

        let fullBytes = prefixLength / 8
        let remainingBits = prefixLength % 8
        if fullBytes > 0 && candidate.prefix(fullBytes) != bytes.prefix(fullBytes) { return false }
        guard remainingBits > 0 else { return true }
        let mask = UInt8.max << (8 - remainingBits)
        return (candidate[fullBytes] & mask) == (bytes[fullBytes] & mask)
    }
}

#endif
