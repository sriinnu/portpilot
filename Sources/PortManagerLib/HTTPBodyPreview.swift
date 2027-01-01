import Foundation
#if canImport(zlib)
import zlib
#endif
#if canImport(Compression)
import Compression
#endif

/// Decoding is for an explicitly opened message only. Never run on the relay queue.
public struct HTTPBodyPreview: Sendable {
    static let decodedLimit = 2 * 1_048_576
    public let bytes: Data
    public let text: String?
    public let prettyJSON: String?
    public let note: String?

    public init(_ message: HTTPMessageDetail) {
        let encodings = message.headers.filter { $0.name.lowercased() == "content-encoding" }
            .map { $0.value.lowercased() }
        let encoding = encodings.joined(separator: ",")
        if encoding.isEmpty || encoding == "identity" {
            bytes = message.body
            note = nil
        } else if message.state == .complete, !message.isTruncated,
                  let decoded = Self.decode(message.body, encoding: encoding) {
            bytes = decoded
            note = "Decoded \(encoding) · \(decoded.count) bytes"
        } else {
            bytes = message.body
            text = nil
            prettyJSON = nil
            note = "Encoded bytes · incomplete, unsupported, invalid or over the 2 MiB decode limit"
            return
        }
        let binary = bytes.contains { $0 < 32 && $0 != 9 && $0 != 10 && $0 != 13 }
        text = binary ? nil : String(data: bytes, encoding: .utf8)
        // Avoid expanding deeply nested or very large JSON for display.
        if text != nil, message.state == .complete, !message.isTruncated, Self.canFormat(bytes),
           let json = try? JSONSerialization.jsonObject(with: bytes),
           JSONSerialization.isValidJSONObject(json),
           let formatted = try? JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .withoutEscapingSlashes]),
           formatted.count <= Self.decodedLimit {
            prettyJSON = String(data: formatted, encoding: .utf8)
        } else {
            prettyJSON = nil
        }
    }

    // Bound indentation before allocating the pretty-printed representation.
    private static func canFormat(_ bytes: Data) -> Bool {
        guard bytes.count <= 65_536 else { return false }
        var depth = 0
        var inString = false
        var escaped = false
        for byte in bytes {
            if escaped { escaped = false; continue }
            if inString && byte == 92 { escaped = true; continue }
            if byte == 34 { inString.toggle(); continue }
            guard !inString else { continue }
            if byte == 91 || byte == 123 { depth += 1 }
            if byte == 93 || byte == 125 { depth -= 1 }
            if depth > 32 { return false }
        }
        return true
    }

    private static func decode(_ source: Data, encoding: String) -> Data? {
        guard !source.isEmpty else { return nil }
        var buffer = Data(count: decodedLimit + 1)
        let written: Int? = source.withUnsafeBytes { (input: UnsafeRawBufferPointer) in
            buffer.withUnsafeMutableBytes { (output: UnsafeMutableRawBufferPointer) -> Int? in
                guard let src = input.bindMemory(to: UInt8.self).baseAddress,
                      let dst = output.bindMemory(to: UInt8.self).baseAddress else { return nil }
                switch encoding {
                #if canImport(zlib)
                case "gzip", "x-gzip", "deflate":
                    var stream = z_stream()
                    let bits: Int32 = encoding == "deflate" ? 15 : 31
                    guard inflateInit2_(&stream, bits, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK
                    else { return nil }
                    defer { inflateEnd(&stream) }
                    stream.next_in = UnsafeMutablePointer(mutating: src)
                    stream.avail_in = uInt(input.count)
                    stream.next_out = dst
                    stream.avail_out = uInt(output.count)
                    guard inflate(&stream, Z_FINISH) == Z_STREAM_END, stream.avail_in == 0 else { return nil }
                    return Int(stream.total_out)
                #endif
                #if canImport(Compression)
                case "br":
                    var stream = compression_stream(dst_ptr: dst, dst_size: output.count, src_ptr: src,
                                                    src_size: input.count, state: nil)
                    guard compression_stream_init(&stream, COMPRESSION_STREAM_DECODE, COMPRESSION_BROTLI) == COMPRESSION_STATUS_OK
                    else { return nil }
                    defer { compression_stream_destroy(&stream) }
                    stream.src_ptr = src
                    stream.src_size = input.count
                    stream.dst_ptr = dst
                    stream.dst_size = output.count
                    let status = compression_stream_process(&stream, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
                    guard status == COMPRESSION_STATUS_END, stream.src_size == 0 else { return nil }
                    return output.count - stream.dst_size
                #endif
                default: return nil
                }
            }
        }
        guard let written, written <= decodedLimit else { return nil }
        buffer.count = written
        return buffer
    }
}
