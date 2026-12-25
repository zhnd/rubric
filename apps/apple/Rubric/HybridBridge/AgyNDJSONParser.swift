import Foundation
import OSLog

enum AgyParsedEvent: Sendable, Equatable {
    case conversationIdentified(String)
    case statusProgress(String)
    case textDelta(String)
    case completed(conversationId: String?, response: String?)
    case failed(conversationId: String?, message: String)
}

struct AgyNDJSONParser: Sendable {
    private static let logger = Logger(subsystem: "dev.rubric.app", category: "AgyNDJSONParser")

    private var buffer = Data()
    private(set) var latestConversationId: String?
    private(set) var hasEmittedTextDelta: Bool = false

    init() {}

    mutating func append(data: Data) -> [AgyParsedEvent] {
        guard !data.isEmpty else { return [] }
        buffer.append(data)

        var events: [AgyParsedEvent] = []
        let newlineByte = UInt8(ascii: "\n")

        while let newlineIndex = buffer.firstIndex(of: newlineByte) {
            let lineData = buffer.subdata(in: buffer.startIndex..<newlineIndex)
            buffer.removeSubrange(buffer.startIndex...newlineIndex)
            events.append(contentsOf: parseLineData(lineData))
        }

        return events
    }

    mutating func finish() -> [AgyParsedEvent] {
        guard !buffer.isEmpty else { return [] }
        let remaining = buffer
        buffer.removeAll(keepingCapacity: false)
        return parseLineData(remaining)
    }

    mutating func parseLine(_ line: String) -> [AgyParsedEvent] {
        guard let data = line.data(using: .utf8) else { return [] }
        return parseLineData(data)
    }

    private mutating func parseLineData(_ rawData: Data) -> [AgyParsedEvent] {
        guard let rawString = String(data: rawData, encoding: .utf8) else {
            return []
        }
        let trimmed = rawString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let jsonData = trimmed.data(using: .utf8) else {
            return []
        }

        let envelope: AgyRawEnvelope
        do {
            envelope = try JSONDecoder().decode(AgyRawEnvelope.self, from: jsonData)
        } catch {
            Self.logger.debug("Ignoring non-NDJSON stdout line: \(trimmed, privacy: .public)")
            return []
        }

        var emitted: [AgyParsedEvent] = []
        let resolvedConversationId = envelope.conversationId
            ?? envelope.stepUpdate?.conversationId
            ?? envelope.result?.conversationId

        if let convId = resolvedConversationId,
           !convId.isEmpty,
           convId != "00000000-0000-0000-0000-000000000000",
           convId != latestConversationId {
            latestConversationId = convId
            emitted.append(.conversationIdentified(convId))
        }

        switch envelope.event {
        case "init":
            emitted.append(.statusProgress("已连接，正在分析问题…"))

        case "step_update":
            if let step = envelope.stepUpdate {
                switch step.stepType {
                case "agent_response":
                    if let delta = step.textDelta, !delta.isEmpty {
                        hasEmittedTextDelta = true
                        emitted.append(.textDelta(delta))
                    }

                case "tool":
                    let state = (step.state ?? "").uppercased()
                    if state == "ACTIVE" {
                        emitted.append(.statusProgress(Self.formatToolProgress(step)))
                    } else if state == "DONE" {
                        emitted.append(.statusProgress("正在整理回答…"))
                    }

                default:
                    break
                }
            }

        case "result":
            if let result = envelope.result {
                let status = (result.status ?? "").uppercased()
                if status == "ERROR" {
                    let message = (result.error?.isEmpty == false)
                        ? (result.error ?? "agy execution failed")
                        : "agy execution failed"
                    emitted.append(.failed(conversationId: resolvedConversationId ?? latestConversationId, message: message))
                } else if status == "SUCCESS" {
                    if !hasEmittedTextDelta,
                       let fallbackResponse = result.response,
                       !fallbackResponse.isEmpty {
                        hasEmittedTextDelta = true
                        emitted.append(.textDelta(fallbackResponse))
                    }
                    emitted.append(.completed(conversationId: resolvedConversationId ?? latestConversationId, response: result.response))
                }
            }

        default:
            // Unknown event types are gracefully ignored per forward-compatibility rules.
            break
        }

        return emitted
    }

    private static func formatToolProgress(_ step: AgyStepUpdate) -> String {
        let toolName = step.toolName ?? step.toolInfo?.name ?? "tool"
        if toolName == "read_file" || toolName == "view_file" {
            if let docOpts = step.toolInfo?.parameters?["DocumentOptions"]?.objectValue {
                let startPage = docOpts["StartPage"]?.intValue
                let endPage = docOpts["EndPage"]?.intValue
                if let startPage, let endPage {
                    if startPage == endPage {
                        return "正在阅读 PDF 第 \(startPage) 页…"
                    }
                    return "正在阅读 PDF 第 \(startPage)–\(endPage) 页…"
                }
            }
            return "正在读取 PDF 文档…"
        }
        if toolName == "search_web" {
            return "正在联网检索…"
        }
        return "正在调用 \(toolName)…"
    }
}

private struct AgyRawEnvelope: Decodable {
    let event: String
    let conversationId: String?
    let stepUpdate: AgyStepUpdate?
    let result: AgyResult?

    enum CodingKeys: String, CodingKey {
        case event
        case conversationId = "conversation_id"
        case stepUpdate = "step_update"
        case result
    }
}

private struct AgyStepUpdate: Decodable {
    let conversationId: String?
    let stepIndex: Int?
    let state: String?
    let stepType: String?
    let textDelta: String?
    let toolName: String?
    let toolInfo: AgyToolInfo?

    enum CodingKeys: String, CodingKey {
        case conversationId = "conversation_id"
        case stepIndex = "step_index"
        case state
        case stepType = "step_type"
        case textDelta = "text_delta"
        case toolName = "tool_name"
        case toolInfo = "tool_info"
    }
}

private struct AgyToolInfo: Decodable {
    let name: String?
    let parameters: [String: JSONValue]?
}

private struct AgyResult: Decodable {
    let conversationId: String?
    let status: String?
    let response: String?
    let error: String?

    enum CodingKeys: String, CodingKey {
        case conversationId = "conversation_id"
        case status
        case response
        case error
    }
}

private extension JSONValue {
    var intValue: Int? {
        if case .number(let n) = self {
            return Int(n)
        }
        return nil
    }
}
