import Foundation
import OSLog

actor A2ALocalAgyAdapter {
    static let logger = Logger(subsystem: "dev.rubric.app", category: "A2ALocalAgyAdapter")

    final class ActiveRun {
        let streamId: String
        let taskId: String
        let contextId: String
        let requestId: JSONValue
        var session: (any AgyProcessSession)?
        var runnerTask: Task<Void, Never>?
        var isCancelled: Bool = false

        init(
            streamId: String,
            taskId: String,
            contextId: String,
            requestId: JSONValue
        ) {
            self.streamId = streamId
            self.taskId = taskId
            self.contextId = contextId
            self.requestId = requestId
        }
    }

    let executor: any AgyProcessExecuting
    let configProvider: @Sendable () async -> LocalAgyConfig
    let onConversationBound: (@Sendable (String, String) async -> Void)?
    let onConversationCleared: (@Sendable (String) async -> Void)?

    var conversationMap: [String: String] = [:]
    var contextInjectedConversations: Set<String> = []
    var activeDocumentId: String?
    var activeDocumentAgyConversationId: String?
    var activeDocumentSnapshot: ActivePDFDocumentContext?

    var runsByStreamId: [String: ActiveRun] = [:]
    var runsByTaskId: [String: ActiveRun] = [:]
    var streamIdByTaskId: [String: String] = [:]

    init(
        executor: any AgyProcessExecuting = FoundationAgyProcessExecutor(),
        configProvider: @escaping @Sendable () async -> LocalAgyConfig = { LocalAgyConfig() },
        onConversationBound: (@Sendable (String, String) async -> Void)? = nil,
        onConversationCleared: (@Sendable (String) async -> Void)? = nil
    ) {
        self.executor = executor
        self.configProvider = configProvider
        self.onConversationBound = onConversationBound
        self.onConversationCleared = onConversationCleared
    }

    func setActiveDocumentContext(documentId: String?, agyConversationId: String?) {
        self.activeDocumentId = documentId
        self.activeDocumentAgyConversationId = agyConversationId
        if let agyConversationId, !agyConversationId.isEmpty {
            conversationMap[agyConversationId] = agyConversationId
            if let documentId {
                conversationMap[documentId] = agyConversationId
            }
        }
    }

    func setActiveDocumentSnapshot(_ snapshot: ActivePDFDocumentContext?) {
        self.activeDocumentSnapshot = snapshot
    }

    func updateActiveDocumentCurrentPage(_ oneBasedPage: Int) {
        guard var snapshot = activeDocumentSnapshot else { return }
        snapshot.currentPage = oneBasedPage
        activeDocumentSnapshot = snapshot
    }

    func mappedConversationId(for contextId: String) -> String? {
        conversationMap[contextId]
    }

    // MARK: - A2A v1.0 Agent Card & JSON-RPC Fetch

    func handleFetch(params: A2AFetchParams) async -> A2AFetchResult {
        let normalizedPath = params.path.split(separator: "?").first.map(String.init) ?? params.path

        if params.method.uppercased() == "GET",
           normalizedPath == "/.well-known/agent-card.json" || normalizedPath == "/.well-known/agent.json" {
            return makeJSONResult(status: 200, object: Self.agentCardObject())
        }

        guard params.method.uppercased() == "POST" else {
            return makeJSONResult(status: 405, object: ["error": .string("Method Not Allowed")])
        }

        guard let bodyString = params.body,
              let bodyData = bodyString.data(using: .utf8) else {
            return makeJSONRPCErrorResult(id: .null, code: -32700, message: "Invalid JSON-RPC payload")
        }
        let rpc: JSONRPCRequestEnvelope
        do {
            rpc = try JSONDecoder().decode(JSONRPCRequestEnvelope.self, from: bodyData)
        } catch {
            Self.logger.warning("Failed decoding JSON-RPC fetch payload: \(error.localizedDescription, privacy: .public)")
            return makeJSONRPCErrorResult(id: .null, code: -32700, message: "Invalid JSON-RPC payload")
        }

        let reqId = rpc.id ?? .null

        switch rpc.method {
        case "CancelTask", "tasks/cancel":
            let taskId = rpc.params?["id"]?.stringValue ?? ""
            guard !taskId.isEmpty else {
                return makeJSONRPCErrorResult(id: reqId, code: -32602, message: "Missing task id for CancelTask")
            }
            let cancelledRun = await cancelByTaskId(taskId)
            let contextId = cancelledRun?.contextId ?? activeDocumentId ?? taskId
            let taskPayload: [String: JSONValue] = [
                "id": .string(taskId),
                "contextId": .string(contextId),
                "status": .object([
                    "state": .string("TASK_STATE_CANCELED"),
                    "timestamp": .string(Self.iso8601Timestamp())
                ]),
                "artifacts": .array([]),
                "history": .array([])
            ]
            return makeJSONResult(
                status: 200,
                object: [
                    "jsonrpc": .string("2.0"),
                    "id": reqId,
                    "result": .object(taskPayload)
                ]
            )

        case "SendMessage":
            guard let parsed = Self.parseSendMessageRequest(rpc) else {
                return makeJSONRPCErrorResult(id: reqId, code: -32602, message: "Invalid SendMessage parameters")
            }
            let contextId = parsed.contextId.flatMap { $0.isEmpty ? nil : $0 }
                ?? activeDocumentAgyConversationId
                ?? activeDocumentId
                ?? UUID().uuidString
            let taskId = parsed.taskId.flatMap { $0.isEmpty ? nil : $0 } ?? UUID().uuidString
            switch await executeOneShot(taskId: taskId, contextId: contextId, requestId: reqId, parsed: parsed) {
            case .success(let responseText):
                let taskObject: [String: JSONValue] = [
                    "id": .string(taskId),
                    "contextId": .string(contextId),
                    "status": .object([
                        "state": .string("TASK_STATE_COMPLETED"),
                        "timestamp": .string(Self.iso8601Timestamp())
                    ]),
                    "artifacts": .array([
                        .object([
                            "artifactId": .string(UUID().uuidString),
                            "name": .string("response"),
                            "description": .string("Agent response"),
                            "parts": .array([
                                .object([
                                    "text": .string(responseText),
                                    "mediaType": .string("text/markdown")
                                ])
                            ]),
                            "extensions": .array([])
                        ])
                    ]),
                    "history": .array([])
                ]
                return makeJSONResult(
                    status: 200,
                    object: [
                        "jsonrpc": .string("2.0"),
                        "id": reqId,
                        "result": .object(["task": .object(taskObject)])
                    ]
                )
            case .failure(let err):
                return makeJSONRPCErrorResult(id: reqId, code: -32000, message: err.localizedDescription)
            }

        default:
            return makeJSONRPCErrorResult(id: reqId, code: -32601, message: "Unsupported A2A method: \(rpc.method)")
        }
    }

    // MARK: - A2A v1.0 Streaming Lifecycle

    func startStream(
        params: A2AStreamStartParams,
        emit: @escaping @Sendable (A2AStreamEventPayload) async -> Void
    ) async -> A2AStreamStartResult {
        guard let bodyData = params.body.data(using: .utf8) else {
            await emit(
                A2AStreamEventPayload(
                    streamId: params.streamId,
                    kind: .error,
                    payload: nil,
                    message: "Invalid SendStreamingMessage JSON-RPC request"
                )
            )
            return A2AStreamStartResult(started: false)
        }
        let rpc: JSONRPCRequestEnvelope
        do {
            rpc = try JSONDecoder().decode(JSONRPCRequestEnvelope.self, from: bodyData)
        } catch {
            Self.logger.warning("Failed decoding SendStreamingMessage JSON-RPC payload: \(error.localizedDescription, privacy: .public)")
            await emit(
                A2AStreamEventPayload(
                    streamId: params.streamId,
                    kind: .error,
                    payload: nil,
                    message: "Invalid SendStreamingMessage JSON-RPC request"
                )
            )
            return A2AStreamStartResult(started: false)
        }
        guard let parsed = Self.parseSendMessageRequest(rpc) else {
            await emit(
                A2AStreamEventPayload(
                    streamId: params.streamId,
                    kind: .error,
                    payload: nil,
                    message: "Invalid SendStreamingMessage JSON-RPC request"
                )
            )
            return A2AStreamStartResult(started: false)
        }

        let requestId = rpc.id ?? .number(1)
        let contextId = parsed.contextId.flatMap { $0.isEmpty ? nil : $0 }
            ?? activeDocumentAgyConversationId
            ?? activeDocumentId
            ?? UUID().uuidString
        let taskId = parsed.taskId.flatMap { $0.isEmpty ? nil : $0 } ?? UUID().uuidString

        let run = ActiveRun(
            streamId: params.streamId,
            taskId: taskId,
            contextId: contextId,
            requestId: requestId
        )
        runsByStreamId[params.streamId] = run
        runsByTaskId[taskId] = run
        streamIdByTaskId[taskId] = params.streamId

        let streamId = params.streamId
        let task = Task { [weak self] in
            guard let self else { return }
            await self.runStreamingTurn(streamId: streamId, parsed: parsed, emit: emit)
        }
        run.runnerTask = task

        return A2AStreamStartResult(started: true)
    }

    func cancelStream(streamId: String, taskId: String? = nil) async -> Bool {
        var matched = false
        if let run = runsByStreamId[streamId] {
            run.isCancelled = true
            run.runnerTask?.cancel()
            await run.session?.cancel()
            matched = true
        }
        if let taskId, !taskId.isEmpty, let runByTask = runsByTaskId[taskId] {
            runByTask.isCancelled = true
            runByTask.runnerTask?.cancel()
            await runByTask.session?.cancel()
            matched = true
        }
        return matched
    }

    func cancelAll() async {
        let allRuns = Array(runsByStreamId.values)
        for run in allRuns {
            run.isCancelled = true
            run.runnerTask?.cancel()
            await run.session?.cancel()
        }
        runsByStreamId.removeAll()
        runsByTaskId.removeAll()
        streamIdByTaskId.removeAll()
    }

    // MARK: - Internal Run & Conversation State

    @discardableResult
    func cancelByTaskId(_ taskId: String) async -> ActiveRun? {
        guard let run = runsByTaskId[taskId] else { return nil }
        run.isCancelled = true
        run.runnerTask?.cancel()
        await run.session?.cancel()
        return run
    }

    func cleanupRun(_ run: ActiveRun) {
        runsByStreamId.removeValue(forKey: run.streamId)
        runsByTaskId.removeValue(forKey: run.taskId)
        streamIdByTaskId.removeValue(forKey: run.taskId)
    }

    func shouldIncludeFullDocument(for conversationId: String?) -> Bool {
        guard activeDocumentSnapshot != nil else { return false }
        guard let conversationId, !conversationId.isEmpty else { return true }
        return !contextInjectedConversations.contains(conversationId)
    }

    func resolveAgyConversationId(for contextId: String) -> String? {
        if let mapped = conversationMap[contextId], !mapped.isEmpty {
            return mapped
        }
        if let activeDoc = activeDocumentId, contextId == activeDoc,
           let seeded = activeDocumentAgyConversationId, !seeded.isEmpty {
            return seeded
        }
        return nil
    }

    func recordConversationMapping(contextId: String, agyConversationId: String) async {
        let previous = conversationMap[contextId]
        conversationMap[contextId] = agyConversationId
        conversationMap[agyConversationId] = agyConversationId
        if let activeDocumentId, contextId == activeDocumentId || previous == activeDocumentAgyConversationId || activeDocumentAgyConversationId == nil {
            activeDocumentAgyConversationId = agyConversationId
        }
        if previous != agyConversationId, let onConversationBound {
            await onConversationBound(contextId, agyConversationId)
        }
    }

    func clearConversationMapping(for contextId: String, staleId: String) {
        conversationMap.removeValue(forKey: contextId)
        conversationMap.removeValue(forKey: staleId)
        contextInjectedConversations.remove(staleId)
        if activeDocumentAgyConversationId == staleId {
            activeDocumentAgyConversationId = nil
        }
        if let activeDocumentId, conversationMap[activeDocumentId] == staleId {
            conversationMap.removeValue(forKey: activeDocumentId)
        }
    }
}
