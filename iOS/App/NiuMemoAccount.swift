import Foundation
import Security
import CryptoKit

struct MemoTokens: Codable {
    let access: String
    let refresh: String
    let expires: Date
    // Optional for upgrades from the original read-only keychain item.
    var voiceClient: Bool?
    var proposals: Bool?
    var personalClient: Bool?
    var personal: Bool?
    var localChoices: Bool?
    var selectedWorkspaceID: UUID?
    // Fresh opt-in per grant and workspace. A new ID also invalidates pending turns.
    var callMemoryID: UUID?
    var sharePreferences: Bool?
    /// A few notes may go to the model that runs the phone.
    var shareNotes: Bool?

    var clientID: String {
        if personalClient == true { return MemoAuthorization.personalClientID }
        return voiceClient == true ? MemoAuthorization.voiceClientID : MemoAuthorization.clientID
    }
}

protocol MemoTokenStore {
    func read() throws -> MemoTokens?
    func write(_ tokens: MemoTokens) throws
    func clear() throws
}

/// Store both rotating tokens in a single item, separate from AI accounts and the Controls group.
struct MemoKeychain: MemoTokenStore {
    let issuer: String

    private var item: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: (Bundle.main.bundleIdentifier ?? "NiuDive") + ".niumemo",
         kSecAttrAccount as String: issuer]
    }

    func read() throws -> MemoTokens? {
        var query = item
        query[kSecReturnData as String] = true
        var value: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &value)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = value as? Data,
              let tokens = try? JSONDecoder().decode(MemoTokens.self, from: data)
        else { throw MemoError.storage }
        return tokens
    }

    func write(_ tokens: MemoTokens) throws {
        let attributes: [String: Any] = [
            kSecValueData as String: try JSONEncoder().encode(tokens),
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        var status = SecItemUpdate(item as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(item.merging(attributes) { _, new in new } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw MemoError.storage }
    }

    func clear() throws {
        let status = SecItemDelete(item as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw MemoError.storage }
    }
}

struct MemoAuthorization {
    static let clientID = "niudive-ios-beta"
    static let voiceClientID = "niudive-ios-voice-beta"
    static let personalClientID = "niudive-ios-personal-beta"
    static let personalScope = "memory:personal"
    static let proposalScope = "memory:propose"
    static let scheme = "com.yohomobile.niudive"
    static let callback = scheme + ":/oauth/niumemo"
    static let scope = "memory:read"

    let origin: URL
    let verifier: String
    private let state: String

    let client: String
    private let requestedScope: String
    init(origin: URL, allowWriting: Bool = false, personal: Bool = false) throws {
        client = personal ? Self.personalClientID : (allowWriting ? Self.voiceClientID : Self.clientID)
        var scopes = [Self.scope]
        if allowWriting { scopes.append(Self.proposalScope) }
        if personal { scopes.append(Self.personalScope) }
        requestedScope = scopes.joined(separator: " ")
        self.origin = origin
        verifier = try Self.random()
        state = try Self.random()
    }

    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    private static func random() throws -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess
        else { throw MemoError.authorization }
        return base64URL(Data(bytes))
    }

    var url: URL {
        let challenge = Self.base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
        return origin.appendingPathComponent("oauth/authorize").appending(queryItems: [
            .init(name: "client_id", value: client),
            .init(name: "response_type", value: "code"),
            .init(name: "scope", value: requestedScope),
            .init(name: "redirect_uri", value: Self.callback),
            .init(name: "resource", value: origin.appendingPathComponent("mcp").absoluteString),
            .init(name: "state", value: state),
            .init(name: "code_challenge_method", value: "S256"),
            .init(name: "code_challenge", value: challenge)
        ])
    }

    func code(from response: URL) throws -> String {
        guard var parts = URLComponents(url: response, resolvingAgainstBaseURL: false),
              let items = parts.queryItems else { throw MemoError.authorization }
        parts.query = nil
        guard parts.string == Self.callback,
              items.filter({ $0.name == "state" }).map(\.value) == [state],
              items.filter({ $0.name == "iss" }).map(\.value) == [origin.absoluteString]
        else { throw MemoError.authorization }
        if let error = items.first(where: { $0.name == "error" }) {
            if error.value == "access_denied" { throw CancellationError() }
            throw MemoError.authorization
        }
        let codes = items.filter { $0.name == "code" }
        guard codes.count == 1, let code = codes.first?.value, !code.isEmpty
        else { throw MemoError.authorization }
        return code
    }
}

#if os(iOS)
import AuthenticationServices
import UIKit

@MainActor private final class MemoBrowser: NSObject, ASWebAuthenticationPresentationContextProviding {
    private let window: UIWindow
    private var session: ASWebAuthenticationSession?
    private var continuation: CheckedContinuation<URL, Error>?

    init(window: UIWindow) { self.window = window }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        window
    }

    func open(_ url: URL) async throws -> URL {
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                self.continuation = continuation
                let session = ASWebAuthenticationSession(
                    url: url, callback: .customScheme(MemoAuthorization.scheme)
                ) { [weak self] callback, error in
                    Task { @MainActor in
                        if let callback {
                            self?.finish(.success(callback))
                        } else if (error as? ASWebAuthenticationSessionError)?.code == .canceledLogin {
                            self?.finish(.failure(CancellationError()))
                        } else {
                            self?.finish(.failure(MemoError.authorization))
                        }
                    }
                }
                session.presentationContextProvider = self
                self.session = session
                if !session.start() { finish(.failure(MemoError.authorization)) }
            }
        } onCancel: {
            Task { @MainActor in
                self.session?.cancel()
                self.finish(.failure(CancellationError()))
            }
        }
    }

    private func finish(_ result: Result<URL, Error>) {
        continuation?.resume(with: result)
        continuation = nil
        session = nil
    }
}

extension NiuMemoClient {
    static let shared: NiuMemoClient = {
        let host = Bundle.main.object(forInfoDictionaryKey: "NiuMemoHost") as? String
        var components = URLComponents()
        components.scheme = "https"
        components.host = host
        let origin = components.url.flatMap { $0.host?.isEmpty == false ? $0 : nil }
        return NiuMemoClient(origin: origin, store: MemoKeychain(issuer: origin?.absoluteString ?? "")) { url in
            guard let scene = UIApplication.shared.connectedScenes
                .first(where: { $0.activationState == .foregroundActive }) as? UIWindowScene,
                  let window = scene.keyWindow else { throw MemoError.authorization }
            return try await MemoBrowser(window: window).open(url)
        }
    }()
}
#endif
