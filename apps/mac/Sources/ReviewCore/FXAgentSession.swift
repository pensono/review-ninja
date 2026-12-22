import Foundation
import OSLog

extension FXPreview {
    /// Parses `fx ask --stream-events` JSONL stdout into live `StreamEvent` updates and a final
    /// `Answer`-compatible JSON payload. When `sessionHome` points to the disposable temp `FX_HOME`,
    /// also reads `<sessionHome>/sessions/v2/<session_id>/log.jsonl` + `blobs/` incrementally to hydrate
    /// full tool inputs, untruncated tool outputs, and model reasoning blocks.
    static func streamAsk(
        output: FileHandle,
        serverLabel: String,
        systemPrompt: String? = nil,
        sessionHome: URL? = nil,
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

        func redactSecrets(_ raw: String) -> String {
            var out = raw
            for (pattern, replacement) in [
                (#"Bearer\s+[A-Za-z0-9._~+/=-]+"#, "Bearer [REDACTED]"),
                (#"(_vercel_jwt|x-vercel-protection-bypass)=[^;\s]+"#, "$1=[REDACTED]"),
            ] {
                if let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) {
                    let range = NSRange(out.startIndex..., in: out)
                    out = regex.stringByReplacingMatches(in: out, range: range, withTemplate: replacement)
                }
            }
            return out
        }

        func prettyJSONString(_ raw: String) -> String {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard (trimmed.hasPrefix("{") || trimmed.hasPrefix("[")),
                  let data = trimmed.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data),
                  JSONSerialization.isValidJSONObject(obj),
                  let pretty = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]),
                  let str = String(data: pretty, encoding: .utf8)
            else { return raw }
            return str
        }

        final class SessionLogReader {
            private let sessionHome: URL?
            private var sessionDir: URL?
            private var byteOffset: UInt64 = 0
            private(set) var inputsByCallID: [String: String] = [:]
            private(set) var outputsByCallID: [String: String] = [:]
            private let maxBlobBytes = 512 * 1024

            init(sessionHome: URL?) {
                self.sessionHome = sessionHome
            }

            func setSessionID(_ raw: String?) {
                guard sessionDir == nil, let sessionHome, let raw, !raw.isEmpty, raw.count <= 128 else { return }
                let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-")
                guard raw.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { return }
                sessionDir = sessionHome
                    .appendingPathComponent("sessions", isDirectory: true)
                    .appendingPathComponent("v2", isDirectory: true)
                    .appendingPathComponent(raw, isDirectory: true)
            }

            private func readBlob(artifactRef: String) -> String? {
                guard let sessionDir else { return nil }
                // fx names result blobs `result-<64-hex-sha256>.txt` pointing to `blobs/<64-hex-sha256>`.
                guard let regex = try? NSRegularExpression(pattern: #"[0-9a-f]{64}"#),
                      let match = regex.firstMatch(in: artifactRef, range: NSRange(artifactRef.startIndex..., in: artifactRef)),
                      let range = Range(match.range, in: artifactRef)
                else { return nil }
                let hash = String(artifactRef[range])
                let blobURL = sessionDir.appendingPathComponent("blobs", isDirectory: true).appendingPathComponent(hash)
                guard let fh = try? FileHandle(forReadingFrom: blobURL) else { return nil }
                defer { try? fh.close() }
                let chunk = (try? fh.read(upToCount: maxBlobBytes + 1)) ?? Data()
                guard !chunk.isEmpty else { return nil }
                let truncated = chunk.count > maxBlobBytes
                let slice = truncated ? chunk.prefix(maxBlobBytes) : chunk
                guard let text = String(data: slice, encoding: .utf8) else { return nil }
                return truncated ? text + "\n…(truncated)" : text
            }

            /// Reads newly appended lines from `log.jsonl`, updating `inputsByCallID`/`outputsByCallID`
            /// and returning any newly recorded reasoning blocks.
            func sync(
                prettyJSON: (String) -> String,
                redact: (String) -> String
            ) -> [String] {
                guard let sessionDir else { return [] }
                let logURL = sessionDir.appendingPathComponent("log.jsonl")
                guard let fh = try? FileHandle(forReadingFrom: logURL) else { return [] }
                defer { try? fh.close() }
                let fileSize = (try? fh.seekToEnd()) ?? 0
                guard fileSize > byteOffset else { return [] }
                do { try fh.seek(toOffset: byteOffset) } catch { return [] }
                guard let fresh = try? fh.readToEnd(), !fresh.isEmpty else { return [] }
                guard let lastNewline = fresh.lastIndex(of: 10) else { return [] }
                let complete = fresh[...lastNewline]
                byteOffset += UInt64(complete.count)

                var newReasonings: [String] = []
                for rawLine in complete.split(separator: 10, omittingEmptySubsequences: true) {
                    guard let obj = try? JSONSerialization.jsonObject(with: Data(rawLine)) as? Object,
                          (obj["kind"] as? String) == "item",
                          let itemType = obj["type"] as? String,
                          let data = obj["data"] as? Object
                    else { continue }

                    if itemType == "tool_running" || itemType == "tool_call" {
                        if let cid = data["call_id"] as? String, !cid.isEmpty,
                           let args = data["arguments_json"] as? String, !args.isEmpty {
                            inputsByCallID[cid] = redact(prettyJSON(args))
                        }
                    } else if itemType == "tool_result" {
                        if let cid = data["call_id"] as? String, !cid.isEmpty {
                            if let ref = data["artifact_ref"] as? String, let blob = readBlob(artifactRef: ref), !blob.isEmpty {
                                outputsByCallID[cid] = redact(blob)
                            } else if let preview = data["preview"] as? String, !preview.isEmpty, outputsByCallID[cid] == nil {
                                outputsByCallID[cid] = redact(preview)
                            }
                        }
                    } else if itemType == "assistant" {
                        if let replay = data["provider_replay"] as? Object,
                           let partsRaw = replay["parts_json"] as? String,
                           let partsData = partsRaw.data(using: .utf8),
                           let parts = try? JSONSerialization.jsonObject(with: partsData) as? [Object] {
                            for part in parts {
                                if (part["type"] as? String) == "reasoning",
                                   let text = part["text"] as? String,
                                   !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                    newReasonings.append(text)
                                }
                            }
                        }
                    }
                }
                return newReasonings
            }
        }

        let sessionReader = SessionLogReader(sessionHome: sessionHome)

        var calls: [Object] = []
        var callIndexByID: [String: Int] = [:]
        var callStartMs: [String: Int] = [:]
        var events: [Object] = []
        var streamedText = ""
        var streamedThinking = ""
        var resultObj: Object?

        func syncSessionLog(backfillExistingCalls: Bool = false) {
            let reasonings = sessionReader.sync(prettyJSON: prettyJSONString, redact: redactSecrets)
            for block in reasonings {
                let fragment = streamedThinking.isEmpty ? block : "\n\n" + block
                streamedThinking += fragment
                onEvent?(.thinkingDelta(fragment))
            }
            if backfillExistingCalls {
                for idx in calls.indices {
                    guard let cid = calls[idx]["id"] as? String, !cid.isEmpty else { continue }
                    var entry = calls[idx]
                    var changed = false
                    if let fullInput = sessionReader.inputsByCallID[cid], entry["input"] as? String != fullInput {
                        entry["input"] = fullInput
                        changed = true
                    }
                    if let fullOutput = sessionReader.outputsByCallID[cid], entry["output"] as? String != fullOutput {
                        entry["output"] = fullOutput
                        changed = true
                    }
                    if changed {
                        calls[idx] = entry
                        emitCallUpdate(entry)
                    }
                }
            }
        }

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
                sessionReader.setSessionID(message["session_id"] as? String)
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
                syncSessionLog()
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
                if let loggedInput = sessionReader.inputsByCallID[callID], !loggedInput.isEmpty {
                    entry["input"] = loggedInput
                }
                callIndexByID[callID] = calls.count
                callStartMs[callID] = nowMs
                calls.append(entry)
                emitCallUpdate(entry)
                let label = parsed.tool ?? rawName
                let summary = target.isEmpty ? "\(label) · started" : "\(label) (\(target))"
                record(direction: "fx→client", type: "tool_start", summary: summary, payload: message)

            case "tool_end":
                syncSessionLog()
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
                if let loggedInput = sessionReader.inputsByCallID[callID], !loggedInput.isEmpty {
                    entry["input"] = loggedInput
                }
                if let outVal = message["output"] ?? message["result"], let formatted = formatJSON(outVal), !formatted.isEmpty {
                    entry["output"] = formatted
                } else if let loggedOutput = sessionReader.outputsByCallID[callID], !loggedOutput.isEmpty {
                    entry["output"] = loggedOutput
                }
                calls[idx] = entry
                emitCallUpdate(entry)
                let label = (entry["tool"] as? String) ?? rawName
                let errSuffix = (entry["error"] as? String).map { " (\($0))" } ?? ""
                record(direction: "fx→client", type: "tool_end", summary: "\(label) · \(normalizedStatus)\(errSuffix)", payload: message)

            case "result":
                sessionReader.setSessionID(message["session_id"] as? String)
                syncSessionLog(backfillExistingCalls: true)
                resultObj = message
                let errStr = message["error"] as? String
                let summary: String
                if let errStr, !errStr.isEmpty {
                    summary = "fx failed: \(sanitizeDiagnostic(errStr))"
                } else {
                    let msText = offsetMs().formatted(.number.locale(Locale(identifier: "en_US")))
                    summary = "Completed in \(msText) ms"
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
