import Foundation

/// nettop -P emits one cumulative counter pair per visible process. Keep only
/// the last sample in memory. A missing process cannot contribute a delta.
struct TrafficSample {
    struct Bytes: Equatable {
        var received: UInt64 = 0
        var sent: UInt64 = 0
        var total: UInt64 { received + sent }
    }

    private let counters: [String: Bytes]

    static func read() throws -> Self? {
        let output = try PortManager().runCommand(
            "/usr/bin/nettop", arguments: ["-P", "-L", "1", "-n", "-x", "-J", "bytes_in,bytes_out"],
            timeout: 4, maxOutputBytes: 512 * 1024
        )
        return Self(csv: output)
    }

    init?(csv: String) {
        var rows = csv.split(whereSeparator: \.isNewline).makeIterator()
        guard let header = rows.next(), header == ",bytes_in,bytes_out," else { return nil }
        var values: [String: Bytes] = [:]
        while let row = rows.next() {
            // Split from the end. A process name can itself contain a comma.
            let parts = row.split(separator: ",", omittingEmptySubsequences: false)
            guard parts.count >= 4, parts.last?.isEmpty == true,
                  let rx = UInt64(parts[parts.count - 3]), let tx = UInt64(parts[parts.count - 2]) else { return nil }
            let key = parts.dropLast(3).joined(separator: ",")
            guard let dot = key.lastIndex(of: "."), Int32(key[key.index(after: dot)...]) != nil,
                  values.updateValue(Bytes(received: rx, sent: tx), forKey: key) == nil else { return nil }
        }
        guard !values.isEmpty else { return nil }
        counters = values
    }

    func change(since previous: Self) -> Bytes? {
        var result = Bytes()
        var matched = false
        for (key, value) in counters {
            guard let old = previous.counters[key],
                  value.received >= old.received, value.sent >= old.sent else { continue }
            let (rx, rxOverflow) = result.received.addingReportingOverflow(value.received - old.received)
            let (tx, txOverflow) = result.sent.addingReportingOverflow(value.sent - old.sent)
            guard !rxOverflow, !txOverflow, tx <= UInt64(Int64.max),
                  rx <= UInt64(Int64.max) - tx else { return nil }
            result = Bytes(received: rx, sent: tx)
            matched = true
        }
        return matched ? result : nil
    }
}
