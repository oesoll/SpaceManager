import Foundation
import CryptoKit
import Security

enum MobileError: LocalizedError {
    case invalid, denied, offline, macClosed, keychain, pairingExpired
    var errorDescription: String? {
        switch self {
        case .invalid: return "sm 연결 링크를 확인해 주세요."
        case .denied: return "연결이 해제됐어요. Mac에서 새 QR을 열어 주세요."
        case .pairingExpired: return "이미 썼거나 만료된 QR이에요. Mac에서 새 QR을 열어 주세요."
        case .offline: return "같은 Wi-Fi에 연결하고 Mac이 깨어 있는지 확인해 주세요."
        case .macClosed: return "Mac에서 sm을 열어 주세요."
        case .keychain: return "기기에 연결 정보를 저장하지 못했어요."
        }
    }
}

struct Access: Codable, Equatable, Sendable {
    /// The Mac's tunnel address, set when the app is built. Without it only Wi-Fi pairing is offered.
    static let host = Bundle.main.object(forInfoDictionaryKey: "SMRemoteHost") as? String ?? ""
    let clientID, clientSecret: String
}

struct Outgoing: Encodable, Sendable {
    let workspace, tab, pane, identity, operation, text: String
}

struct Connection: Codable, Equatable, Sendable {
    let host: String
    let port: Int
    let pin: String
    var token: String
    var access: Access?

    init(invitation link: URL) throws {
        guard let url = URLComponents(url: link, resolvingAgainstBaseURL: false),
              url.scheme == "sm-mobile", url.host == "pair", url.path.isEmpty,
              url.user == nil, url.password == nil, url.port == nil, url.fragment == nil,
              let items = url.queryItems, items.count == 4 else { throw MobileError.invalid }
        func item(_ name: String) -> String? { items.first { $0.name == name }?.value }
        if !Access.host.isEmpty, item("host") == Access.host, let id = item("client"), let secret = item("secret"),
           let code = item("code"), code.count == 43, !id.isEmpty, !secret.isEmpty,
           [id, secret, code].allSatisfy({ value in
               value.count < 256 && value.utf8.allSatisfy { (33...126).contains($0) }
           }) {
            self.host = Access.host
            self.port = 443
            self.token = code
            self.pin = ""
            self.access = Access(clientID: id, clientSecret: secret)
            return
        }
        guard let host = item("host"), Self.allowed(host),
              let port = Int(item("port") ?? ""), (1024...65535).contains(port),
              let pin = item("pin"), pin.count == 64, pin.allSatisfy(\.isHexDigit),
              let token = item("code"), token.count == 43,
              token.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") })
        else { throw MobileError.invalid }
        self.host = host
        self.port = port
        self.pin = pin
        self.token = token
    }

    private static func allowed(_ host: String) -> Bool {
        let parts = host.split(separator: ".", omittingEmptySubsequences: false).compactMap { UInt8($0) }
        guard parts.count == 4, parts.map(String.init).joined(separator: ".") == host else { return false }
        #if targetEnvironment(simulator)
        if host == "127.0.0.1" { return true }
        #endif
        return parts[0] == 10 || (parts[0] == 192 && parts[1] == 168) ||
               (parts[0] == 172 && (16...31).contains(parts[1]))
    }

    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "dev.seol.sm.mobile",
         kSecAttrAccount as String: "mac"]
    }

    static func saved() -> Self? {
        var q = query
        q[kSecReturnData as String] = true
        var data: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &data) == errSecSuccess, let raw = data as? Data else { return nil }
        return try? JSONDecoder().decode(Self.self, from: raw)
    }

    func save() throws {
        let attrs: [String: Any] = [kSecValueData as String: try JSONEncoder().encode(self),
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        var result = SecItemUpdate(Self.query as CFDictionary, attrs as CFDictionary)
        if result == errSecItemNotFound {
            result = SecItemAdd(Self.query.merging(attrs) { _, value in value } as CFDictionary, nil)
        }
        guard result == errSecSuccess else { throw MobileError.keychain }
    }

    static func forget() { SecItemDelete(query as CFDictionary) }
}

private final class PinnedMac: NSObject, URLSessionTaskDelegate {
    let host: String
    let pin: String

    init(_ connection: Connection) {
        host = connection.host
        pin = connection.pin
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let space = challenge.protectionSpace
        if space.host == Access.host, space.authenticationMethod == NSURLAuthenticationMethodServerTrust {
            completionHandler(.performDefaultHandling, nil)
            return
        }
        guard space.host == host, space.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = space.serverTrust,
              let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate], let leaf = chain.first,
              SHA256.hash(data: SecCertificateCopyData(leaf) as Data)
                .map({ String(format: "%02x", $0) }).joined() == pin,
              SecTrustSetAnchorCertificates(trust, [leaf] as CFArray) == errSecSuccess,
              SecTrustSetAnchorCertificatesOnly(trust, true) == errSecSuccess,
              SecTrustEvaluateWithError(trust, nil) else {
            completionHandler(.cancelAuthenticationChallenge, nil)
            return
        }
        completionHandler(.useCredential, URLCredential(trust: trust))
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}

final class MacClient: Sendable {
    let connection: Connection
    private let session: URLSession

    init(_ connection: Connection) {
        self.connection = connection
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 15
        session = URLSession(configuration: config, delegate: PinnedMac(connection), delegateQueue: nil)
    }

    deinit { session.invalidateAndCancel() }

    private func post<T: Encodable>(_ endpoint: String, _ payload: T, local: Bool = false) async throws -> Data? {
        let access = local ? nil : connection.access
        let base = access == nil ? "https://\(connection.host):\(connection.port)" : "https://" + Access.host
        guard let url = URL(string: base + "/v1/" + endpoint) else {
            throw MobileError.invalid
        }
        var request = URLRequest(url: url)
        if let access {
            request.setValue(access.clientID, forHTTPHeaderField: "CF-Access-Client-Id")
            request.setValue(access.clientSecret, forHTTPHeaderField: "CF-Access-Client-Secret")
        }
        request.httpMethod = "POST"
        request.httpBody = try JSONEncoder().encode(payload)
        request.setValue("Bearer " + connection.token, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let (data, response) = try await session.data(for: request)
        switch (response as? HTTPURLResponse)?.statusCode {
        case 200: return data
        case 204: return nil
        case 401: throw endpoint == "pair" ? MobileError.pairingExpired : MobileError.denied
        case 503: throw MobileError.macClosed
        case 409: throw MobileError.invalid
        default: throw MobileError.offline
        }
    }

    func pair(device: String) async throws -> Connection {
        struct Key: Decodable { let token: String }
        var saved = connection
        guard let data = try await post("pair", ["device": device]) else { throw MobileError.invalid }
        saved.token = try JSONDecoder().decode(Key.self, from: data).token
        return saved
    }

    func fetch(_ query: Selection) async throws -> Update? {
        let response: Data?
        do {
            response = try await post("view", query)
        } catch {
            guard !Task.isCancelled, connection.access != nil, !connection.pin.isEmpty,
                  (error as? MobileError) != .denied else { throw error }
            response = try await post("view", query, local: true)
        }
        guard let data = response else { return nil }
        return try JSONDecoder().decode(Update.self, from: data)
    }

    func submit(_ message: Outgoing) async throws -> String {
        struct Receipt: Decodable { let stage: String }
        guard let data = try await post("send", message) else { throw MobileError.offline }
        return try JSONDecoder().decode(Receipt.self, from: data).stage
    }
}
