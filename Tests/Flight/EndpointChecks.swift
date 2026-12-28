import Foundation
import Network

struct RouterModel { var name = "", maker = ""; static func named(_ name: String) -> RouterModel { RouterModel(name: name) } }
struct GlideError: Error {
    let words: String
    init(_ words: String) { self.words = words }
    static func account(_ words: String) -> GlideError { GlideError(words) }
}
struct FlightFault {
    static func account(_ words: String, at: String) -> FlightFault { FlightFault() }
    static func service(_ words: String, by: String) -> FlightFault { FlightFault() }
    func traced(_ words: String) -> FlightFault { self }
}

/// A key goes to its own address and nowhere else. Only this Mac is asked, and
/// the Keychain isn't touched.
@main struct EndpointChecks {
    static func main() async throws {
        if CommandLine.arguments.count == 2 {
            try await streamingChecks(server: CommandLine.arguments[1])
            return
        }
        // An endpoint that sends the request on. Nothing may arrive there.
        let seen = Seen(), listener = try NWListener(using: .tcp, on: .any)
        listener.newConnectionHandler = { line in
            line.start(queue: .global())
            line.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, _, _ in
                let request = String(decoding: data ?? Data(), as: UTF8.self)
                Task {
                    await seen.add(String(request.split(separator: "\r\n").first ?? ""))
                    let moved = request.hasPrefix("POST /v1/")
                    let reply = moved ? "HTTP/1.1 307 Temporary Redirect\r\nLocation: /elsewhere\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                                      : "HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\n{}"
                    line.send(content: Data(reply.utf8), completion: .contentProcessed { _ in line.cancel() })
                }
            }
        }
        listener.start(queue: .global())
        while listener.port == nil || listener.port == .any { try await Task.sleep(for: .milliseconds(5)) }
        var refused = false
        do { try await CustomEndpoint(base: "http://127.0.0.1:\(listener.port!.rawValue)/v1", model: "gpt-example").verify("example-key") } catch { refused = true }
        let lines = await seen.lines
        precondition(refused && lines == ["POST /v1/chat/completions HTTP/1.1"], "\(refused) \(lines)")
        listener.cancel()

        let one = "https://one.example/v1", two = "https://two.example/v1"
        let bound = try JSONEncoder().encode(BoundKey(base: one, key: "example-key")), old = Data("older-key".utf8)
        precondition(BoundKey.key(in: bound, for: one, changing: false) == "example-key" && BoundKey.key(in: bound, for: one, changing: true) == "example-key")
        precondition(BoundKey.key(in: bound, for: two, changing: false) == nil)
        precondition(BoundKey.key(in: old, for: one, changing: false) == "older-key" && BoundKey.key(in: old, for: two, changing: true) == nil)
        print("PASS a key stays with its address, and a redirect gets neither key nor picture")
    }

    private static func streamingChecks(server: String) async throws {
        let key = "local-test-key"
        func forRoute(_ route: String) -> CustomEndpoint {
            CustomEndpoint(base: server + "/" + route + "/v1", model: "gpt-6.1-sol")
        }
        try await forRoute("stream").verify(key)

        var arguments = ""
        let body: [String: Any] = [
            "model": "gpt-6.1-sol",
            "tools": [["type": "function", "function": ["name": "tap"]]],
            "messages": [["role": "user", "content": [
                ["type": "image_url", "image_url": ["url": "data:image/jpeg;base64,c2FtcGxl"]]
            ]]],
        ]
        try await forRoute("vision").readStream(body, key: key) { delta in
            let function = (delta["tool_calls"] as? [[String: Any]])?.first?["function"] as? [String: Any]
            arguments += function?["arguments"] as? String ?? ""
            return true
        }
        precondition(arguments == "{\"x\":15}")
        for (route, expected) in [
            ("validation", ["HTTP 400", "Streaming required", "Request ID test-request"]),
            ("denied", ["rejected the key", "HTTP 401", "[redacted]"]),
            ("sse-error", ["Model currently unavailable"]),
            ("empty", ["no text"]),
            ("json", ["instead of a Chat Completions stream"]),
        ] {
            do {
                try await forRoute(route).verify(key)
                preconditionFailure("Expected a failure from \(route)")
            } catch let error as GlideError {
                precondition(expected.allSatisfy(error.words.contains) && !error.words.contains(key), error.words)
            }
        }
        print("PASS streamed GPT text, vision tool chunks, empty replies, error details, request IDs and redaction")
    }
}
private actor Seen { var lines = [String](); func add(_ line: String) { lines.append(line) } }
