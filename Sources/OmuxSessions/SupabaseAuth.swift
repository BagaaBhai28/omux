import CryptoKit
import Foundation

public struct SupabaseProject: Codable, Equatable, Sendable {
    public let url: URL
    public let publicKey: String

    public init(url input: String, publicKey: String) throws {
        let origin = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let components = URLComponents(string: origin),
              components.scheme?.lowercased() == "https",
              let host = components.host?.lowercased(), host.hasSuffix(".supabase.co"),
              components.user == nil, components.password == nil, components.port == nil,
              components.path.isEmpty || components.path == "/",
              components.query == nil, components.fragment == nil else {
            throw BrowserAuthError.invalidProjectURL
        }

        let reference = String(host.dropLast(".supabase.co".count))
        guard !reference.isEmpty, reference.utf8.allSatisfy({ (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }),
              let url = URL(string: "https://\(host)") else {
            throw BrowserAuthError.invalidProjectURL
        }

        let key = publicKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let validPublishableKey = key.hasPrefix("sb_publishable_") && key.count > "sb_publishable_".count
            && key.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95 })
        guard validPublishableKey || Self.isAnonKey(key, reference: reference) else {
            throw BrowserAuthError.invalidPublicKey
        }
        self.url = url
        self.publicKey = key
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(url: values.decode(URL.self, forKey: .url).absoluteString,
                      publicKey: values.decode(String.self, forKey: .publicKey))
    }

    private static func isAnonKey(_ key: String, reference: String) -> Bool {
        let parts = key.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3, parts.allSatisfy({ !$0.isEmpty }), key.utf8.allSatisfy({
            (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95 || $0 == 46
        }) else { return false }
        var payload = parts[1].replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        payload += String(repeating: "=", count: (4 - payload.count % 4) % 4)
        guard let bytes = Data(base64Encoded: payload),
              let claims = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any] else { return false }
        return claims["role"] as? String == "anon" && claims["ref"] as? String == reference
    }

    public static let omnix: Self? = {
        let resource = Bundle.main.url(forResource: "OmnixAccount", withExtension: "json")
        guard let url = resource ?? Bundle.module.url(forResource: "OmnixAccount", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }()

    public func endpoint(_ name: String, query: [URLQueryItem] = []) -> URL {
        let endpoint = url.appending(path: "auth/v1").appending(path: name)
        return query.isEmpty ? endpoint : endpoint.appending(queryItems: query)
    }
}

public struct BrowserSignInAttempt: Sendable {
    public static let scheme = "app.omux.desktop"
    public static let redirectPattern = "\(scheme)://auth/callback/*"
    public static let lifetime: TimeInterval = 600

    public enum Result: Equatable, Sendable {
        case code(String)
        case denied
    }

    public let id = UUID()
    let callbackScheme: String

    public init(scheme: String = Self.scheme) { callbackScheme = scheme }
    public let verifier = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0).base64URL }
    let expires = Date().addingTimeInterval(Self.lifetime)

    public var callback: URL {
        // The scheme, host, path, and UUID are all URL-safe.
        URL(string: "\(callbackScheme)://auth/callback/\(id.uuidString.lowercased())")!
    }

    public func authorizationURL(for project: SupabaseProject, chooseAccount: Bool = false) -> URL {
        let challenge = Data(SHA256.hash(data: Data(verifier.utf8))).base64URL
        var query = [
            URLQueryItem(name: "provider", value: "google"),
            URLQueryItem(name: "redirect_to", value: callback.absoluteString),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "code_challenge_method", value: "s256")
        ]
        if chooseAccount { query.append(URLQueryItem(name: "prompt", value: "select_account")) }
        return project.endpoint("authorize", query: query)
    }

    public func result(from url: URL, now: Date = .now) -> Result? {
        guard now < expires, let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme == callbackScheme, parts.host == "auth", parts.percentEncodedPath == callback.path,
              parts.port == nil, parts.user == nil, parts.password == nil else { return nil }
        let items = parts.queryItems ?? []
        var fragment = URLComponents()
        fragment.percentEncodedQuery = parts.percentEncodedFragment
        let errors = ["error", "error_code", "error_description"]
        if (items + (fragment.queryItems ?? [])).contains(where: { errors.contains($0.name) }) {
            return .denied
        }
        guard parts.fragment == nil else { return nil }
        let codes = items.filter { $0.name == "code" }
        guard codes.count == 1, let code = codes.first?.value, !code.isEmpty, code.utf8.count <= 2048,
              code.utf8.allSatisfy({ (33...126).contains($0) }) else { return nil }
        return .code(code)
    }
}

private extension Data {
    var base64URL: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
}

public enum BrowserAuthError: LocalizedError {
    case invalidProjectURL, invalidPublicKey, browserUnavailable, invalidResponse, http(Int), keychain, sessionEnded

    public var errorDescription: String? {
        switch self {
        case .invalidProjectURL: "Enter your hosted Supabase project URL, such as https://your-project.supabase.co."
        case .invalidPublicKey: "Enter the project’s publishable key or legacy anon key."
        case .browserUnavailable: "macOS couldn’t find a default web browser."
        case .invalidResponse: "Supabase returned an unexpected response."
        case .http(let status): "Supabase returned HTTP \(status)."
        case .keychain: "omux couldn’t access the macOS Keychain."
        case .sessionEnded: "Your saved Omnix session has expired or been revoked."
        }
    }
}

// Internal signal used to retry a presence write against the older directory schema.
enum DeviceDirectoryError: Error {
    case legacyPresenceSchema

    static func matches(_ data: Data, status: Int) -> Bool {
        struct Failure: Decodable { let code: String; let message: String }
        guard status == 400, let error = try? JSONDecoder().decode(Failure.self, from: data) else { return false }
        return (error.code == "23502" && error.message.contains("column \"pairing_links\""))
            || (error.code == "23514" && error.message.contains("\"omux_account_devices_pairing_links_check\""))
    }
}

public struct SupabaseIdentity: Codable, Sendable {
    public let id: UUID
    public let email: String?
    private let user_metadata: Metadata?

    private struct Metadata: Codable, Sendable {
        let avatar_url: String?
        let picture: String?
    }

    public var avatarURL: String? { user_metadata?.avatar_url ?? user_metadata?.picture }
}

public struct SupabaseAccountSession: Codable, Sendable {
    public let accessToken: String
    public let refreshToken: String
    public let expiresAt: Date
    public let identity: SupabaseIdentity
}

public struct SupabaseAuthAPI: Sendable {
    public typealias Fetch = @Sendable (URLRequest) async throws -> (Data, URLResponse)
    private struct Tokens: Decodable {
        let access_token: String
        let refresh_token: String
        let expires_in: TimeInterval
        let user: SupabaseIdentity
    }

    private struct AuthFailure: Decodable {
        let error_code: String
    }

    let project: SupabaseProject
    private let fetch: Fetch
    private static let network: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.timeoutIntervalForRequest = 20
        return URLSession(configuration: configuration, delegate: NoAuthRedirects(), delegateQueue: nil)
    }()

    public init(project: SupabaseProject, fetch: Fetch? = nil) {
        self.project = project
        self.fetch = fetch ?? { try await Self.network.data(for: $0) }
    }

    public static func secureData(for request: URLRequest) async throws -> (Data, URLResponse) {
        try await network.data(for: request)
    }

    public func sendEmailCode(_ email: String) async throws {
        let body = try JSONSerialization.data(withJSONObject: ["email": email, "create_user": false])
        _ = try await request(project.endpoint("otp"), method: "POST", body: body)
    }

    public func verifyEmail(_ email: String, code: String) async throws -> SupabaseAccountSession {
        try await tokens(grant: "email", fields: ["email": email, "type": "email", "token": code])
    }

    public func exchange(code: String, verifier: String) async throws -> SupabaseAccountSession {
        try await tokens(grant: "pkce", fields: ["auth_code": code, "code_verifier": verifier])
    }

    public func refresh(_ session: SupabaseAccountSession) async throws -> SupabaseAccountSession {
        try await tokens(grant: "refresh_token", fields: ["refresh_token": session.refreshToken])
    }

    public func identity(for session: SupabaseAccountSession) async throws -> SupabaseIdentity {
        let data = try await request(project.endpoint("user"), token: session.accessToken)
        return try JSONDecoder().decode(SupabaseIdentity.self, from: data)
    }

    public func signOut(_ session: SupabaseAccountSession) async throws {
        let url = project.endpoint("logout", query: [URLQueryItem(name: "scope", value: "local")])
        _ = try await request(url, method: "POST", token: session.accessToken)
    }

    private func tokens(grant: String, fields: [String: String]) async throws -> SupabaseAccountSession {
        let url = grant == "email" ? project.endpoint("verify") : project.endpoint("token", query: [URLQueryItem(name: "grant_type", value: grant)])
        let data = try await request(url, method: "POST", body: JSONEncoder().encode(fields),
                                     refreshing: grant == "refresh_token")
        let response = try JSONDecoder().decode(Tokens.self, from: data)
        guard !response.access_token.isEmpty, !response.refresh_token.isEmpty,
              response.expires_in.isFinite, response.expires_in > 0 else { throw BrowserAuthError.invalidResponse }
        return SupabaseAccountSession(accessToken: response.access_token, refreshToken: response.refresh_token,
                                      expiresAt: Date().addingTimeInterval(response.expires_in), identity: response.user)
    }

    func request(_ url: URL, method: String = "GET", token: String? = nil, body: Data? = nil,
                 preference: String? = nil, refreshing: Bool = false, detectLegacyDirectory: Bool = false) async throws -> Data {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.httpBody = body
        request.setValue(project.publicKey, forHTTPHeaderField: "apikey")
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if body != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        if let preference { request.setValue(preference, forHTTPHeaderField: "Prefer") }
        let (data, response) = try await fetch(request)
        guard let response = response as? HTTPURLResponse else { throw BrowserAuthError.invalidResponse }
        if !(200..<300).contains(response.statusCode) {
            if detectLegacyDirectory, DeviceDirectoryError.matches(data, status: response.statusCode) {
                throw DeviceDirectoryError.legacyPresenceSchema
            }
            if refreshing, let failure = try? JSONDecoder().decode(AuthFailure.self, from: data),
               ["refresh_token_already_used", "refresh_token_not_found", "session_expired", "session_not_found"]
                   .contains(failure.error_code) {
                throw BrowserAuthError.sessionEnded
            }
            throw BrowserAuthError.http(response.statusCode)
        }
        return data
    }
}

private final class NoAuthRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
