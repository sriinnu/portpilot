import Foundation
import Security
#if SWIFT_PACKAGE
@testable import PortManagerLib
#endif

struct FilterReply: Codable {
    let accepted: Bool
    let rules: [FilterReceipt]
    var sites: SiteFirewall?
    var siteSubjects: [FilterSubject]?
    var accountActive: Bool?
}

struct SiteFilterRequest: Codable {
    let version: Int
    let subject: FilterSubject?
    let change: SiteFirewall.Change?
}

@objc protocol FilterBridge {
    // A nil command reads only the current controller's rule counts.
    func update(_ command: Data?, reply: @escaping (Data?) -> Void)
    func updateSites(_ command: Data?, reply: @escaping (Data?) -> Void)
}

enum FilterIdentity {
    static let provider = "com.portpilot.app.filter"
    static let host = "com.portpilot.app"
    static let team: String? = {
        var code: SecCode?
        var executable: SecStaticCode?
        var information: CFDictionary?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecCodeCopyStaticCode(code, [], &executable) == errSecSuccess, let executable,
              SecCodeCopySigningInformation(executable, SecCSFlags(rawValue: kSecCSSigningInformation), &information) == errSecSuccess,
              let team = (information as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String,
              team.range(of: "^[A-Z0-9]{10}$", options: .regularExpression) != nil else { return nil }
        return team
    }()

    static var service: String? { team.map { "\($0).com.portpilot.app.filter.control" } }

    static func require(_ bundle: String, on connection: NSXPCConnection) -> Bool {
        guard let team else { return false }
        let requirement = "anchor apple generic and identifier \"\(bundle)\" and certificate leaf[subject.OU] = \"\(team)\""
        connection.setCodeSigningRequirement(requirement)
        return true
    }
}
