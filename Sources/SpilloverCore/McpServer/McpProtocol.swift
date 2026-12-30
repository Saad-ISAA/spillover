import Foundation

/// A small MCP server over stdio: one JSON-RPC 2.0 message per line in, one per line out.
/// It answers `initialize`, `ping`, `tools/list` and `tools/call`, ignores notifications, and
/// answers anything else with "method not found". Tools are given to it; it holds no logic of
/// its own about Spillover (see `SpilloverMcpTools`).
public final class McpServer {
    /// One tool: its name, what it does, the JSON Schema of its arguments, and the call.
    public struct Tool {
        public let name: String
        public let description: String
        public let inputSchema: [String: Any]
        public let call: ([String: Any]) async throws -> Any

        public init(name: String, description: String, inputSchema: [String: Any], call: @escaping ([String: Any]) async throws -> Any) {
            self.name = name
            self.description = description
            self.inputSchema = inputSchema
            self.call = call
        }
    }

    /// A tool's arguments did not fit: the caller gets the sentence as a JSON-RPC error.
    public struct BadInput: Error, LocalizedError, Equatable {
        public let message: String
        public init(_ message: String) { self.message = message }
        public var errorDescription: String? { message }
    }

    public static let protocolVersions = ["2025-06-18", "2025-03-26", "2024-11-05"]

    public let name: String
    public let version: String
    public let instructions: String?
    private let tools: [Tool]

    public init(name: String, version: String, instructions: String? = nil, tools: [Tool]) {
        self.name = name
        self.version = version
        self.instructions = instructions
        self.tools = tools
    }

    public var toolNames: [String] { tools.map(\.name) }

    /// Reads lines from standard input until it closes and answers each on standard output.
    public func serve(readLine read: () -> String? = { Swift.readLine(strippingNewline: true) }, write: (String) -> Void) async {
        while let line = read() {
            if let reply = await handle(line) { write(reply) }
        }
    }

    /// The answer to one line, or nil when there is nothing to answer (a notification, a blank line).
    public func handle(_ line: String) async -> String? {
        let text = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        guard let data = text.data(using: .utf8), let parsed = try? JSONSerialization.jsonObject(with: data) else {
            return Self.encode(["jsonrpc": "2.0", "id": NSNull(), "error": ["code": -32700, "message": "Parse error"]])
        }
        guard let message = parsed as? [String: Any] else {
            return Self.encode(["jsonrpc": "2.0", "id": NSNull(), "error": ["code": -32600, "message": "Invalid request: one JSON object per line"]])
        }
        let id = message["id"]
        let isRequest = id != nil && !(id is NSNull)
        guard message["jsonrpc"] as? String == "2.0", let method = message["method"] as? String else {
            return isRequest || id == nil
                ? Self.encode(["jsonrpc": "2.0", "id": id ?? NSNull(), "error": ["code": -32600, "message": "Invalid request"]])
                : nil
        }
        // Notifications (no id) get no answer, whatever they are.
        guard isRequest, let id else { return nil }
        let params = message["params"] as? [String: Any] ?? [:]
        do {
            let result = try await answer(method, params)
            return Self.encode(["jsonrpc": "2.0", "id": id, "result": result])
        } catch let error as RPCError {
            return Self.encode(["jsonrpc": "2.0", "id": id, "error": ["code": error.code, "message": error.message]])
        } catch {
            return Self.encode(["jsonrpc": "2.0", "id": id, "error": ["code": -32603, "message": "Internal error"]])
        }
    }

    struct RPCError: Error {
        let code: Int
        let message: String
    }

    private func answer(_ method: String, _ params: [String: Any]) async throws -> [String: Any] {
        switch method {
        case "initialize":
            let asked = params["protocolVersion"] as? String
            let version = asked.flatMap { Self.protocolVersions.contains($0) ? $0 : nil } ?? Self.protocolVersions[0]
            var result: [String: Any] = [
                "protocolVersion": version,
                "capabilities": ["tools": ["listChanged": false]],
                "serverInfo": ["name": name, "version": self.version],
            ]
            if let instructions { result["instructions"] = instructions }
            return result
        case "ping":
            return [:]
        case "tools/list":
            return ["tools": tools.map { ["name": $0.name, "description": $0.description, "inputSchema": $0.inputSchema] }]
        case "tools/call":
            guard let toolName = params["name"] as? String else { throw RPCError(code: -32602, message: "Invalid params: name is required") }
            guard let tool = tools.first(where: { $0.name == toolName }) else {
                throw RPCError(code: -32602, message: "Unknown tool: \(Self.printable(toolName))")
            }
            if let raw = params["arguments"], !(raw is NSNull), !(raw is [String: Any]) {
                throw RPCError(code: -32602, message: "Invalid params: arguments must be an object")
            }
            let arguments = params["arguments"] as? [String: Any] ?? [:]
            do {
                let value = try await tool.call(arguments)
                return ["content": [["type": "text", "text": Self.text(value)]], "isError": false]
            } catch let bad as BadInput {
                throw RPCError(code: -32602, message: "Invalid params: \(bad.message)")
            } catch {
                // A tool that ran and failed: the model reads why, as the result of its call.
                let why = Redaction.scrub((error as? LocalizedError)?.errorDescription ?? String(describing: error))
                return ["content": [["type": "text", "text": why]], "isError": true]
            }
        default:
            throw RPCError(code: -32601, message: "Method not found: \(Self.printable(method))")
        }
    }

    /// A tool's result as the text the model reads: JSON for values, the string itself for text.
    static func text(_ value: Any) -> String {
        if let s = value as? String { return s }
        if let e = value as? Encodable { return (try? encodeJSON(e)) ?? "{}" }
        if JSONSerialization.isValidJSONObject(value),
            let data = try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .withoutEscapingSlashes])
        {
            return String(decoding: data, as: UTF8.self)
        }
        return String(describing: value)
    }

    /// Times go out in `zone` (`LocalTime`).
    static func encodeJSON(_ value: Encodable, zone: TimeZone = .current) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var c = encoder.singleValueContainer()
            try c.encode(LocalTime.text(date, zone: zone))
        }
        return String(decoding: try encoder.encode(AnyEncodable(value)), as: UTF8.self)
    }

    private struct AnyEncodable: Encodable {
        let value: Encodable
        init(_ value: Encodable) { self.value = value }
        func encode(to encoder: Encoder) throws { try value.encode(to: encoder) }
    }

    static func encode(_ object: [String: Any]) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data("{}".utf8)
        return String(decoding: data, as: UTF8.self)
    }

    /// A name from the caller, shortened and without control characters, for an error message.
    static func printable(_ s: String, limit: Int = 80) -> String {
        String(String(s.unicodeScalars.filter { $0.value >= 0x20 && $0.value != 0x7F }).prefix(limit))
    }
}

/// Reading a tool's arguments: each getter checks the type and says what was wrong.
public struct McpArguments {
    public let values: [String: Any]
    public init(_ values: [String: Any]) { self.values = values }

    public func string(_ key: String) throws -> String? {
        guard let v = values[key], !(v is NSNull) else { return nil }
        guard let s = v as? String else { throw McpServer.BadInput("\(key) must be a string") }
        return s
    }

    public func required(_ key: String) throws -> String {
        guard let s = try string(key), !s.trimmingCharacters(in: .whitespaces).isEmpty else {
            throw McpServer.BadInput("\(key) is required")
        }
        return s
    }

    public func strings(_ key: String) throws -> [String]? {
        guard let v = values[key], !(v is NSNull) else { return nil }
        guard let list = v as? [String] else { throw McpServer.BadInput("\(key) must be a list of strings") }
        return list
    }

    public func int(_ key: String, in range: ClosedRange<Int>) throws -> Int? {
        guard let v = values[key], !(v is NSNull) else { return nil }
        // JSON numbers arrive as NSNumber; a Bool is an NSNumber too, and is not a number here.
        guard let n = v as? NSNumber, !Self.isBool(n), n.doubleValue == n.doubleValue.rounded() else {
            throw McpServer.BadInput("\(key) must be a whole number")
        }
        guard range.contains(n.intValue) else { throw McpServer.BadInput("\(key) must be from \(range.lowerBound) to \(range.upperBound)") }
        return n.intValue
    }

    public func bool(_ key: String) throws -> Bool? {
        guard let v = values[key], !(v is NSNull) else { return nil }
        guard let n = v as? NSNumber, Self.isBool(n) else { throw McpServer.BadInput("\(key) must be true or false") }
        return n.boolValue
    }

    public func choice(_ key: String, _ allowed: [String]) throws -> String? {
        guard let s = try string(key) else { return nil }
        guard allowed.contains(s) else { throw McpServer.BadInput("\(key) must be one of: \(allowed.joined(separator: ", "))") }
        return s
    }

    /// JSON's true and false: an NSNumber whose type is char, on Linux and macOS alike.
    static func isBool(_ n: NSNumber) -> Bool { String(cString: n.objCType) == "c" }

    /// Fails on any key the tool does not take, so a misspelt option is not silently ignored.
    public func only(_ keys: [String]) throws {
        let unknown = values.keys.filter { !keys.contains($0) }.sorted()
        if let first = unknown.first { throw McpServer.BadInput("unknown argument: \(McpServer.printable(first))") }
    }
}
