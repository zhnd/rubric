import Foundation
import OSLog

extension A2ALocalAgyAdapter {
    enum AttemptOutcome: Sendable {
        case completed
        case cancelled
        case staleConversation(String)
        case failed(String)
    }

    // MARK: - Streaming Execution & Stale Conversation Recovery

    func runStreamingTurn(
        streamId: String,
        parsed: ParsedSendMessageRequest,
        emit: @escaping @Sendable (A2AStreamEventPayload) async -> Void
    ) async {
        guard let run = runsByStreamId[streamId] else { return }
        defer { cleanupRun(run) }

        await emitStatusFrame(run: run, state: "TASK_STATE_WORKING", statusMessage: "正在启动本地助手…", emit: emit)

        let config = await configProvider()
        let initialConversationId = resolveAgyConversationId(for: run.contextId)
        let includeFullFirstAttempt = shouldIncludeFullDocument(for: initialConversationId)
        let firstPrompt = Self.buildPrompt(
            textSegments: parsed.textSegments,
            pdfContexts: parsed.pdfContexts,
            documentContext: activeDocumentSnapshot,
            includeFullDocument: includeFullFirstAttempt
        )
        let artifactId = UUID().uuidString

        let firstAttempt = await executeStreamingAttempt(
            run: run,
            prompt: firstPrompt,
            conversationId: initialConversationId,
            injectedFullDocument: includeFullFirstAttempt,
            config: config,
            artifactId: artifactId,
            emit: emit
        )

        switch firstAttempt {
        case .completed, .cancelled, .failed:
            await finalizeStreamingOutcome(firstAttempt, run: run, emit: emit)

        case .staleConversation(let staleId):
            Self.logger.warning("Clearing stale agy conversation id \(staleId, privacy: .public) and retrying once without --conversation")
            clearConversationMapping(for: run.contextId, staleId: staleId)
            if let onConversationCleared {
                await onConversationCleared(run.contextId)
            }

            let retryPrompt = Self.buildPrompt(
                textSegments: parsed.textSegments,
                pdfContexts: parsed.pdfContexts,
                documentContext: activeDocumentSnapshot,
                includeFullDocument: true
            )
            let retryAttempt = await executeStreamingAttempt(
                run: run,
                prompt: retryPrompt,
                conversationId: nil,
                injectedFullDocument: true,
                config: config,
                artifactId: artifactId,
                emit: emit
            )
            await finalizeStreamingOutcome(retryAttempt, run: run, emit: emit)
        }
    }

    private func finalizeStreamingOutcome(
        _ outcome: AttemptOutcome,
        run: ActiveRun,
        emit: @escaping @Sendable (A2AStreamEventPayload) async -> Void
    ) async {
        switch outcome {
        case .completed:
            if !run.isCancelled {
                await emitStatusFrame(run: run, state: "TASK_STATE_COMPLETED", statusMessage: nil, emit: emit)
            }
            await emit(A2AStreamEventPayload(streamId: run.streamId, kind: .done, payload: nil, message: nil))

        case .cancelled:
            await emitStatusFrame(run: run, state: "TASK_STATE_CANCELED", statusMessage: nil, emit: emit)
            await emit(A2AStreamEventPayload(streamId: run.streamId, kind: .done, payload: nil, message: nil))

        case .staleConversation(let msg), .failed(let msg):
            await emit(A2AStreamEventPayload(streamId: run.streamId, kind: .error, payload: nil, message: msg))
        }
    }

    private func emitStatusFrame(
        run: ActiveRun,
        state: String,
        statusMessage: String?,
        emit: @escaping @Sendable (A2AStreamEventPayload) async -> Void
    ) async {
        guard let frame = Self.sseFrameString(
            requestId: run.requestId,
            result: Self.statusUpdateObject(
                taskId: run.taskId,
                contextId: run.contextId,
                state: state,
                statusMessage: statusMessage
            )
        ) else {
            return
        }
        await emit(A2AStreamEventPayload(streamId: run.streamId, kind: .data, payload: frame, message: nil))
    }

    private func executeStreamingAttempt(
        run: ActiveRun,
        prompt: String,
        conversationId: String?,
        injectedFullDocument: Bool,
        config: LocalAgyConfig,
        artifactId: String,
        emit: @escaping @Sendable (A2AStreamEventPayload) async -> Void
    ) async -> AttemptOutcome {
        if run.isCancelled || Task.isCancelled {
            return .cancelled
        }
        let args = Self.buildArguments(
            prompt: prompt,
            conversationId: conversationId,
            config: config,
            workspaceDirectory: activeDocumentSnapshot?.parentDirectoryPath
        )
        let session: any AgyProcessSession
        do {
            session = try executor.start(arguments: args, config: config)
        } catch {
            return .failed(error.localizedDescription)
        }
        run.session = session
        if run.isCancelled || Task.isCancelled {
            await session.cancel()
            return .cancelled
        }

        var parser = AgyNDJSONParser()
        var stderrBuffer = Data()
        var didComplete = false
        var terminalFailureMessage: String?
        var exitStatus: Int32 = 0
        var observedConversationId = conversationId

        for await output in session.stream {
            if run.isCancelled || Task.isCancelled {
                await session.cancel()
                return .cancelled
            }

            switch output {
            case .stdout(let data):
                await processStreamingEvents(
                    parser.append(data: data),
                    emitProgress: true,
                    run: run,
                    artifactId: artifactId,
                    observedConversationId: &observedConversationId,
                    didComplete: &didComplete,
                    terminalFailureMessage: &terminalFailureMessage,
                    emit: emit
                )

            case .stderr(let data):
                stderrBuffer.append(data)

            case .terminated(let status):
                exitStatus = status
                await processStreamingEvents(
                    parser.finish(),
                    emitProgress: false,
                    run: run,
                    artifactId: artifactId,
                    observedConversationId: &observedConversationId,
                    didComplete: &didComplete,
                    terminalFailureMessage: &terminalFailureMessage,
                    emit: emit
                )
            }
        }

        if run.isCancelled || Task.isCancelled {
            return .cancelled
        }

        if let failure = terminalFailureMessage {
            if let convId = conversationId, Self.isStaleConversationError(failure) {
                return .staleConversation(convId)
            }
            return .failed(failure)
        }

        if exitStatus != 0 && !didComplete {
            let stderrText = String(data: stderrBuffer, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let msg = stderrText.isEmpty ? "agy exited with status \(exitStatus)" : stderrText
            if let convId = conversationId, Self.isStaleConversationError(msg) {
                return .staleConversation(convId)
            }
            return .failed(msg)
        }

        if injectedFullDocument, let convId = observedConversationId, !convId.isEmpty {
            contextInjectedConversations.insert(convId)
        }

        return .completed
    }

    private func processStreamingEvents(
        _ events: [AgyParsedEvent],
        emitProgress: Bool,
        run: ActiveRun,
        artifactId: String,
        observedConversationId: inout String?,
        didComplete: inout Bool,
        terminalFailureMessage: inout String?,
        emit: @escaping @Sendable (A2AStreamEventPayload) async -> Void
    ) async {
        for event in events {
            switch event {
            case .conversationIdentified(let convId):
                observedConversationId = convId
                await recordConversationMapping(contextId: run.contextId, agyConversationId: convId)

            case .statusProgress(let statusText):
                guard emitProgress else { break }
                await emitStatusFrame(run: run, state: "TASK_STATE_WORKING", statusMessage: statusText, emit: emit)

            case .textDelta(let delta):
                if let frame = Self.sseFrameString(
                    requestId: run.requestId,
                    result: Self.artifactUpdateObject(
                        taskId: run.taskId,
                        contextId: run.contextId,
                        artifactId: artifactId,
                        textDelta: delta,
                        lastChunk: false
                    )
                ) {
                    await emit(A2AStreamEventPayload(streamId: run.streamId, kind: .data, payload: frame, message: nil))
                }

            case .completed(let convId, _):
                if let convId, !convId.isEmpty {
                    observedConversationId = convId
                    await recordConversationMapping(contextId: run.contextId, agyConversationId: convId)
                }
                didComplete = true

            case .failed(_, let message):
                terminalFailureMessage = message
            }
        }
    }

    // MARK: - Non-Streaming SendMessage Fallback

    func executeOneShot(
        taskId: String,
        contextId: String,
        requestId: JSONValue,
        parsed: ParsedSendMessageRequest
    ) async -> Result<String, LocalAgyError> {
        let streamId = "oneshot-\(taskId)"
        let run = ActiveRun(
            streamId: streamId,
            taskId: taskId,
            contextId: contextId,
            requestId: requestId
        )
        runsByStreamId[streamId] = run
        runsByTaskId[taskId] = run
        streamIdByTaskId[taskId] = streamId
        defer { cleanupRun(run) }

        let config = await configProvider()
        if run.isCancelled || Task.isCancelled {
            return .failure(.processFailed("Request cancelled"))
        }
        let initialConvId = resolveAgyConversationId(for: contextId)
        let includeFull = shouldIncludeFullDocument(for: initialConvId)
        let firstPrompt = Self.buildPrompt(
            textSegments: parsed.textSegments,
            pdfContexts: parsed.pdfContexts,
            documentContext: activeDocumentSnapshot,
            includeFullDocument: includeFull
        )
        let first = await runOneShotAttempt(
            run: run,
            contextId: contextId,
            prompt: firstPrompt,
            conversationId: initialConvId,
            injectedFullDocument: includeFull,
            config: config
        )
        switch first {
        case .success(let text):
            return .success(text)
        case .failure(let err):
            if run.isCancelled || Task.isCancelled {
                return .failure(.processFailed("Request cancelled"))
            }
            if let initialConvId, Self.isStaleConversationError(err.localizedDescription) {
                clearConversationMapping(for: contextId, staleId: initialConvId)
                if let onConversationCleared {
                    await onConversationCleared(contextId)
                }
                let retryPrompt = Self.buildPrompt(
                    textSegments: parsed.textSegments,
                    pdfContexts: parsed.pdfContexts,
                    documentContext: activeDocumentSnapshot,
                    includeFullDocument: true
                )
                return await runOneShotAttempt(
                    run: run,
                    contextId: contextId,
                    prompt: retryPrompt,
                    conversationId: nil,
                    injectedFullDocument: true,
                    config: config
                )
            }
            return .failure(err)
        }
    }

    private func runOneShotAttempt(
        run: ActiveRun,
        contextId: String,
        prompt: String,
        conversationId: String?,
        injectedFullDocument: Bool,
        config: LocalAgyConfig
    ) async -> Result<String, LocalAgyError> {
        if run.isCancelled || Task.isCancelled {
            return .failure(.processFailed("Request cancelled"))
        }
        let args = Self.buildArguments(
            prompt: prompt,
            conversationId: conversationId,
            config: config,
            workspaceDirectory: activeDocumentSnapshot?.parentDirectoryPath
        )
        let session: any AgyProcessSession
        do {
            session = try executor.start(arguments: args, config: config)
        } catch let error as LocalAgyError {
            return .failure(error)
        } catch {
            return .failure(.launchFailed(error.localizedDescription))
        }
        run.session = session
        if run.isCancelled || Task.isCancelled {
            await session.cancel()
            return .failure(.processFailed("Request cancelled"))
        }

        var parser = AgyNDJSONParser()
        var textOutput = ""
        var stderrBuffer = Data()
        var failureMessage: String?
        var exitStatus: Int32 = 0
        var observedConversationId = conversationId

        for await output in session.stream {
            if run.isCancelled || Task.isCancelled {
                await session.cancel()
                return .failure(.processFailed("Request cancelled"))
            }
            switch output {
            case .stdout(let data):
                await collectOneShotEvents(
                    parser.append(data: data),
                    contextId: contextId,
                    observedConversationId: &observedConversationId,
                    textOutput: &textOutput,
                    failureMessage: &failureMessage
                )
            case .stderr(let data):
                stderrBuffer.append(data)
            case .terminated(let status):
                exitStatus = status
                await collectOneShotEvents(
                    parser.finish(),
                    contextId: contextId,
                    observedConversationId: &observedConversationId,
                    textOutput: &textOutput,
                    failureMessage: &failureMessage
                )
            }
        }

        if run.isCancelled || Task.isCancelled {
            return .failure(.processFailed("Request cancelled"))
        }

        if let failureMessage {
            return .failure(.processFailed(failureMessage))
        }
        if exitStatus != 0 {
            let stderrText = String(data: stderrBuffer, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return .failure(.processFailed(stderrText.isEmpty ? "agy exited with status \(exitStatus)" : stderrText))
        }
        if injectedFullDocument, let convId = observedConversationId, !convId.isEmpty {
            contextInjectedConversations.insert(convId)
        }
        return .success(textOutput)
    }

    private func collectOneShotEvents(
        _ events: [AgyParsedEvent],
        contextId: String,
        observedConversationId: inout String?,
        textOutput: inout String,
        failureMessage: inout String?
    ) async {
        for event in events {
            switch event {
            case .conversationIdentified(let convId):
                observedConversationId = convId
                await recordConversationMapping(contextId: contextId, agyConversationId: convId)
            case .statusProgress:
                break
            case .textDelta(let delta):
                textOutput += delta
            case .completed(let convId, _):
                if let convId, !convId.isEmpty {
                    observedConversationId = convId
                    await recordConversationMapping(contextId: contextId, agyConversationId: convId)
                }
            case .failed(_, let message):
                failureMessage = message
            }
        }
    }
}
