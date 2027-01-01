#if canImport(Network) && canImport(Security)
import Foundation
import Network
import Security

/// TLS always terminates at the explicitly selected PortPilot endpoint.
public enum InspectionTransport: Hashable, Sendable {
    case plain
    case httpsToHTTP
    case httpsToHTTPS

    public var usesTLS: Bool { self != .plain }
    public var targetUsesTLS: Bool { self == .httpsToHTTPS }
}

public struct LoopbackCertificate: Sendable {
    public let der: Data
    public let expires: Date

    public var pem: String {
        let body = der.base64EncodedString(options: [.lineLength64Characters, .endLineWithLineFeed])
        return "-----BEGIN CERTIFICATE-----\n\(body)\n-----END CERTIFICATE-----\n"
    }
}

/// An explicit, session-only public certificate for a developer's localhost server.
/// A chain, private key or unrelated PEM object is never accepted.
public struct LocalServiceCertificate: Sendable {
    public static let maxBytes = 32_768
    private let der: Data

    public init(pem: Data) throws {
        guard pem.count <= Self.maxBytes, let text = String(data: pem, encoding: .ascii) else {
            throw ProxyError.invalidServiceCertificate
        }
        let lines = text.split(whereSeparator: \.isNewline)
        guard lines.count >= 3, lines.first == "-----BEGIN CERTIFICATE-----",
              lines.last == "-----END CERTIFICATE-----",
              let data = Data(base64Encoded: lines.dropFirst().dropLast().joined()),
              SecCertificateCreateWithData(nil, data as CFData) != nil
        else { throw ProxyError.invalidServiceCertificate }
        der = data
    }

    fileprivate func matches(_ trust: SecTrust) -> Bool {
        guard SecTrustSetNetworkFetchAllowed(trust, false) == errSecSuccess,
              let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate],
              let leaf = chain.first, SecCertificateCopyData(leaf) as Data == der,
              SecTrustSetAnchorCertificates(trust, [leaf] as CFArray) == errSecSuccess,
              SecTrustSetAnchorCertificatesOnly(trust, true) == errSecSuccess,
              SecTrustSetPolicies(trust, SecPolicyCreateSSL(true, "localhost" as CFString)) == errSecSuccess
        else { return false }
        return SecTrustEvaluateWithError(trust, nil)
    }
}

/// One in-memory server identity per listener. No private key export, CA or Keychain writes.
struct LoopbackHTTPS {
    let certificate: LoopbackCertificate
    let parameters: NWParameters

    init() throws {
        let attributes: [CFString: Any] = [
            kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom,
            kSecAttrKeySizeInBits: 256,
            kSecAttrIsPermanent: false
        ]
        guard let key = SecKeyCreateRandomKey(attributes as CFDictionary, nil),
              let publicKey = SecKeyCopyPublicKey(key),
              let point = SecKeyCopyExternalRepresentation(publicKey, nil) as Data? else {
            throw ProxyError.tlsIdentity
        }
        let now = Date()
        let expires = now.addingTimeInterval(24 * 3600)
        let tbs = LoopbackLeaf.certificate(point: point, from: now.addingTimeInterval(-60), to: expires)
        guard let signature = SecKeyCreateSignature(key, .ecdsaSignatureMessageX962SHA256, tbs as CFData, nil)
        else { throw ProxyError.tlsIdentity }
        let der = LoopbackLeaf.signed(tbs, signature: signature as Data)
        guard let cert = SecCertificateCreateWithData(nil, der as CFData),
              let identity = SecIdentityCreate(nil, cert, key),
              let local = sec_identity_create(identity) else { throw ProxyError.tlsIdentity }
        let tls = Self.options()
        sec_protocol_options_set_local_identity(tls.securityProtocolOptions, local)
        parameters = NWParameters(tls: tls, tcp: NWProtocolTCP.Options())
        certificate = LoopbackCertificate(der: der, expires: expires)
    }

    static func targetParameters(certificate: LocalServiceCertificate?) -> NWParameters {
        let tls = options()
        // The socket always dials 127.0.0.1. Use normal platform trust for localhost.
        sec_protocol_options_set_tls_server_name(tls.securityProtocolOptions, "localhost")
        sec_protocol_options_set_peer_authentication_required(tls.securityProtocolOptions, true)
        if let certificate {
            sec_protocol_options_set_verify_block(tls.securityProtocolOptions, { _, trust, complete in
                complete(certificate.matches(sec_trust_copy_ref(trust).takeRetainedValue()))
            }, DispatchQueue.global(qos: .userInitiated))
        }
        return NWParameters(tls: tls, tcp: NWProtocolTCP.Options())
    }

    static func handshake(_ connection: NWConnection) -> HTTPHandshake? {
        guard let tls = connection.metadata(definition: NWProtocolTLS.definition) as? NWProtocolTLS.Metadata
        else { return nil }
        let metadata = tls.securityProtocolMetadata
        let version = sec_protocol_metadata_get_negotiated_tls_protocol_version(metadata)
        let suite = sec_protocol_metadata_get_negotiated_tls_ciphersuite(metadata)
        let name: String
        switch suite {
        case .AES_128_GCM_SHA256: name = "AES_128_GCM_SHA256"
        case .AES_256_GCM_SHA384: name = "AES_256_GCM_SHA384"
        case .CHACHA20_POLY1305_SHA256: name = "CHACHA20_POLY1305_SHA256"
        default: name = String(format: "0x%04X", suite.rawValue)
        }
        let protocolName = sec_protocol_metadata_get_negotiated_protocol(metadata).map { String(cString: $0) }
        let label: String
        switch version {
        case .TLSv12: label = "TLS 1.2"
        case .TLSv13: label = "TLS 1.3"
        default: label = String(format: "TLS 0x%04X", version.rawValue)
        }
        return HTTPHandshake(version: label, cipherSuite: name, applicationProtocol: protocolName)
    }

    private static func options() -> NWProtocolTLS.Options {
        let tls = NWProtocolTLS.Options()
        sec_protocol_options_set_min_tls_protocol_version(tls.securityProtocolOptions, .TLSv12)
        sec_protocol_options_add_tls_application_protocol(tls.securityProtocolOptions, "http/1.1")
        return tls
    }
}

/// Fixed X.509 v3 leaf layout. Only the serial, dates and P-256 public point vary.
/// Security.framework handles all key operations and the TLS handshake.
private enum LoopbackLeaf {
    private static let algorithm = sequence(field(0x06, [0x2a, 0x86, 0x48, 0xce, 0x3d, 4, 3, 2])) // ecdsaWithSHA256

    static func certificate(point: Data, from start: Date, to end: Date) -> Data {
        let serial = withUnsafeBytes(of: UUID().uuid) { [1] + Array($0) }
        let name = sequence(field(0x31, sequence(field(0x06, [0x55, 4, 3]), field(0x0c, Array("localhost".utf8)))))
        let publicKey = sequence(
            sequence(field(0x06, [0x2a, 0x86, 0x48, 0xce, 0x3d, 2, 1]),   // id-ecPublicKey
                     field(0x06, [0x2a, 0x86, 0x48, 0xce, 0x3d, 3, 1, 7])), // prime256v1
            field(3, [0] + point))
        let critical = field(1, [0xff])
        let extensions = sequence(
            sequence(field(6, [0x55, 0x1d, 19]), critical, field(4, sequence())), // CA false
            sequence(field(6, [0x55, 0x1d, 15]), critical, field(4, field(3, [7, 0x80]))), // digitalSignature
            sequence(field(6, [0x55, 0x1d, 37]), field(4, sequence(field(6, [0x2b, 6, 1, 5, 5, 7, 3, 1])))), // serverAuth
            sequence(field(6, [0x55, 0x1d, 17]), field(4, sequence(
                field(0x82, Array("localhost".utf8)), field(0x87, [127, 0, 0, 1])))))
        return Data(sequence(field(0xa0, field(2, [2])), field(2, serial), algorithm, name,
                             sequence(time(start), time(end)), name, publicKey, field(0xa3, extensions)))
    }

    static func signed(_ data: Data, signature: Data) -> Data {
        Data(sequence(Array(data), algorithm, field(3, [0] + signature)))
    }

    private static func time(_ date: Date) -> [UInt8] {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMddHHmmss'Z'"
        let text = formatter.string(from: date)
        return text.prefix(4) < "2050" ? field(0x17, Array(text.dropFirst(2).utf8)) : field(0x18, Array(text.utf8))
    }

    private static func sequence(_ items: [UInt8]...) -> [UInt8] {
        field(0x30, items.flatMap { $0 })
    }

    private static func field(_ tag: UInt8, _ content: [UInt8]) -> [UInt8] {
        let n = content.count
        if n < 128 { return [tag, UInt8(n)] + content }
        if n < 256 { return [tag, 0x81, UInt8(n)] + content }
        return [tag, 0x82, UInt8(n >> 8), UInt8(n & 255)] + content
    }
}
#endif
