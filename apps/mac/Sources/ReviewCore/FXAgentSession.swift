import Foundation
import OSLog

extension FXPreview {
    /// Parses `fx ask --stream-events` JSONL stdout into live `StreamEvent` updates and a final
    /// `Answer`-compatible JSON payload. Also accepts a single legacy `--json` object for compatibility.
    static func streamAsk(
        output: FileHandle,
        serverLabel: String,
        systemPrompt: String? = nil,
        onEvent: (@Sendable (StreamEvent) -> Void)? = nil
    ) throws -> Data {
        typealias Object = [String: Any]
        let startedAt = Date()
        let activeSystem: String? = {
            guard let trimmed = systemPrompt?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
                return nil
            }
            return trimmed
        }()

        var calls: [Object] = []
        var callIndexByID: [String: Int] = [:]
        var callStartMs: [String: Int] = [:]
        var events: [Object] = []
        var streamedText = ""
        var streamedThinking = ""
        var resultObj: Object?

        func offsetMs() -> Int {
            max(0, Int(Date().timeIntervalSince(startedAt) * 1000))
        }

        func formatJSON(_ value: Any) -> String? {
            if let str = value as? String { return str }
            guard JSONSerialization.isValidJSONObject(value),
                  let data = try? JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys]),
                  let str = String(data: data, encoding: .utf8)
            else { return nil }
            return str
        }

        func record(direction: String, type: String, summary: String, payload: Any? = nil) {
            let ms = offsetMs()
            let formatted: String? = payload.flatMap(formatJSON).map { str in
                str.count > 256_000 ? String(str.prefix(256_000)) + "\n…(truncated)" : str
            }
            var ev: Object = [
                "offsetMs": ms,
                "direction": direction,
                "type": type,
                "summary": summary,
            ]
            if let formatted { ev["payload"] = formatted }
            events.append(ev)
            onEvent?(.debugEvent(Answer.DebugEvent(
                offsetMs: ms, direction: direction, type: type, summary: summary, payload: formatted
            )))
        }

        func parseMcpToolName(_ name: String) -> (server: String?, tool: String?) {
            // fx names MCP tools `mcp_<server>_<tool>` (e.g. `mcp_preview_ping`).
            guard name.hasPrefix("mcp_") else { return (nil, nil) }
            let rest = String(name.dropFirst(4))
            guard let sep = rest.firstIndex(of: "_") else { return (nil, rest) }
            let srv = String(rest[..<sep])
            let tool = String(rest[rest.index(after: sep)...])
            return (srv.isEmpty ? nil : srv, tool.isEmpty ? nil : tool)
        }

        func emitCallUpdate(_ entry: Object) {
            guard let onEvent else { return }
            onEvent(.toolCall(Answer.Call(
                id: entry["id"] as? String,
                name: entry["name"] as? String ?? "Tool",
                status: entry["status"] as? String ?? "completed",
                kind: entry["kind"] as? String,
                server: entry["server"] as? String,
                tool: entry["tool"] as? String,
                input: entry["input"] as? String,
                output: entry["output"] as? String,
                error: entry["error"] as? String,
                durationMs: entry["durationMs"] as? Int
            )))
        }

        func processLine(_ line: Data) throws {
            guard !line.isEmpty,
                  let message = try? JSONSerialization.jsonObject(with: line) as? Object
            else { return }

            let type = message["type"] as? String
            switch type {
            case "turn_start":
                let model = message["model"] as? String
                let provider = message["provider"] as? String
                let parts = [model, provider].compactMap { $0 }.filter { !$0.isEmpty }
                let summary = parts.isEmpty ? "fx turn started" : "fx turn started (\(parts.joined(separator: " · ")))"
                record(direction: "fx→client", type: "turn_start", summary: summary, payload: message)

            case "text_delta", "assistant_delta":
                if let fragment = (message["text"] as? String) ?? (message["delta"] as? String), !fragment.isEmpty {
                    streamedText += fragment
                    onEvent?(.textDelta(fragment))
                }

            case "thinking_delta":
                if let fragment = (message["text"] as? String) ?? (message["delta"] as? String), !fragment.isEmpty {
                    streamedThinking += fragment
                    onEvent?(.thinkingDelta(fragment))
                }

            case "tool_start":
                let callID = (message["call_id"] as? String) ?? (message["id"] as? String) ?? "call-\(calls.count + 1)"
                let rawName = (message["name"] as? String) ?? "Tool"
                let target = (message["target"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let parsed = parseMcpToolName(rawName)
                let nowMs = offsetMs()
                var entry: Object = [
                    "id": callID,
                    "name": rawName,
                    "status": "running",
                ]
                if let srv = parsed.server { entry["server"] = srv }
                if let tool = parsed.tool { entry["tool"] = tool }
                if !target.isEmpty { entry["input"] = target }
                if let inputObj = message["input"] ?? message["arguments"], let formatted = formatJSON(inputObj), !formatted.isEmpty {
                    entry["input"] = formatted
                }
                callIndexByID[callID] = calls.count
                callStartMs[callID] = nowMs
                calls.append(entry)
                emitCallUpdate(entry)
                let label = parsed.tool ?? rawName
                let summary = target.isEmpty ? "\(label) · started" : "\(label) (\(target))"
                record(direction: "fx→client", type: "tool_start", summary: summary, payload: message)

            case "tool_end":
                let callID = (message["call_id"] as? String) ?? (message["id"] as? String) ?? ""
                let rawName = (message["name"] as? String) ?? "Tool"
                let rawStatus = (message["status"] as? String) ?? "completed"
                let normalizedStatus = rawStatus == "success" ? "completed" : rawStatus
                let nowMs = offsetMs()
                let idx: Int
                if let existing = callIndexByID[callID] {
                    idx = existing
                } else {
                    let parsed = parseMcpToolName(rawName)
                    var entry: Object = ["id": callID.isEmpty ? "call-\(calls.count + 1)" : callID, "name": rawName]
                    if let srv = parsed.server { entry["server"] = srv }
                    if let tool = parsed.tool { entry["tool"] = tool }
                    idx = calls.count
                    if !callID.isEmpty { callIndexByID[callID] = idx }
                    calls.append(entry)
                }
                var entry = calls[idx]
                entry["status"] = normalizedStatus
                if let start = callStartMs[callID] {
                    entry["durationMs"] = max(0, nowMs - start)
                }
                if let errStr = message["error"] as? String, !errStr.isEmpty {
                    entry["error"] = sanitizeDiagnostic(errStr)
                }
                if let outVal = message["output"] ?? message["result"], let formatted = formatJSON(outVal), !formatted.isEmpty {
                    entry["output"] = formatted
                }
                calls[idx] = entry
                emitCallUpdate(entry)
                let label = (entry["tool"] as? String) ?? rawName
                let errSuffix = (entry["error"] as? String).map { " (\($0))" } ?? ""
                record(direction: "fx→client", type: "tool_end", summary: "\(label) · \(normalizedStatus)\(errSuffix)", payload: message)

            case "result":
                resultObj = message
                let errStr = message["error"] as? String
                let summary: String
                if let errStr, !errStr.isEmpty {
                    summary = "fx failed: \(sanitizeDiagnostic(errStr))"
                } else {
                    summary = "Completed in \(offsetMs()) ms"
                }
                record(direction: "fx→client", type: "result", summary: summary, payload: message)

            default:
                // Legacy single-JSON `fx ask --json` response without a `type` discriminator.
                if message["final_output"] != nil || message["output"] != nil || message["error"] != nil {
                    resultObj = message
                }
            }
        }

        record(direction: "client→fx", type: "ask", summary: "fx ask (\(serverLabel))")

        var pending = Data()
        var total = 0
        while true {
            let chunk = output.availableData
            if chunk.isEmpty { break }
            total += chunk.count
            guard total <= 32 * 1024 * 1024 else { throw Failure("fx returned too much output.") }
            pending.append(chunk)
            while let end = pending.firstIndex(of: 10) {
                let line = Data(pending[..<end])
                pending.removeSubrange(...end)
                try processLine(line)
            }
        }
        if !pending.isEmpty {
            try processLine(pending)
        }

        guard let result = resultObj else {
            if !streamedText.isEmpty {
                var out: Object = [
                    "final_output": streamedText,
                    "tool_calls": calls,
                    "events": events,
                    "durationMs": offsetMs(),
                ]
                if let activeSystem { out["systemPrompt"] = activeSystem }
                if !streamedThinking.isEmpty { out["thinking"] = streamedThinking }
                return try JSONSerialization.data(withJSONObject: out)
            }
            throw Failure("fx ended before returning a result.")
        }

        if let errStr = result["error"] as? String, !errStr.isEmpty {
            let sanitized = sanitizeDiagnostic(errStr)
            if sanitized == "MissingCredentials" {
                throw Failure("Sign in to fx in Settings → Logins, then try again.")
            }
            Logger.preview.error("fx ask error: \(sanitized, privacy: .public)")
            throw Failure("fx ask failed: \(sanitized)")
        }

        let finalOut = (result["final_output"] as? String) ?? ""
        let altOut = (result["output"] as? String) ?? ""
        let text = !finalOut.isEmpty ? finalOut : (!altOut.isEmpty ? altOut : streamedText)

        // If `tool_start`/`tool_end` weren't emitted (e.g. legacy `--json` output), use `result["tool_calls"]`.
        let finalCalls: [Object]
        if !calls.isEmpty {
            finalCalls = calls
        } else if let rawCalls = result["tool_calls"] as? [Object] {
            finalCalls = rawCalls.map { item in
                var entry = item
                if let rawName = item["name"] as? String {
                    let parsed = parseMcpToolName(rawName)
                    if entry["server"] == nil, let srv = parsed.server { entry["server"] = srv }
                    if entry["tool"] == nil, let tool = parsed.tool { entry["tool"] = tool }
                }
                return entry
            }
        } else {
            finalCalls = []
        }

        var out: Object = [
            "final_output": text,
            "tool_calls": finalCalls,
            "events": events,
            "durationMs": offsetMs(),
        ]
        if let activeSystem { out["systemPrompt"] = activeSystem }
        if !streamedThinking.isEmpty { out["thinking"] = streamedThinking }
        if let usage = result["usage"] { out["usage"] = usage }
        if let model = result["model"] as? String, !model.isEmpty { out["model"] = model }
        return try JSONSerialization.data(withJSONObject: out)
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
}
