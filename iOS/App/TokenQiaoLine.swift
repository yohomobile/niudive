import Foundation

/// One step a model asks for.
struct TokenQiaoStep: Equatable { var id = "", name = "", arguments = "" }

/// Puts steps together from their pieces. TokenQiao numbers them by their place
/// in the whole answer, where the model's thoughts and words count too. So the
/// first step is often number 1 and not 0, and numbers in between never come.
struct TokenQiaoSteps {
    struct Piece { let index: Int; let id: String?, name: String?, arguments: String? }
    private var open = [(index: Int, step: TokenQiaoStep)](), closed = Set<Int>()

    /// The steps that these pieces complete, in order.
    mutating func add(_ pieces: [Piece]) -> [TokenQiaoStep] {
        var ready = [TokenQiaoStep]()
        for piece in pieces where !closed.contains(piece.index) {
            // Another step begins, so the ones before are complete.
            while let first = open.first, first.index != piece.index { ready.append(take(first.index)) }
            if open.isEmpty { open.append((piece.index, TokenQiaoStep())) }
            if let id = piece.id, !id.isEmpty { open[0].step.id = id }
            open[0].step.name += piece.name ?? ""
            open[0].step.arguments += piece.arguments ?? ""
            if open[0].step.arguments.hasSuffix("}"), Self.valid(open[0].step.arguments) { ready.append(take(piece.index)) }
        }
        return ready
    }
    /// The answer is over.
    mutating func finish() -> [TokenQiaoStep] {
        var ready = [TokenQiaoStep]()
        while let first = open.first { ready.append(take(first.index)) }
        return ready
    }
    private mutating func take(_ index: Int) -> TokenQiaoStep {
        closed.insert(index)
        var step = open.removeFirst().step
        if step.id.isEmpty { step.id = "call_\(index)" }
        return step
    }
    static func valid(_ arguments: String) -> Bool {
        (try? JSONSerialization.jsonObject(with: Data(arguments.utf8))) is [String: Any]
    }
}

/// A request that TokenQiao or the model turned down, in its own words.
struct TokenQiaoProblem: LocalizedError, Equatable {
    let status: Int
    /// Our own words, safe to keep and to show in a notification.
    let message: String
    /// What TokenQiao wrote. It may repeat a request, so it is only shown inside the app.
    var said = ""
    var full: String { said.isEmpty ? message : String(localized: "\(message) It said: \(said)") }
    var errorDescription: String? { message }
    /// Asking again gives the same answer.
    var lasting: Bool { (400..<500).contains(status) && ![408, 409, 429].contains(status) }
    /// TokenQiao finds a request in its own log by this.
    private static func mark(_ request: String?) -> String {
        let plain = (request ?? "").filter { $0.isASCII && ($0.isLetter || $0.isNumber || "-_".contains($0)) }.prefix(64)
        return plain.isEmpty ? "" : "ID \(plain)"
    }
    static let unreachable = Self(status: 0, message: String(localized: "Couldn’t reach TokenQiao. Check your connection."))
    static let empty = Self(status: 200, message: String(localized: "The model sent an empty answer."))

    /// Only known fields, and never the key, which a gateway may echo.
    static func read(_ data: Data, status: Int, key: String, request: String? = nil) -> Self {
        let body = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        let inner = body?["error"] as? [String: Any]
        let words = [inner?["message"], body?["message"], body?["error"], body?["detail"]].compactMap { $0 as? String }.first
        let clean = (words ?? "")
            .replacingOccurrences(of: key.isEmpty ? "\u{0}" : key, with: "[key]")
            .replacingOccurrences(of: #"(?i)\bBearer\s+[^\s,;]+"#, with: "Bearer [key]", options: .regularExpression)
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let what = switch status {
        case 401, 403: String(localized: "TokenQiao didn’t accept the key.")
        case 402: String(localized: "The TokenQiao account has no credit left.")
        case 413: String(localized: "The picture was too big for TokenQiao.")
        case 429: String(localized: "TokenQiao is busy or over its limit.")
        default: String(localized: "TokenQiao couldn’t do that.")
        }
        return Self(status: status, message: ([what] + [status == 200 ? "" : "HTTP \(status)", mark(request)].filter { !$0.isEmpty }.map { "(\($0))" }).joined(separator: " "), said: String(clean.prefix(200)))
    }
}

/// The one way a request goes out, for a call and for the test alike.
final class TokenQiaoLine: NSObject, URLSessionTaskDelegate {
    struct Piece { var text: String?; var steps = [TokenQiaoSteps.Piece]() }
    /// Never closed: a request that starts on a closed one takes the app down.
    /// Ending a call cancels its requests.
    private static let http: URLSession = {
        let setup = URLSessionConfiguration.ephemeral
        setup.timeoutIntervalForRequest = 30
        setup.urlCache = nil
        setup.httpCookieStorage = nil
        return URLSession(configuration: setup, delegate: TokenQiaoLine(), delegateQueue: nil)
    }()
    /// The key and the picture go to this address or nowhere.
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) { completionHandler(nil) }

    static func ask(_ access: TokenQiao.Access, messages: [[String: Any]], tools: [[String: Any]]) throws -> AsyncThrowingStream<Piece, Error> {
        guard let url = URL(string: access.base + "/chat/completions") else { throw TokenQiaoProblem.unreachable }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("Bearer " + access.key, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        // TokenQiao takes these fields and refuses or drops most others.
        let body: [String: Any] = ["model": access.model, "stream": true, "tool_choice": "auto", "messages": messages,
                                   "tools": tools.map { ["type": "function", "function": $0.filter { $0.key != "type" }] as [String: Any] }]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let sent = request, key = access.key
        return AsyncThrowingStream { feed in
            let reader = Task {
                do {
                    let (bytes, response) = try await http.bytes(for: sent)
                    let answer = response as? HTTPURLResponse, status = answer?.statusCode ?? 0
                    let id = answer?.value(forHTTPHeaderField: "x-model-request-id") ?? answer?.value(forHTTPHeaderField: "x-request-id")
                    guard status == 200, answer?.mimeType != "application/json" else {
                        var data = Data()
                        for try await byte in bytes { data.append(byte); if data.count >= 8192 { break } }
                        throw TokenQiaoProblem.read(data, status: status, key: key, request: id)
                    }
                    for try await line in bytes.lines where line.hasPrefix("data:") {
                        let data = Data(line.dropFirst(5).trimmingCharacters(in: .whitespaces).utf8)
                        if data == Data("[DONE]".utf8) { break }
                        guard let event = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
                        if let error = event["error"], !(error is NSNull) { throw TokenQiaoProblem.read(data, status: 200, key: key, request: id) }
                        feed.yield(piece(event))
                    }
                    feed.finish()
                } catch let error as TokenQiaoProblem { feed.finish(throwing: error) } catch {
                    feed.finish(throwing: Task.isCancelled ? CancellationError() : TokenQiaoProblem.unreachable)
                }
            }
            feed.onTermination = { _ in reader.cancel() }
        }
    }
    static func piece(_ event: [String: Any]) -> Piece {
        let delta = (event["choices"] as? [[String: Any]])?.first?["delta"] as? [String: Any]
        return Piece(text: delta?["content"] as? String, steps: (delta?["tool_calls"] as? [[String: Any]] ?? []).map {
            let function = $0["function"] as? [String: Any]
            return .init(index: $0["index"] as? Int ?? 0, id: $0["id"] as? String, name: function?["name"] as? String, arguments: function?["arguments"] as? String)
        })
    }
}
