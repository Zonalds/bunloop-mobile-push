import Foundation

public struct BunloopPushError: Error, LocalizedError, Sendable {
    public let status: Int
    public let code: String
    public let message: String
    public var errorDescription: String? { message }
}

private final class DirectRequests: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

/// Keep one client per signed-in account. Await signOut before changing the host session.
public actor BunloopMobilePush {
    public typealias Identify = @Sendable (_ challenge: String) async throws -> String

    private struct Bootstrap: Decodable { let challenge: String }
    private struct Grant: Decodable {
        let token: String
        let contactId: String
        let expiresAt: Date
    }
    private struct Failure: Decodable {
        let error: String?
        let message: String?
    }

    private let endpoint: URL
    private let installationId: String
    private let identify: Identify
    private let session: URLSession
    private var grant: Grant?
    private var contactId: String?
    private var tail: Task<Void, Never>?
    private var signingOut = false
    private var reset: Task<Void, Error>?
    private static let storageLock = NSLock()

    public init(
        appId: String,
        apiOrigin: URL = URL(string: "https://app.bunloop.com")!,
        identify: @escaping Identify
    ) throws {
        guard let origin = URLComponents(url: apiOrigin, resolvingAgainstBaseURL: false),
              origin.scheme == "https", origin.host != nil, origin.path.isEmpty,
              origin.user == nil, origin.password == nil, origin.query == nil, origin.fragment == nil,
              !appId.isEmpty, appId.utf8.allSatisfy({
                  (48...57).contains($0) || (65...90).contains($0) ||
                  (97...122).contains($0) || $0 == 45 || $0 == 95
              }) else {
            throw BunloopPushError(status: 0, code: "CONFIGURATION", message: "Use a Bunloop App ID and an exact HTTPS API origin.")
        }
        self.endpoint = apiOrigin.appendingPathComponent("api/v1/notifications/mobile").appendingPathComponent(appId)
        self.installationId = Self.storedInstallationId(key: "bunloop.mobilePush:\(apiOrigin.absoluteString):\(appId)")
        self.identify = identify
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 20
        config.httpShouldSetCookies = false
        self.session = URLSession(configuration: config, delegate: DirectRequests(), delegateQueue: nil)
    }

    private static func storedInstallationId(key: String) -> String {
        storageLock.lock()
        defer { storageLock.unlock() }
        if let id = UserDefaults.standard.string(forKey: key), UUID(uuidString: id) != nil { return id }
        let id = UUID().uuidString.lowercased()
        UserDefaults.standard.set(id, forKey: key)
        return id
    }

    private func call(_ operation: String, _ method: String, body: [String: String]? = nil, bearer: String? = nil) async throws -> Data {
        var request = URLRequest(url: endpoint.appendingPathComponent(operation))
        request.httpMethod = method
        if let bearer { request.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization") }
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONEncoder().encode(body)
        }
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            let failure = try? JSONDecoder().decode(Failure.self, from: data)
            throw BunloopPushError(status: status, code: failure?.error ?? "REQUEST_FAILED",
                                   message: failure?.message ?? "Bunloop Mobile Push request failed.")
        }
        return data
    }

    private func connect() async throws -> String {
        if let grant, grant.expiresAt.timeIntervalSinceNow > 30 { return grant.token }
        let challenge = try JSONDecoder().decode(Bootstrap.self, from: await call("bootstrap", "POST")).challenge
        let assertion = try await identify(challenge)
        let data = try await call("session", "POST", body: ["challenge": challenge, "assertion": assertion], bearer: grant?.token)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { value in
            let container = try value.singleValueContainer()
            let text = try container.decode(String.self)
            let format = ISO8601DateFormatter()
            format.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = format.date(from: text) { return date }
            format.formatOptions = [.withInternetDateTime]
            if let date = format.date(from: text) { return date }
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid grant expiry.")
        }
        let next = try decoder.decode(Grant.self, from: data)
        if let contactId, next.contactId != contactId {
            throw BunloopPushError(status: 409, code: "IDENTITY_CHANGED", message: "Sign out of Mobile Push before switching accounts.")
        }
        contactId = next.contactId
        grant = next
        return next.token
    }

    private func mutate(_ operation: String, _ method: String, providerToken: String? = nil) async throws {
        var fields = ["platform": "ios", "installationId": installationId]
        fields["token"] = providerToken
        let token = try await connect()
        do {
            _ = try await call(operation, method, body: fields, bearer: token)
        } catch let error as BunloopPushError where error.status == 401 {
            grant = nil
            _ = try await call(operation, method, body: fields, bearer: connect())
        }
    }

    private func append(_ work: @escaping @Sendable () async throws -> Void) -> Task<Void, Error> {
        let previous = tail
        let next = Task {
            await previous?.value
            try await work()
        }
        tail = Task { _ = await next.result }
        return next
    }

    public func register(deviceToken: Data) async throws {
        guard !signingOut else { throw Self.closed }
        let token = deviceToken.map { String(format: "%02x", $0) }.joined()
        try await append { try await self.mutate("installation", "PUT", providerToken: token) }.value
    }

    public func unregister() async throws {
        guard !signingOut else { throw Self.closed }
        try await append { try await self.mutate("installation", "DELETE") }.value
    }

    /// Retry a failed sign-out while the old host session is still available.
    public func signOut() async throws {
        signingOut = true
        if let reset { return try await reset.value }
        let task = append { try await self.mutate("reset", "POST") }
        reset = task
        do {
            try await task.value
            grant = nil
        } catch {
            reset = nil
            throw error
        }
    }

    private static let closed = BunloopPushError(status: 0, code: "SIGNING_OUT", message: "Mobile Push is signing out.")

    public static func notificationPath(_ data: [AnyHashable: Any]) -> String? {
        guard data["bunloop"] as? String == "customerPush",
              let path = data["path"] as? String,
              path.utf16.count <= 400, path.hasPrefix("/"), !path.hasPrefix("//"),
              !path.unicodeScalars.contains(where: { $0.value <= 32 || $0.value == 127 || $0.value == 92 })
        else { return nil }
        return path
    }
}
