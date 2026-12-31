#if os(macOS)
import Foundation

/// All transport is pinned to one provider origin. Never follow URLs from
/// the site, the scan response or the submitted link on this machine.
enum WebsiteScanner {
    typealias Failure = WebsiteReport.Failure
    typealias Exchange = (URLRequest) async throws -> (Int, Data)
    typealias Object = WebsiteReport.Object

    static func scan(_ target: RemoteDestination, account: String, token: String,
                     registration: Bool, countries: EndpointCountries?,
                     exchange: Exchange = fetch,
                     wait: () async throws -> Void = { try await Task.sleep(nanoseconds: 4_000_000_000) }) async throws -> WebsiteReport {
        guard account.utf8.count == 32, account.allSatisfy({ $0.isASCII && $0.isHexDigit }),
              (1...512).contains(token.utf8.count), token.utf8.allSatisfy({ (33...126).contains($0) })
        else { throw Failure.credentials }

        func call(_ path: String, body: Data? = nil) async throws -> (Int, Data) {
            try Task.checkCancellation()
            guard let url = URL(string: "https://api.cloudflare.com/client/v4/accounts/\(account)/" + path)
            else { throw Failure.malformed }
            var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
            req.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
            req.setValue("application/json", forHTTPHeaderField: "Accept")
            if let body {
                req.httpMethod = "POST"
                req.setValue("application/json", forHTTPHeaderField: "Content-Type")
                req.httpBody = body
            }
            let (code, data) = try await exchange(req)
            try Task.checkCancellation()
            guard data.count <= WebsiteReport.maxBytes else { throw Failure.oversized }
            switch code {
            case 200, 201, 202, 404: return (code, data)
            case 401, 403: throw Failure.denied
            case 429: throw Failure.limit
            default: throw Failure.failed
            }
        }

        let body = try JSONSerialization.data(withJSONObject: ["url": target.address, "visibility": "Unlisted"])
        let (status, data) = try await call("urlscanner/v2/scan", body: body)
        guard status != 404, let receipt = try JSONSerialization.jsonObject(with: data) as? Object,
              let id = WebsiteReport.uuid(receipt) else { throw Failure.malformed }
        guard (receipt["visibility"] as? String)?.lowercased() == "unlisted" else { throw Failure.visibility }
        func validateEcho(_ object: Object) throws {
            guard let echoed = object["url"] else { return }
            guard let url = echoed as? String, let destination = try? RemoteDestination(url),
                  !destination.removedParameters, destination.address == target.address else { throw Failure.mismatch }
        }
        try validateEcho(receipt)

        for _ in 0..<18 {
            try await wait()
            let (code, response) = try await call("urlscanner/v2/result/" + id.uuidString.lowercased())
            if code == 404 || code == 202 {
                guard let pending = try JSONSerialization.jsonObject(with: response) as? Object,
                      let task = pending["task"] as? Object, WebsiteReport.uuid(task) == id,
                      (task["visibility"] as? String)?.lowercased() == "unlisted",
                      task["success"] as? Bool != false else { throw Failure.failed }
                try validateEcho(task)
                continue
            }
            guard code == 200 else { throw Failure.failed }
            var report = try WebsiteReport.parse(response, expected: target, id: id, countries: countries)
            // Optional, same account and provider. Never send a redirect host.
            if registration, let domain = report.apex,
               let (status, lookup) = try? await call("intel/whois?domain=" + domain), status == 200,
               let root = try? JSONSerialization.jsonObject(with: lookup) as? Object,
               let result = root["result"] as? Object, (result["domain"] as? String)?.lowercased() == domain,
               let created = WebsiteReport.date(result["created_date"]), created <= (report.observedAt ?? Date()) {
                report.registered = created
            }
            try Task.checkCancellation()
            return report
        }
        throw Failure.timeout
    }

    private static func fetch(_ request: URLRequest) async throws -> (Int, Data) {
        let session = URLSession(configuration: RemoteScreenshot.configuration())
        defer { session.invalidateAndCancel() }
        let (bytes, response) = try await session.bytes(for: request, delegate: RemoteScreenshot())
        guard let http = response as? HTTPURLResponse, http.url == request.url else { throw Failure.failed }
        guard [200, 201, 202, 404].contains(http.statusCode) else { return (http.statusCode, Data()) }
        guard http.mimeType == "application/json" else { throw Failure.malformed }
        guard http.expectedContentLength <= WebsiteReport.maxBytes else { throw Failure.oversized }
        var result = Data()
        for try await byte in bytes {
            guard result.count < WebsiteReport.maxBytes else { throw Failure.oversized }
            if result.count.isMultiple(of: 16384) { try Task.checkCancellation() }
            result.append(byte)
        }
        return (http.statusCode, result)
    }
}
#endif
