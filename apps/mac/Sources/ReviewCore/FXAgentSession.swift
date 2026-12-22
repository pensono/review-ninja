import Foundation
import OSLog

extension FXPreview {
    /// Supply one HTTP server to a fresh fx session, without registering it in the user's profile,
    /// capturing full ACP tool inputs, outputs, thinking, timing, and redacted protocol trace events.
    static func acp(
        cwd: URL, endpoint: URL, prompt: String, headers: [[String: String]] = [],
        systemPrompt: String? = nil,
        input: FileHandle, output: FileHandle,
        onEvent: (@Sendable (StreamEvent) -> Void)? = nil
    ) throws -> Data {
        typealias Object = [String: Any]
        let activeSystem: String? = {
            guard let trimmed = systemPrompt?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
                return nil
            }
            return trimmed
        }()
        let startedAt = Date()
        func offsetMs() -> Int { max(0, Int(Date().timeIntervalSince(startedAt) * 1000)) }

        func prettyJSON(_ value: Any?) -> String? {
            guard let value, !(value is NSNull) else { return nil }
            if let str = value as? String {
                guard !str.isEmpty else { return nil }
                let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
                if (trimmed.hasPrefix("{") && trimmed.hasSuffix("}")) || (trimmed.hasPrefix("[") && trimmed.hasSuffix("]")),
                   let rawData = trimmed.data(using: .utf8),
                   let parsed = try? JSONSerialization.jsonObject(with: rawData),
                   JSONSerialization.isValidJSONObject(parsed),
                   let pretty = try? JSONSerialization.data(withJSONObject: parsed, options: [.prettyPrinted, .sortedKeys]),
                   let formatted = String(data: pretty, encoding: .utf8) {
                    return formatted
                }
                return str
            }
            if JSONSerialization.isValidJSONObject(value),
               let data = try? JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys]),
               let str = String(data: data, encoding: .utf8) {
                return str
            }
            return String(describing: value)
        }

        let wrapperMetaKeys: Set<String> = [
            "server", "tool", "name", "status", "ok", "isError", "is_error",
            "durationMs", "duration_ms", "elapsedMs", "elapsed_ms",
        ]

        func parseContentArray(_ value: Any?) -> [Answer.Call.OutputItem]? {
            guard let content = value as? [Any], !content.isEmpty else { return nil }
            var out: [Answer.Call.OutputItem] = []
            for item in content {
                if let obj = item as? Object {
                    let inner = (obj["content"] as? Object) ?? obj
                    let type = (inner["type"] as? String) ?? (obj["type"] as? String) ?? "item"
                    let mimeType = (inner["mimeType"] as? String) ?? (obj["mimeType"] as? String)
                    let resource = inner["resource"] as? Object
                    let uri = (resource?["uri"] as? String) ?? (inner["uri"] as? String)
                    let text: String?
                    if let t = inner["text"] as? String {
                        text = prettyJSON(t) ?? t
                    } else if let t = resource?["text"] as? String {
                        text = prettyJSON(t) ?? t
                    } else if let t = obj["text"] as? String {
                        text = prettyJSON(t) ?? t
                    } else {
                        text = prettyJSON(inner) ?? prettyJSON(obj)
                    }
                    if let text {
                        out.append(Answer.Call.OutputItem(type: type, text: text, mimeType: mimeType, uri: uri))
                    }
                } else if let text = item as? String, !text.isEmpty {
                    out.append(Answer.Call.OutputItem(type: "text", text: prettyJSON(text) ?? text))
                }
            }
            return out.isEmpty ? nil : out
        }

        func extractMcpResultObject(_ obj: Object) -> (output: String?, items: [Answer.Call.OutputItem]?)? {
            var items: [Answer.Call.OutputItem] = []
            if let sc = obj["structuredContent"], !(sc is NSNull), let formatted = prettyJSON(sc) {
                items.append(Answer.Call.OutputItem(type: "structuredContent", text: formatted))
            }
            if let contentItems = parseContentArray(obj["content"]) {
                items.append(contentsOf: contentItems)
            }
            guard !items.isEmpty else { return nil }
            return (items.map(\.text).joined(separator: "\n\n"), items)
        }

        func extractWrapperMeta(_ value: Any?) -> (server: String?, tool: String?) {
            guard let obj = value as? Object else { return (nil, nil) }
            let srv = (obj["server"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            let tl = (obj["tool"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            return (srv, tl)
        }

        typealias ExtractedOutput = (server: String?, tool: String?, output: String?, items: [Answer.Call.OutputItem]?, truncated: Bool)

        func scanJSONString(in chars: [Character], from quoteIndex: Int) -> (value: String, closed: Bool, nextIndex: Int) {
            var out = ""
            var i = quoteIndex + 1
            while i < chars.count {
                let ch = chars[i]
                if ch == "\"" { return (out, true, i + 1) }
                if ch == "\\" {
                    guard i + 1 < chars.count else { break }
                    let esc = chars[i + 1]
                    switch esc {
                    case "n": out.append("\n"); i += 2
                    case "r": out.append("\r"); i += 2
                    case "t": out.append("\t"); i += 2
                    case "\"", "\\", "/": out.append(esc); i += 2
                    case "u" where i + 5 < chars.count:
                        let hex = String(chars[(i + 2)..<(i + 6)])
                        if let scalar = UInt32(hex, radix: 16).flatMap(UnicodeScalar.init) {
                            out.append(Character(scalar))
                        }
                        i += 6
                    default:
                        out.append(esc); i += 2
                    }
                } else {
                    out.append(ch); i += 1
                }
            }
            return (out, false, chars.count)
        }

        func parseTruncatedEnvelope(_ raw: String) -> ExtractedOutput? {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.hasPrefix("{"),
                  trimmed.contains("\"server\"") || trimmed.contains("\"tool\"")
            else { return nil }
            func captureField(_ name: String) -> String? {
                guard let regex = try? NSRegularExpression(pattern: "\"\(name)\"\\s*:\\s*\"([^\"]*)\""),
                      let match = regex.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)),
                      let range = Range(match.range(at: 1), in: trimmed)
                else { return nil }
                let val = String(trimmed[range])
                return val.isEmpty ? nil : val
            }
            let srv = captureField("server")
            let tl = captureField("tool")
            let chars = Array(trimmed)
            var items: [Answer.Call.OutputItem] = []
            var anyTruncated = false
            if let textRegex = try? NSRegularExpression(pattern: "\"text\"\\s*:\\s*\"") {
                let ns = trimmed as NSString
                var searchLoc = 0
                while searchLoc < ns.length {
                    let range = NSRange(location: searchLoc, length: ns.length - searchLoc)
                    guard let m = textRegex.firstMatch(in: trimmed, range: range),
                          let swiftRange = Range(m.range, in: trimmed)
                    else { break }
                    let quoteCharIdx = trimmed.distance(from: trimmed.startIndex, to: trimmed.index(before: swiftRange.upperBound))
                    let scanned = scanJSONString(in: chars, from: quoteCharIdx)
                    if !scanned.closed { anyTruncated = true }
                    let text = scanned.closed ? (prettyJSON(scanned.value) ?? scanned.value) : (scanned.value + "…")
                    items.append(Answer.Call.OutputItem(type: "text", text: text))
                    if scanned.nextIndex >= chars.count { break }
                    let nextStrIdx = trimmed.index(trimmed.startIndex, offsetBy: scanned.nextIndex)
                    searchLoc = NSRange(nextStrIdx..<trimmed.endIndex, in: trimmed).location
                }
            }
            guard !items.isEmpty else { return nil }
            return (srv, tl, items.map(\.text).joined(separator: "\n\n"), items, anyTruncated)
        }

        func unwrapOutputValue(_ value: Any?, depth: Int = 0) -> ExtractedOutput {
            guard let value, !(value is NSNull), depth <= 5 else { return (nil, nil, nil, nil, false) }
            if let str = value as? String {
                let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { return (nil, nil, nil, nil, false) }
                if (trimmed.hasPrefix("{") && trimmed.hasSuffix("}")) || (trimmed.hasPrefix("[") && trimmed.hasSuffix("]")),
                   let data = trimmed.data(using: .utf8),
                   let parsed = try? JSONSerialization.jsonObject(with: data),
                   (parsed is Object || parsed is [Any]) {
                    return unwrapOutputValue(parsed, depth: depth + 1)
                }
                if let partial = parseTruncatedEnvelope(trimmed) { return partial }
                return (nil, nil, prettyJSON(str), nil, false)
            }
            if let arr = value as? [Any] {
                guard let items = parseContentArray(arr) else { return (nil, nil, prettyJSON(arr), nil, false) }
                if items.count == 1, items[0].type == "text" {
                    let inner = items[0].text.trimmingCharacters(in: .whitespacesAndNewlines)
                    if inner.hasPrefix("{"),
                       (inner.contains("\"server\"") || inner.contains("\"tool\"") || inner.contains("\"result\"") || inner.contains("\"content\"")) {
                        let unwrapped = unwrapOutputValue(inner, depth: depth + 1)
                        if unwrapped.output != nil || unwrapped.items != nil { return unwrapped }
                    }
                }
                return (nil, nil, items.map(\.text).joined(separator: "\n\n"), items, false)
            }
            if let obj = value as? Object {
                let meta = extractWrapperMeta(obj)
                if obj["server"] != nil || obj["tool"] != nil {
                    for key in ["result", "output", "text", "data", "response", "body"] {
                        if let payload = obj[key], !(payload is NSNull) {
                            let nested = unwrapOutputValue(payload, depth: depth + 1)
                            return (meta.server ?? nested.server, meta.tool ?? nested.tool, nested.output, nested.items, nested.truncated)
                        }
                    }
                    if let fromEnvelope = extractMcpResultObject(obj) {
                        return (meta.server, meta.tool, fromEnvelope.output, fromEnvelope.items, false)
                    }
                    let remainder = obj.filter { !wrapperMetaKeys.contains($0.key) }
                    if !remainder.isEmpty { return (meta.server, meta.tool, prettyJSON(remainder), nil, false) }
                    return (meta.server, meta.tool, nil, nil, false)
                }
                if let mcpResult = extractMcpResultObject(obj),
                   obj.keys.allSatisfy({ $0 == "content" || $0 == "structuredContent" || wrapperMetaKeys.contains($0) }) {
                    return (nil, nil, mcpResult.output, mcpResult.items, false)
                }
                return (nil, nil, prettyJSON(obj), nil, false)
            }
            return (nil, nil, prettyJSON(value), nil, false)
        }

        func extractOutputDetails(_ update: Object) -> ExtractedOutput {
            let rawCandidates: [Any?] = [
                update["rawOutput"],
                update["raw_output"],
                update["output"],
                update["result"],
                update["response"],
                update["toolOutput"],
                update["data"],
                update["content"],
            ]
            let candidates: [ExtractedOutput] = rawCandidates.compactMap { v -> ExtractedOutput? in
                guard let v, !(v is NSNull) else { return nil }
                return unwrapOutputValue(v)
            }
            var server: String?
            var tool: String?
            var best: ExtractedOutput = (nil, nil, nil, nil, false)
            for c in candidates {
                if server == nil, let s = c.server { server = s }
                if tool == nil, let t = c.tool { tool = t }
                let cLen = c.output?.count ?? 0
                let bestLen = best.output?.count ?? 0
                let cHasData = cLen > 0 || !(c.items?.isEmpty ?? true)
                let bestHasData = bestLen > 0 || !(best.items?.isEmpty ?? true)
                guard cHasData else { continue }
                if !bestHasData
                    || (best.truncated && !c.truncated)
                    || (best.truncated == c.truncated && cLen > bestLen) {
                    best = c
                }
            }
            return (best.server ?? server, best.tool ?? tool, best.output, best.items, best.truncated)
        }

        func extractInputDetails(_ update: Object) -> (server: String?, tool: String?, input: String?) {
            var raw: Any? = [update["rawInput"], update["input"], update["arguments"]].first {
                guard let v = $0 else { return false }
                return !(v is NSNull)
            } ?? nil
            if let str = raw as? String {
                let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.hasPrefix("{"), trimmed.hasSuffix("}"),
                   let data = trimmed.data(using: .utf8),
                   let parsed = try? JSONSerialization.jsonObject(with: data) {
                    raw = parsed
                }
            }
            if let obj = raw as? Object {
                let meta = extractWrapperMeta(obj)
                if obj["server"] != nil || obj["tool"] != nil {
                    for key in ["arguments", "args", "input", "params"] {
                        if let inner = obj[key], !(inner is NSNull) {
                            return (meta.server, meta.tool, prettyJSON(inner))
                        }
                    }
                }
                return (meta.server, meta.tool, prettyJSON(obj))
            }
            return (nil, nil, prettyJSON(raw))
        }

        var events: [Object] = []
        func record(direction: String, type: String, summary: String, payload: Any? = nil) {
            guard events.count < 400 else { return }
            let nowMs = offsetMs()
            var entry: Object = [
                "offsetMs": nowMs,
                "direction": direction,
                "type": type,
                "summary": summary,
            ]
            var formattedPayload: String?
            if let formatted = prettyJSON(payload) {
                let clipped = formatted.count > 256_000 ? String(formatted.prefix(256_000)) + "\n…(truncated)" : formatted
                entry["payload"] = clipped
                formattedPayload = clipped
            }
            events.append(entry)
            onEvent?(.debugEvent(Answer.DebugEvent(
                offsetMs: nowMs,
                direction: direction,
                type: type,
                summary: summary,
                payload: formattedPayload
            )))
        }

        func send(_ message: Object, traceType: String, traceSummary: String, tracePayload: Any? = nil) throws {
            var message = message
            message["jsonrpc"] = "2.0"
            let bytesData = try JSONSerialization.data(withJSONObject: message)
            record(direction: "client→fx", type: traceType, summary: traceSummary, payload: tracePayload ?? message)
            var bytes = bytesData
            bytes.append(10)
            try input.write(contentsOf: bytes)
        }

        var text = ""
        var thinking = ""
        var calls: [Object] = []
        var indexes: [String: Int] = [:]
        var callStartMs: [String: Int] = [:]
        var textChunkCount = 0
        var thoughtChunkCount = 0
        var pending = Data()
        var total = 0

        let initParams: Object = ["protocolVersion": 1, "clientCapabilities": [:]]
        try send(
            ["id": 1, "method": "initialize", "params": initParams],
            traceType: "initialize",
            traceSummary: "Initialize ACP protocol v1",
            tracePayload: initParams
        )

        // ACP waits for our next request after each line. A fixed-size FileHandle read
        // can block until it fills or hits EOF, neither of which happens mid-session.
        while true {
            let chunk = output.availableData
            if chunk.isEmpty { break }
            total += chunk.count
            guard total <= 32 * 1024 * 1024 else { throw Failure("fx returned too much output.") }
            pending.append(chunk)
            while let end = pending.firstIndex(of: 10) {
                let line = pending[..<end]
                pending.removeSubrange(...end)
                guard let message = try JSONSerialization.jsonObject(with: line) as? Object else { continue }
                let id = message["id"] as? Int
                if let err = message["error"] {
                    let detail = Self.formatACPError(id: id, error: err)
                    Logger.preview.error("\(detail, privacy: .public)")
                    record(direction: "fx→client", type: "error", summary: detail, payload: err)
                    throw Failure(detail)
                }
                if let method = message["method"] as? String {
                    if method == "session/request_permission", let requestID = message["id"] {
                        record(direction: "fx→client", type: "permission", summary: "fx requested permission (auto-denied in MCP preview)", payload: message["params"])
                        try send(
                            ["id": requestID, "result": ["outcome": ["outcome": "cancelled"]]],
                            traceType: "permission",
                            traceSummary: "Denied non-MCP permission request"
                        )
                    }
                    guard method == "session/update", let params = message["params"] as? Object,
                          let update = params["update"] as? Object, let event = update["sessionUpdate"] as? String
                    else { continue }
                    if event == "agent_message_chunk", let content = update["content"] as? Object,
                       content["type"] as? String == "text", let fragment = content["text"] as? String {
                        text += fragment
                        textChunkCount += 1
                        onEvent?(.textDelta(fragment))
                    } else if event == "agent_thought_chunk", let content = update["content"] as? Object,
                              content["type"] as? String == "text", let fragment = content["text"] as? String {
                        thinking += fragment
                        thoughtChunkCount += 1
                        onEvent?(.thinkingDelta(fragment))
                    } else if (event == "tool_call" || event == "tool_call_update"),
                              let callID = update["toolCallId"] as? String {
                        let nowMs = offsetMs()
                        if indexes[callID] == nil {
                            indexes[callID] = calls.count
                            callStartMs[callID] = nowMs
                            let name = update["name"] as? String ?? update["title"] as? String ?? "Tool"
                            var entry: Object = ["id": callID, "name": name, "status": "pending"]
                            if let kind = update["kind"] as? String { entry["kind"] = kind }
                            calls.append(entry)
                        }
                        if let index = indexes[callID] {
                            var entry = calls[index]
                            if let name = update["name"] as? String ?? update["title"] as? String, !name.isEmpty {
                                entry["name"] = name
                            }
                            if let kind = update["kind"] as? String { entry["kind"] = kind }
                            if let status = update["status"] as? String {
                                entry["status"] = status
                                if (status == "completed" || status == "failed" || status == "error"),
                                   let start = callStartMs[callID] {
                                    entry["durationMs"] = max(0, nowMs - start)
                                }
                            }
                            let extractedIn = extractInputDetails(update)
                            if let inp = extractedIn.input { entry["input"] = inp }
                            let extractedOut = extractOutputDetails(update)
                            let prevOutputLen = (entry["output"] as? String)?.count ?? 0
                            let nextOutputLen = extractedOut.output?.count ?? 0
                            if let out = extractedOut.output, nextOutputLen >= prevOutputLen {
                                entry["output"] = out
                                if extractedOut.truncated {
                                    entry["outputTruncated"] = true
                                } else {
                                    entry.removeValue(forKey: "outputTruncated")
                                }
                                if let outItems = extractedOut.items {
                                    entry["outputItems"] = outItems.map { item -> Object in
                                        var d: Object = ["type": item.type, "text": item.text]
                                        if let mime = item.mimeType { d["mimeType"] = mime }
                                        if let uri = item.uri { d["uri"] = uri }
                                        return d
                                    }
                                }
                            } else if entry["outputItems"] == nil, let outItems = extractedOut.items {
                                entry["outputItems"] = outItems.map { item -> Object in
                                    var d: Object = ["type": item.type, "text": item.text]
                                    if let mime = item.mimeType { d["mimeType"] = mime }
                                    if let uri = item.uri { d["uri"] = uri }
                                    return d
                                }
                            }
                            if let srv = extractedOut.server ?? extractedIn.server { entry["server"] = srv }
                            if let tl = extractedOut.tool ?? extractedIn.tool { entry["tool"] = tl }
                            if let err = update["error"] { entry["error"] = prettyJSON(err) }
                            calls[index] = entry
                            let label = (entry["name"] as? String) ?? "Tool"
                            let status = (entry["status"] as? String) ?? "pending"
                            let decodedItems: [Answer.Call.OutputItem]? = (entry["outputItems"] as? [Object])?.compactMap { d in
                                guard let t = d["type"] as? String, let text = d["text"] as? String else { return nil }
                                return Answer.Call.OutputItem(type: t, text: text, mimeType: d["mimeType"] as? String, uri: d["uri"] as? String)
                            }
                            onEvent?(.toolCall(Answer.Call(
                                id: callID,
                                name: label,
                                status: status,
                                kind: entry["kind"] as? String,
                                server: entry["server"] as? String,
                                tool: entry["tool"] as? String,
                                input: entry["input"] as? String,
                                output: entry["output"] as? String,
                                outputItems: decodedItems,
                                outputTruncated: entry["outputTruncated"] as? Bool,
                                error: entry["error"] as? String,
                                durationMs: entry["durationMs"] as? Int
                            )))
                            record(
                                direction: "fx→client",
                                type: event,
                                summary: "\(label) · \(status)",
                                payload: update
                            )
                        }
                    } else {
                        record(direction: "fx→client", type: event, summary: event, payload: update)
                    }
                    continue
                }
                switch id {
                case 1:
                    record(direction: "fx→client", type: "initialize", summary: "ACP initialized", payload: message["result"])
                    let server: Object = ["type": "http", "name": "preview", "url": endpoint.absoluteString, "headers": headers]
                    let redactedHeaders: [[String: String]] = headers.map { item in
                        ["name": item["name"] ?? "", "value": "[REDACTED]"]
                    }
                    let redactedServer: Object = ["type": "http", "name": "preview", "url": endpoint.absoluteString, "headers": redactedHeaders]
                    try send(
                        ["id": 2, "method": "session/new", "params": ["cwd": cwd.path, "mcpServers": [server]]],
                        traceType: "session/new",
                        traceSummary: "Attach MCP server \(endpoint.absoluteString)",
                        tracePayload: ["mcpServers": [redactedServer]]
                    )
                case 2:
                    guard let result = message["result"] as? Object, let session = result["sessionId"] as? String else {
                        throw Failure("fx did not return a session.")
                    }
                    record(direction: "fx→client", type: "session/new", summary: "Session \(session) ready", payload: result)
                    let promptText = activeSystem.map { "\($0)\n\n\(prompt)" } ?? prompt
                    let parts = [["type": "text", "text": promptText]]
                    var tracePayload: Object = ["sessionId": session, "prompt": prompt]
                    if let activeSystem { tracePayload["systemPrompt"] = activeSystem }
                    try send(
                        ["id": 3, "method": "session/prompt", "params": ["sessionId": session, "prompt": parts]],
                        traceType: "session/prompt",
                        traceSummary: "Send user prompt (\(prompt.count) chars)",
                        tracePayload: tracePayload
                    )
                case 3:
                    if thoughtChunkCount > 0 {
                        record(direction: "fx→client", type: "agent_thought_chunk", summary: "Streamed \(thoughtChunkCount) thinking chunks (\(thinking.count) chars)")
                    }
                    if textChunkCount > 0 {
                        record(direction: "fx→client", type: "agent_message_chunk", summary: "Streamed \(textChunkCount) text chunks (\(text.count) chars)")
                    }
                    let resultObj = message["result"] as? Object
                    let stopReason = resultObj?["stopReason"] as? String
                    record(
                        direction: "fx→client",
                        type: "result",
                        summary: "Turn completed\(stopReason.map { " (\($0))" } ?? "") in \(offsetMs()) ms",
                        payload: resultObj
                    )
                    var out: Object = [
                        "final_output": text,
                        "tool_calls": calls,
                        "events": events,
                        "durationMs": offsetMs(),
                    ]
                    if let activeSystem { out["systemPrompt"] = activeSystem }
                    if !thinking.isEmpty { out["thinking"] = thinking }
                    if let stopReason { out["stopReason"] = stopReason }
                    if let usage = resultObj?["usage"] { out["usage"] = usage }
                    if let model = resultObj?["model"] as? String { out["model"] = model }
                    return try JSONSerialization.data(withJSONObject: out)
                default: break
                }
            }
        }
        throw Failure("fx stopped before completing this preview.")
    }

    static func sanitizeDiagnostic(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        text = text.replacingOccurrences(of: #"(?i)Bearer\s+[A-Za-z0-9._~+/=-]+"#, with: "Bearer [REDACTED]", options: .regularExpression)
        text = text.replacingOccurrences(of: #"(?i)(_vercel_jwt|x-vercel-protection-bypass)=[^;\s]+"#, with: "$1=[REDACTED]", options: .regularExpression)
        if text.count > 600 {
            text = String(text.prefix(600)) + "…"
        }
        return text
    }

    static func formatACPError(id: Int?, error: Any) -> String {
        let step: String = switch id {
        case 1: "initialize"
        case 2: "session/new"
        case 3: "session/prompt"
        default: "request #\(id ?? 0)"
        }
        if let dict = error as? [String: Any] {
            let code = (dict["code"] as? Int).map { " (\($0))" } ?? ""
            let msg = (dict["message"] as? String).map(sanitizeDiagnostic) ?? ""
            var dataStr = ""
            if let str = dict["data"] as? String, !str.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                dataStr = sanitizeDiagnostic(str)
            } else if let dataObj = dict["data"],
                      JSONSerialization.isValidJSONObject(dataObj),
                      let bytes = try? JSONSerialization.data(withJSONObject: dataObj),
                      let str = String(data: bytes, encoding: .utf8), !str.isEmpty {
                dataStr = sanitizeDiagnostic(str)
            }
            if !msg.isEmpty && !dataStr.isEmpty && !msg.contains(dataStr) {
                return "ACP \(step) failed\(code): \(msg) — \(dataStr)"
            }
            if !msg.isEmpty {
                return "ACP \(step) failed\(code): \(msg)"
            }
            if !dataStr.isEmpty {
                return "ACP \(step) failed\(code): \(dataStr)"
            }
        } else if let str = error as? String, !str.isEmpty {
            return "ACP \(step) failed: \(sanitizeDiagnostic(str))"
        }
        return "ACP \(step) failed. Check fx doctor."
    }
}
