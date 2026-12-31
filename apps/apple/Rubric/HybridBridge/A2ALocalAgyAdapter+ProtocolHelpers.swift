import Foundation

extension A2ALocalAgyAdapter {
    struct ParsedSendMessageRequest: Sendable, Equatable {
        let contextId: String?
        let taskId: String?
        let textSegments: [String]
        let pdfContexts: [PdfContextDataPart]
        let prompt: String
    }

    nonisolated static func buildArguments(
        prompt: String,
        conversationId: String?,
        config: LocalAgyConfig,
        workspaceDirectory: String? = nil
    ) -> [String] {
        var args = ["--output-format=stream-json"]
        if let workspaceDirectory, !workspaceDirectory.isEmpty {
            args.append("--add-dir=\(workspaceDirectory)")
        }
        if let conversationId, !conversationId.isEmpty {
            args.append("--conversation=\(conversationId)")
        }
        if let model = config.model, !model.isEmpty {
            args.append("--model=\(model)")
        }
        if let effort = config.effort, !effort.isEmpty {
            args.append("--effort=\(effort)")
        }
        if config.useNoServer {
            args.append("--no-server")
        }
        args.append("-p=\(prompt)")
        return args
    }

    nonisolated static func isStaleConversationError(_ message: String) -> Bool {
        let lower = message.lowercased()
        return lower.contains("conversation") && lower.contains("not found")
    }

    nonisolated static func parseSendMessageRequest(_ rpc: JSONRPCRequestEnvelope) -> ParsedSendMessageRequest? {
        guard rpc.method == "SendStreamingMessage" || rpc.method == "SendMessage" || rpc.method == "message/stream" else {
            return nil
        }
        guard let messageObj = rpc.params?["message"]?.objectValue else {
            return nil
        }

        let contextId = messageObj["contextId"]?.stringValue
        let taskId = messageObj["taskId"]?.stringValue
        var textSegments: [String] = []
        var pdfContexts: [PdfContextDataPart] = []

        if case .array(let parts)? = messageObj["parts"] {
            for part in parts {
                guard let partObj = part.objectValue else { continue }
                if let text = partObj["text"]?.stringValue {
                    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty {
                        textSegments.append(trimmed)
                    }
                }
                if let dataValue = partObj["data"],
                   case .object(let dataDict) = dataValue,
                   dataDict["type"]?.stringValue == "pdf_context" {
                    do {
                        let encoded = try JSONEncoder().encode(dataValue)
                        let pdfCtx = try JSONDecoder().decode(PdfContextDataPart.self, from: encoded)
                        pdfContexts.append(pdfCtx)
                    } catch {
                        Self.logger.warning("Failed decoding pdf_context DataPart: \(error.localizedDescription, privacy: .public)")
                    }
                }
            }
        }

        let prompt = buildPrompt(textSegments: textSegments, pdfContexts: pdfContexts)
        guard !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        return ParsedSendMessageRequest(
            contextId: contextId,
            taskId: taskId,
            textSegments: textSegments,
            pdfContexts: pdfContexts,
            prompt: prompt
        )
    }

    nonisolated static func buildPrompt(
        textSegments: [String],
        pdfContexts: [PdfContextDataPart],
        documentContext: ActivePDFDocumentContext? = nil,
        includeFullDocument: Bool = false
    ) -> String {
        var sections: [String] = []

        sections.append(
            "You are Rubric, an academic reading assistant embedded inside the user's macOS PDF reader. Ground your answers in the active PDF document—never ask the user to upload or paste the file when a local path is provided. Always cite 1-based page numbers using the exact clickable marker format [p.N] (for example [p.4]). Respond in the same language as the user's request."
        )

        if let doc = documentContext {
            if includeFullDocument {
                var metaLines: [String] = [
                    "Active PDF Document:",
                    "- Title: \(doc.title)",
                    "- Total pages: \(doc.pageCount)",
                    "- Current viewing page: [p.\(doc.currentPage)]"
                ]
                if let filePath = doc.filePath, !filePath.isEmpty {
                    metaLines.append("- Local PDF file path: \(filePath)")
                    metaLines.append("- Reading hint: Use read_file with DocumentOptions (StartPage/EndPage) to read only the specific pages needed from this PDF on demand.")
                }
                sections.append(metaLines.joined(separator: "\n"))

                if !doc.outlineSummary.isEmpty {
                    sections.append("Document Outline (Table of Contents):\n\(doc.outlineSummary)")
                }
            } else {
                sections.append(
                    "Active PDF viewport: \"\(doc.title)\" — currently viewing [p.\(doc.currentPage)] of \(doc.pageCount)."
                )
            }
        }

        if !pdfContexts.isEmpty {
            for ctx in pdfContexts {
                let header: String
                switch ctx.mode {
                case .ask:
                    header = "User-Selected PDF Excerpt from \"\(ctx.title)\" [p.\(ctx.page)] (Mode: Q&A):"
                case .deepTranslate:
                    header = "User-Selected PDF Excerpt from \"\(ctx.title)\" [p.\(ctx.page)] (Mode: High-Precision Academic Translation — preserve technical terminology, logical nuance, and mathematical notation):"
                case .explain:
                    header = "User-Selected PDF Excerpt from \"\(ctx.title)\" [p.\(ctx.page)] (Mode: Explain Formula & Terminology):"
                }
                sections.append("\(header)\n\"\"\"\n\(ctx.text)\n\"\"\"")
            }
        }

        let userQuery = textSegments.joined(separator: "\n\n").trimmingCharacters(in: .whitespacesAndNewlines)
        if !userQuery.isEmpty {
            sections.append("User request:\n\(userQuery)")
        }

        return sections.joined(separator: "\n\n")
    }

    nonisolated static func sseFrameString(requestId: JSONValue, result: [String: JSONValue]) -> String? {
        let envelope: [String: JSONValue] = [
            "jsonrpc": .string("2.0"),
            "id": requestId,
            "result": .object(result)
        ]
        do {
            let data = try JSONEncoder().encode(envelope)
            guard let json = String(data: data, encoding: .utf8) else {
                Self.logger.error("Failed converting encoded SSE frame to UTF-8 string")
                return nil
            }
            return "data: \(json)\n\n"
        } catch {
            Self.logger.error("Failed encoding SSE frame: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    nonisolated static func statusUpdateObject(
        taskId: String,
        contextId: String,
        state: String,
        statusMessage: String? = nil
    ) -> [String: JSONValue] {
        var statusDict: [String: JSONValue] = [
            "state": .string(state),
            "timestamp": .string(iso8601Timestamp())
        ]
        if let statusMessage, !statusMessage.isEmpty {
            statusDict["message"] = .object([
                "messageId": .string(UUID().uuidString),
                "role": .string("ROLE_AGENT"),
                "parts": .array([
                    .object([
                        "text": .string(statusMessage),
                        "mediaType": .string("text/plain")
                    ])
                ])
            ])
        }
        return [
            "statusUpdate": .object([
                "taskId": .string(taskId),
                "contextId": .string(contextId),
                "status": .object(statusDict)
            ])
        ]
    }

    nonisolated static func artifactUpdateObject(
        taskId: String,
        contextId: String,
        artifactId: String,
        textDelta: String,
        lastChunk: Bool
    ) -> [String: JSONValue] {
        [
            "artifactUpdate": .object([
                "taskId": .string(taskId),
                "contextId": .string(contextId),
                "artifact": .object([
                    "artifactId": .string(artifactId),
                    "name": .string("response"),
                    "description": .string("Agent response"),
                    "parts": .array([
                        .object([
                            "text": .string(textDelta),
                            "mediaType": .string("text/markdown")
                        ])
                    ]),
                    "extensions": .array([])
                ]),
                "append": .bool(true),
                "lastChunk": .bool(lastChunk)
            ])
        ]
    }

    nonisolated static func agentCardObject() -> [String: JSONValue] {
        [
            "name": .string("Antigravity Local Agent (agy)"),
            "description": .string("Local academic reading assistant powered by agy CLI via A2A v1.0"),
            "version": .string("1.0.0"),
            "supportedInterfaces": .array([
                .object([
                    "url": .string(RubricConstants.virtualA2ABaseURL),
                    "protocolBinding": .string("JSONRPC"),
                    "tenant": .string(""),
                    "protocolVersion": .string("1.0")
                ])
            ]),
            "capabilities": .object([
                "streaming": .bool(true),
                "pushNotifications": .bool(false),
                "extensions": .array([])
            ]),
            "defaultInputModes": .array([
                .string("text/plain"),
                .string("application/json")
            ]),
            "defaultOutputModes": .array([
                .string("text/markdown"),
                .string("text/plain")
            ]),
            "skills": .array([
                .object([
                    "id": .string("paper-qa"),
                    "name": .string("Paper Q&A"),
                    "description": .string("Answer questions about the active PDF with [p.N] page citations."),
                    "tags": .array([.string("pdf"), .string("academic"), .string("qa")])
                ]),
                .object([
                    "id": .string("academic-translate"),
                    "name": .string("Academic Translation"),
                    "description": .string("High-precision academic translation preserving terminology and equations."),
                    "tags": .array([.string("translation"), .string("academic")])
                ]),
                .object([
                    "id": .string("explain-formula"),
                    "name": .string("Explain Formula & Terminology"),
                    "description": .string("Break down mathematical notation, proofs, and domain terms."),
                    "tags": .array([.string("math"), .string("explanation")])
                ])
            ]),
            "securitySchemes": .object([:]),
            "securityRequirements": .array([]),
            "signatures": .array([])
        ]
    }

    nonisolated static func iso8601Timestamp() -> String {
        Date.now.ISO8601Format()
    }

    func makeJSONResult(status: Int, object: [String: JSONValue]) -> A2AFetchResult {
        do {
            let data = try JSONEncoder().encode(object)
            let body = String(data: data, encoding: .utf8) ?? "{}"
            return A2AFetchResult(
                status: status,
                headers: ["Content-Type": "application/json"],
                body: body
            )
        } catch {
            return A2AFetchResult(
                status: 500,
                headers: ["Content-Type": "application/json"],
                body: "{\"error\":\"Encoding failure\"}"
            )
        }
    }

    func makeJSONRPCErrorResult(id: JSONValue, code: Int, message: String) -> A2AFetchResult {
        makeJSONResult(
            status: 200,
            object: [
                "jsonrpc": .string("2.0"),
                "id": id,
                "error": .object([
                    "code": .number(Double(code)),
                    "message": .string(message)
                ])
            ]
        )
    }
}
