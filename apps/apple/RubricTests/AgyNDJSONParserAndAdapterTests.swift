import Foundation
import XCTest
@testable import Rubric

final class AgyNDJSONParserTests: XCTestCase {
    func testVerbatimSuccessFixtureEmitsActiveAndDoneTextDeltasWithoutDuplicatingResult() {
        let lines = [
            #"{"event":"init","conversation_id":"4b860785-2f0d-411c-a555-105889c9e605","init":{"cwd":"/Users/void/dev/projects/rubric","tools":[],"permission_mode":"always-proceed"}}"#,
            #"{"event":"step_update","step_update":{"conversation_id":"4b860785-2f0d-411c-a555-105889c9e605","step_index":0,"state":"DONE","step_type":"user_input"}}"#,
            #"{"event":"step_update","step_update":{"conversation_id":"4b860785-2f0d-411c-a555-105889c9e605","step_index":3,"state":"DONE","step_type":"system_message","duration_seconds":0.000464}}"#,
            #"{"event":"step_update","step_update":{"conversation_id":"4b860785-2f0d-411c-a555-105889c9e605","step_index":1,"state":"ACTIVE","step_type":"agent_response","text_delta":"OK"}}"#,
            #"{"event":"step_update","step_update":{"conversation_id":"4b860785-2f0d-411c-a555-105889c9e605","step_index":1,"state":"DONE","step_type":"agent_response","text_delta":"\n","duration_seconds":7.109792,"usage":{"input_tokens":28382,"output_tokens":23,"thinking_tokens":21,"cache_read_tokens":0,"total_tokens":28405}}}"#,
            #"{"event":"result","result":{"conversation_id":"4b860785-2f0d-411c-a555-105889c9e605","status":"SUCCESS","response":"OK\n","duration_seconds":10.544988,"num_turns":1,"usage":{"input_tokens":28382,"output_tokens":23,"thinking_tokens":21,"cache_read_tokens":0,"total_tokens":28405}}}"#
        ]

        var parser = AgyNDJSONParser()
        var allEvents: [AgyParsedEvent] = []
        for line in lines {
            allEvents.append(contentsOf: parser.parseLine(line))
        }

        XCTAssertEqual(
            allEvents,
            [
                .conversationIdentified("4b860785-2f0d-411c-a555-105889c9e605"),
                .statusProgress("已连接，正在分析问题…"),
                .textDelta("OK"),
                .textDelta("\n"),
                .completed(conversationId: "4b860785-2f0d-411c-a555-105889c9e605", response: "OK\n")
            ]
        )
    }

    func testVerbatimErrorFixtureEmitsFailedAndIgnoresAllZeroConversationId() {
        let errorLine = #"{"event":"result","result":{"conversation_id":"00000000-0000-0000-0000-000000000000","status":"ERROR","response":"","error":"conversation \"00000000-0000-0000-0000-000000000000\" not found","duration_seconds":0.000288792,"num_turns":0,"usage":{"input_tokens":0,"output_tokens":0,"thinking_tokens":0,"cache_read_tokens":0,"total_tokens":0},"finished_reason":"error"}}"#

        var parser = AgyNDJSONParser()
        let events = parser.parseLine(errorLine)

        XCTAssertNil(parser.latestConversationId)
        XCTAssertEqual(
            events,
            [
                .failed(
                    conversationId: "00000000-0000-0000-0000-000000000000",
                    message: #"conversation "00000000-0000-0000-0000-000000000000" not found"#
                )
            ]
        )
    }

    func testFallbackResultResponseEmitsWhenNoTextDeltasWereSeen() {
        let lines = [
            #"{"event":"init","conversation_id":"conv-fallback"}"#,
            #"{"event":"result","result":{"conversation_id":"conv-fallback","status":"SUCCESS","response":"Final fallback answer [p.2]."}}"#
        ]

        var parser = AgyNDJSONParser()
        var events: [AgyParsedEvent] = []
        for line in lines {
            events.append(contentsOf: parser.parseLine(line))
        }

        XCTAssertEqual(
            events,
            [
                .conversationIdentified("conv-fallback"),
                .statusProgress("已连接，正在分析问题…"),
                .textDelta("Final fallback answer [p.2]."),
                .completed(conversationId: "conv-fallback", response: "Final fallback answer [p.2].")
            ]
        )
    }

    func testToolReadFileEmitsReadablePageRangeProgress() {
        let lines = [
            #"{"event":"step_update","step_update":{"conversation_id":"conv-tool","step_index":2,"state":"ACTIVE","step_type":"tool","tool_name":"read_file","tool_info":{"name":"read_file","parameters":{"DocumentOptions":{"StartPage":1,"EndPage":3},"Path":"/tmp/paper.pdf"}}}}"#,
            #"{"event":"step_update","step_update":{"conversation_id":"conv-tool","step_index":2,"state":"DONE","step_type":"tool","tool_name":"read_file"}}"#
        ]
        var parser = AgyNDJSONParser()
        let events = lines.flatMap { parser.parseLine($0) }
        XCTAssertEqual(
            events,
            [
                .conversationIdentified("conv-tool"),
                .statusProgress("正在阅读 PDF 第 1–3 页…"),
                .statusProgress("正在整理回答…")
            ]
        )
    }

    func testUnknownStepTypesAndPartialChunksHandledGracefully() throws {
        let payload = [
            "not-json-diagnostic-line",
            #"{"event":"step_update","step_update":{"conversation_id":"conv-chunk","step_index":0,"state":"ACTIVE","step_type":"thinking","text_delta":"secret"}}"#,
            #"{"event":"future_event","payload":{"foo":"bar"}}"#,
            #"{"event":"step_update","step_update":{"conversation_id":"conv-chunk","step_index":1,"state":"ACTIVE","step_type":"agent_response","text_delta":"Hello"}}"#,
            #"{"event":"result","result":{"conversation_id":"conv-chunk","status":"SUCCESS","response":"Hello"}}"#
        ].joined(separator: "\n")

        let data = try XCTUnwrap(payload.data(using: .utf8))
        let splitPoint = data.count / 2

        var parser = AgyNDJSONParser()
        var collected: [AgyParsedEvent] = []
        collected.append(contentsOf: parser.append(data: data.prefix(splitPoint)))
        collected.append(contentsOf: parser.append(data: data.dropFirst(splitPoint)))
        collected.append(contentsOf: parser.finish())

        XCTAssertEqual(
            collected,
            [
                .conversationIdentified("conv-chunk"),
                .textDelta("Hello"),
                .completed(conversationId: "conv-chunk", response: "Hello")
            ]
        )
    }
}

final class A2ALocalAgyAdapterTests: XCTestCase {
    func testVirtualAgentCardResponse() async throws {
        let adapter = A2ALocalAgyAdapter(executor: MockAgyExecutor(handlers: []))
        let result = await adapter.handleFetch(
            params: A2AFetchParams(
                agentId: RubricConstants.localAgentId,
                path: "/.well-known/agent-card.json",
                method: "GET",
                headers: nil,
                body: nil
            )
        )

        XCTAssertEqual(result.status, 200)
        let card = try decodeJSONObject(result.body)
        XCTAssertEqual(card["name"] as? String, "Antigravity Local Agent (agy)")

        let capabilities = try XCTUnwrap(card["capabilities"] as? [String: Any])
        XCTAssertEqual(capabilities["streaming"] as? Bool, true)

        let interfaces = try XCTUnwrap(card["supportedInterfaces"] as? [[String: Any]])
        XCTAssertEqual(interfaces.first?["protocolBinding"] as? String, "JSONRPC")
        XCTAssertEqual(interfaces.first?["protocolVersion"] as? String, "1.0")
        XCTAssertEqual(interfaces.first?["url"] as? String, RubricConstants.virtualA2ABaseURL)
    }

    func testPdfContextDataPartPromptFormatting() {
        let rpc = JSONRPCRequestEnvelope(
            jsonrpc: "2.0",
            id: .number(7),
            method: "SendStreamingMessage",
            params: [
                "message": .object([
                    "messageId": .string("msg-1"),
                    "contextId": .string("doc-1"),
                    "role": .string("ROLE_USER"),
                    "parts": .array([
                        .object([
                            "data": .object([
                                "type": .string("pdf_context"),
                                "docId": .string("doc-1"),
                                "title": .string("Attention Is All You Need"),
                                "page": .number(4),
                                "rects": .array([.array([.number(10), .number(20), .number(100), .number(12)])]),
                                "text": .string("Multi-head attention allows the model to jointly attend to information."),
                                "mode": .string("deep_translate")
                            ]),
                            "mediaType": .string("application/json")
                        ]),
                        .object([
                            "text": .string("Please translate accurately."),
                            "mediaType": .string("text/plain")
                        ])
                    ])
                ])
            ]
        )

        let parsed = A2ALocalAgyAdapter.parseSendMessageRequest(rpc)
        XCTAssertNotNil(parsed)
        XCTAssertEqual(parsed?.contextId, "doc-1")
        let prompt = parsed?.prompt ?? ""
        XCTAssertTrue(prompt.contains("[p.N]"))
        XCTAssertTrue(prompt.contains("Attention Is All You Need"))
        XCTAssertTrue(prompt.contains("[p.4]"))
        XCTAssertTrue(prompt.contains("High-Precision Academic Translation"))
        XCTAssertTrue(prompt.contains("Multi-head attention allows the model to jointly attend to information."))
        XCTAssertTrue(prompt.contains("Please translate accurately."))
    }

    func testMultiTurnConversationBindingAndSSEFrames() async throws {
        let executor = MockAgyExecutor(handlers: [
            { _ in
                let lines = [
                    #"{"event":"init","conversation_id":"agy-conv-101"}"#,
                    #"{"event":"step_update","step_update":{"conversation_id":"agy-conv-101","step_index":1,"state":"ACTIVE","step_type":"agent_response","text_delta":"Answer [p.4]."}}"#,
                    #"{"event":"result","result":{"conversation_id":"agy-conv-101","status":"SUCCESS","response":"Answer [p.4]."}}"#
                ].joined(separator: "\n") + "\n"
                return [.stdout(Data(lines.utf8)), .terminated(0)]
            },
            { _ in
                let lines = [
                    #"{"event":"init","conversation_id":"agy-conv-101"}"#,
                    #"{"event":"step_update","step_update":{"conversation_id":"agy-conv-101","step_index":1,"state":"ACTIVE","step_type":"agent_response","text_delta":"Follow-up [p.5]."}}"#,
                    #"{"event":"result","result":{"conversation_id":"agy-conv-101","status":"SUCCESS","response":"Follow-up [p.5]."}}"#
                ].joined(separator: "\n") + "\n"
                return [.stdout(Data(lines.utf8)), .terminated(0)]
            }
        ])

        let recorder = BindingRecorder()
        let adapter = A2ALocalAgyAdapter(
            executor: executor,
            onConversationBound: { ctx, conv in
                await recorder.recordBound(contextId: ctx, conversationId: conv)
            }
        )

        // Turn 1: no conversation mapped yet -> omits --conversation
        let collector1 = StreamEventCollector()
        let start1 = await adapter.startStream(
            params: A2AStreamStartParams(
                streamId: "stream-1",
                agentId: RubricConstants.localAgentId,
                body: makeSendStreamingBody(id: 42, contextId: "doc-ctx-1", taskId: "task-1", text: "Explain"),
                headers: nil
            ),
            emit: { event in await collector1.append(event) }
        )
        XCTAssertTrue(start1.started)
        let events1 = await collector1.waitForTerminal(expectedCountAtLeast: 4)

        let args1 = await executor.recordedArguments(at: 0)
        XCTAssertFalse(args1.contains(where: { $0.hasPrefix("--conversation=") }))
        XCTAssertTrue(args1.contains("--output-format=stream-json"))
        XCTAssertTrue(args1.contains(where: { $0.hasPrefix("-p=") }))

        let boundPairs = await recorder.boundPairs()
        XCTAssertEqual(boundPairs.first?.0, "doc-ctx-1")
        XCTAssertEqual(boundPairs.first?.1, "agy-conv-101")

        // Verify SSE JSON-RPC frames echo id == 42 (working + init progress + artifact + completed)
        let dataPayloads1 = events1.filter { $0.kind == .data }.compactMap(\.payload)
        XCTAssertEqual(dataPayloads1.count, 4)
        let workingJSON = try decodeSSEFrameJSON(dataPayloads1[0])
        XCTAssertEqual(workingJSON["id"] as? Int, 42)
        let workingResult = try XCTUnwrap(workingJSON["result"] as? [String: Any])
        let workingStatus = try XCTUnwrap((workingResult["statusUpdate"] as? [String: Any])?["status"] as? [String: Any])
        XCTAssertEqual(workingStatus["state"] as? String, "TASK_STATE_WORKING")

        let initProgressJSON = try decodeSSEFrameJSON(dataPayloads1[1])
        XCTAssertEqual(initProgressJSON["id"] as? Int, 42)
        let initResult = try XCTUnwrap(initProgressJSON["result"] as? [String: Any])
        let initStatus = try XCTUnwrap((initResult["statusUpdate"] as? [String: Any])?["status"] as? [String: Any])
        XCTAssertEqual(initStatus["state"] as? String, "TASK_STATE_WORKING")

        let artifactJSON = try decodeSSEFrameJSON(dataPayloads1[2])
        XCTAssertEqual(artifactJSON["id"] as? Int, 42)
        let artifactResult = try XCTUnwrap(artifactJSON["result"] as? [String: Any])
        let artifactUpdate = try XCTUnwrap(artifactResult["artifactUpdate"] as? [String: Any])
        let artifact = try XCTUnwrap(artifactUpdate["artifact"] as? [String: Any])
        let parts = try XCTUnwrap(artifact["parts"] as? [[String: Any]])
        XCTAssertEqual(parts.first?["text"] as? String, "Answer [p.4].")
        XCTAssertEqual(parts.first?["mediaType"] as? String, "text/markdown")

        let completedJSON = try decodeSSEFrameJSON(dataPayloads1[3])
        XCTAssertEqual(completedJSON["id"] as? Int, 42)
        let completedResult = try XCTUnwrap(completedJSON["result"] as? [String: Any])
        let completedStatus = try XCTUnwrap((completedResult["statusUpdate"] as? [String: Any])?["status"] as? [String: Any])
        XCTAssertEqual(completedStatus["state"] as? String, "TASK_STATE_COMPLETED")
        XCTAssertEqual(events1.last?.kind, .done)

        // Turn 2: mapped conversation -> passes --conversation=agy-conv-101
        let collector2 = StreamEventCollector()
        _ = await adapter.startStream(
            params: A2AStreamStartParams(
                streamId: "stream-2",
                agentId: RubricConstants.localAgentId,
                body: makeSendStreamingBody(id: 43, contextId: "doc-ctx-1", taskId: "task-2", text: "More?"),
                headers: nil
            ),
            emit: { event in await collector2.append(event) }
        )
        _ = await collector2.waitForTerminal(expectedCountAtLeast: 4)

        let args2 = await executor.recordedArguments(at: 1)
        XCTAssertTrue(args2.contains("--conversation=agy-conv-101"))
    }

    func testStaleConversationRecoveryClearsAndRetriesOnceWithoutConversation() async throws {
        let executor = MockAgyExecutor(handlers: [
            { _ in
                let staleError = #"{"event":"result","result":{"conversation_id":"00000000-0000-0000-0000-000000000000","status":"ERROR","response":"","error":"conversation \"stale-conv-99\" not found"}}"# + "\n"
                return [.stdout(Data(staleError.utf8)), .terminated(1)]
            },
            { _ in
                let recovered = [
                    #"{"event":"init","conversation_id":"fresh-conv-202"}"#,
                    #"{"event":"step_update","step_update":{"conversation_id":"fresh-conv-202","step_index":1,"state":"ACTIVE","step_type":"agent_response","text_delta":"Recovered!"}}"#,
                    #"{"event":"result","result":{"conversation_id":"fresh-conv-202","status":"SUCCESS","response":"Recovered!"}}"#
                ].joined(separator: "\n") + "\n"
                return [.stdout(Data(recovered.utf8)), .terminated(0)]
            }
        ])

        let recorder = BindingRecorder()
        let adapter = A2ALocalAgyAdapter(
            executor: executor,
            onConversationBound: { ctx, conv in
                await recorder.recordBound(contextId: ctx, conversationId: conv)
            },
            onConversationCleared: { ctx in
                await recorder.recordCleared(contextId: ctx)
            }
        )
        await adapter.setActiveDocumentContext(documentId: "doc-stale", agyConversationId: "stale-conv-99")

        let collector = StreamEventCollector()
        _ = await adapter.startStream(
            params: A2AStreamStartParams(
                streamId: "stream-stale",
                agentId: RubricConstants.localAgentId,
                body: makeSendStreamingBody(id: 99, contextId: "doc-stale", taskId: "task-stale", text: "Retry test"),
                headers: nil
            ),
            emit: { event in await collector.append(event) }
        )

        let events = await collector.waitForTerminal(expectedCountAtLeast: 4)
        let callCount = await executor.invocationCount()
        XCTAssertEqual(callCount, 2)

        let firstArgs = await executor.recordedArguments(at: 0)
        let secondArgs = await executor.recordedArguments(at: 1)
        XCTAssertTrue(firstArgs.contains("--conversation=stale-conv-99"))
        XCTAssertFalse(secondArgs.contains(where: { $0.hasPrefix("--conversation=") }))

        let cleared = await recorder.clearedContexts()
        XCTAssertEqual(cleared, ["doc-stale"])

        let mapped = await adapter.mappedConversationId(for: "doc-stale")
        XCTAssertEqual(mapped, "fresh-conv-202")
        XCTAssertEqual(events.last?.kind, .done)
    }

    func testCancelTaskReturnsTaskStateCanceledAndTerminatesStream() async throws {
        let executor = MockAgyExecutor(handlers: [
            { session in
                // Hang until cancelled
                await session.waitUntilCancelled()
                return [.terminated(130)]
            }
        ])

        let adapter = A2ALocalAgyAdapter(executor: executor)
        let collector = StreamEventCollector()
        let started = await adapter.startStream(
            params: A2AStreamStartParams(
                streamId: "stream-cancel",
                agentId: RubricConstants.localAgentId,
                body: makeSendStreamingBody(id: 77, contextId: "doc-c", taskId: "task-cancel-1", text: "Long prompt"),
                headers: nil
            ),
            emit: { event in await collector.append(event) }
        )
        XCTAssertTrue(started.started)

        // Wait until WORKING frame is emitted so the run is registered and active.
        await collector.waitForFirstEvent()

        let cancelBody = #"{"jsonrpc":"2.0","id":"cancel-req-1","method":"CancelTask","params":{"id":"task-cancel-1"}}"#
        let cancelResp = await adapter.handleFetch(
            params: A2AFetchParams(
                agentId: RubricConstants.localAgentId,
                path: "/",
                method: "POST",
                headers: ["Content-Type": "application/json"],
                body: cancelBody
            )
        )

        XCTAssertEqual(cancelResp.status, 200)
        let respJSON = try decodeJSONObject(cancelResp.body)
        XCTAssertEqual(respJSON["id"] as? String, "cancel-req-1")
        let resultObj = try XCTUnwrap(respJSON["result"] as? [String: Any])
        XCTAssertEqual(resultObj["id"] as? String, "task-cancel-1")
        let statusObj = try XCTUnwrap(resultObj["status"] as? [String: Any])
        XCTAssertEqual(statusObj["state"] as? String, "TASK_STATE_CANCELED")

        let streamEvents = await collector.waitForTerminal(expectedCountAtLeast: 2)
        XCTAssertEqual(streamEvents.last?.kind, .done)
        let canceledFrame = try decodeSSEFrameJSON(try XCTUnwrap(streamEvents.dropLast().last?.payload))
        let frameResult = try XCTUnwrap(canceledFrame["result"] as? [String: Any])
        let frameStatus = try XCTUnwrap((frameResult["statusUpdate"] as? [String: Any])?["status"] as? [String: Any])
        XCTAssertEqual(frameStatus["state"] as? String, "TASK_STATE_CANCELED")
    }

    func testActiveDocumentContextInjectedOnFirstTurnAndOmittedOnFollowUp() async throws {
        let executor = MockAgyExecutor(handlers: [
            { _ in
                let ndjson = [
                    #"{"event":"init","conversation_id":"agy-doc-conv-1"}"#,
                    #"{"event":"step_update","step_update":{"conversation_id":"agy-doc-conv-1","step_index":1,"state":"ACTIVE","step_type":"agent_response","text_delta":"Based on [p.1]..."}}"#,
                    #"{"event":"result","result":{"conversation_id":"agy-doc-conv-1","status":"SUCCESS","response":"Based on [p.1]..."}}"#
                ].joined(separator: "\n") + "\n"
                return [.stdout(Data(ndjson.utf8)), .terminated(0)]
            },
            { _ in
                let ndjson = [
                    #"{"event":"init","conversation_id":"agy-doc-conv-1"}"#,
                    #"{"event":"step_update","step_update":{"conversation_id":"agy-doc-conv-1","step_index":1,"state":"ACTIVE","step_type":"agent_response","text_delta":"More details on [p.2]"}}"#,
                    #"{"event":"result","result":{"conversation_id":"agy-doc-conv-1","status":"SUCCESS","response":"More details on [p.2]"}}"#
                ].joined(separator: "\n") + "\n"
                return [.stdout(Data(ndjson.utf8)), .terminated(0)]
            }
        ])

        let adapter = A2ALocalAgyAdapter(executor: executor)
        await adapter.setActiveDocumentContext(documentId: "doc-paper", agyConversationId: nil)
        await adapter.setActiveDocumentSnapshot(
            ActivePDFDocumentContext(
                documentId: "doc-paper",
                title: "Agentic Bug Reproduction",
                filePath: "/tmp/agentic-bug-reproduction.pdf",
                pageCount: 11,
                currentPage: 1,
                outlineSummary: "- Abstract [p.1]\n- 1 Introduction [p.1]\n- 4 Approaches [p.4]"
            )
        )

        let collector1 = StreamEventCollector()
        _ = await adapter.startStream(
            params: A2AStreamStartParams(
                streamId: "stream-doc-1",
                agentId: RubricConstants.localAgentId,
                // Pass empty taskId ("") just like @a2a-js/sdk client does to verify non-empty taskId generation
                body: makeSendStreamingBody(id: 10, contextId: "doc-paper", taskId: "", text: "如何阅读这篇论文"),
                headers: nil
            ),
            emit: { event in await collector1.append(event) }
        )
        let events1 = await collector1.waitForTerminal(expectedCountAtLeast: 4)
        let firstDataFrame = try decodeSSEFrameJSON(try XCTUnwrap(events1.first?.payload))
        let firstStatus = try XCTUnwrap((firstDataFrame["result"] as? [String: Any])?["statusUpdate"] as? [String: Any])
        let generatedTaskId = try XCTUnwrap(firstStatus["taskId"] as? String)
        XCTAssertFalse(generatedTaskId.isEmpty)

        let args1 = await executor.recordedArguments(at: 0)
        XCTAssertTrue(args1.contains("--add-dir=/tmp"))
        let prompt1 = try XCTUnwrap(args1.first(where: { $0.hasPrefix("-p=") }))
        XCTAssertTrue(prompt1.contains("Agentic Bug Reproduction"))
        XCTAssertTrue(prompt1.contains("/tmp/agentic-bug-reproduction.pdf"))
        XCTAssertTrue(prompt1.contains("- 4 Approaches [p.4]"))
        XCTAssertTrue(prompt1.contains("read_file"))

        // Follow-up turn on page 2 should reuse conversation and omit repeating the outline
        await adapter.updateActiveDocumentCurrentPage(2)

        let collector2 = StreamEventCollector()
        _ = await adapter.startStream(
            params: A2AStreamStartParams(
                streamId: "stream-doc-2",
                agentId: RubricConstants.localAgentId,
                body: makeSendStreamingBody(id: 11, contextId: "doc-paper", taskId: "", text: "第2页的实验指标是什么"),
                headers: nil
            ),
            emit: { event in await collector2.append(event) }
        )
        _ = await collector2.waitForTerminal(expectedCountAtLeast: 4)

        let args2 = await executor.recordedArguments(at: 1)
        XCTAssertTrue(args2.contains("--conversation=agy-doc-conv-1"))
        let prompt2 = try XCTUnwrap(args2.first(where: { $0.hasPrefix("-p=") }))
        XCTAssertTrue(prompt2.contains("currently viewing [p.2] of 11"))
        XCTAssertFalse(prompt2.contains("Document Outline"))
    }

    // MARK: - Helpers

    private func makeSendStreamingBody(id: Int, contextId: String, taskId: String, text: String) -> String {
        """
        {
          "jsonrpc": "2.0",
          "id": \(id),
          "method": "SendStreamingMessage",
          "params": {
            "message": {
              "messageId": "msg-\(id)",
              "contextId": "\(contextId)",
              "taskId": "\(taskId)",
              "role": "ROLE_USER",
              "parts": [{ "text": "\(text)", "mediaType": "text/plain" }]
            }
          }
        }
        """
    }

    private func decodeJSONObject(_ jsonString: String) throws -> [String: Any] {
        let data = try XCTUnwrap(jsonString.data(using: .utf8))
        return try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    func testOneShotSendMessageAndErrorStatuses() async throws {
        let executor = MockAgyExecutor(handlers: [
            { _ in
                [
                    .stdout(Data("""
                    {"event":"init","conversation_id":"conv-oneshot-1"}
                    {"event":"step_update","conversation_id":"conv-oneshot-1","step_update":{"step_type":"agent_response","status":"DONE","text_delta":"One-shot summary [p.2]"}}
                    {"event":"result","conversation_id":"conv-oneshot-1","result":{"status":"SUCCESS","response":"One-shot summary [p.2]"}}
                    """.utf8)),
                    .terminated(0)
                ]
            }
        ])
        let adapter = A2ALocalAgyAdapter(executor: executor)

        // 405 Method Not Allowed on unsupported HTTP verb
        let methodNotAllowed = await adapter.handleFetch(
            params: A2AFetchParams(agentId: RubricConstants.localAgentId, path: "/", method: "DELETE", headers: nil, body: nil)
        )
        XCTAssertEqual(methodNotAllowed.status, 405)

        // Malformed JSON-RPC returns -32700
        let malformed = await adapter.handleFetch(
            params: A2AFetchParams(agentId: RubricConstants.localAgentId, path: "/", method: "POST", headers: nil, body: "{broken")
        )
        XCTAssertEqual(malformed.status, 200)
        XCTAssertTrue(malformed.body.contains("-32700"))

        // Unknown method returns -32601
        let unknownMethod = await adapter.handleFetch(
            params: A2AFetchParams(
                agentId: RubricConstants.localAgentId,
                path: "/",
                method: "POST",
                headers: nil,
                body: #"{"jsonrpc":"2.0","id":7,"method":"UnknownMethod","params":{}}"#
            )
        )
        XCTAssertTrue(unknownMethod.body.contains("-32601"))

        // One-shot SendMessage succeeds and binds conversation id
        let sendMessageBody = """
        {
          "jsonrpc": "2.0",
          "id": 9,
          "method": "SendMessage",
          "params": {
            "message": {
              "messageId": "m-oneshot",
              "role": "ROLE_USER",
              "contextId": "ctx-oneshot",
              "parts": [{"text": "Summarize"}]
            }
          }
        }
        """
        let result = await adapter.handleFetch(
            params: A2AFetchParams(agentId: RubricConstants.localAgentId, path: "/", method: "POST", headers: nil, body: sendMessageBody)
        )
        XCTAssertEqual(result.status, 200)
        XCTAssertTrue(result.body.contains("One-shot summary [p.2]"))
        XCTAssertTrue(result.body.contains("TASK_STATE_COMPLETED"))
        let mapped = await adapter.mappedConversationId(for: "ctx-oneshot")
        XCTAssertEqual(mapped, "conv-oneshot-1")
    }

    private func decodeSSEFrameJSON(_ frame: String) throws -> [String: Any] {
        let stripped = frame
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "data: ", with: "")
        return try decodeJSONObject(stripped)
    }
}

// MARK: - Concurrency-Safe Test Doubles

private final class MockAgyProcessSession: AgyProcessSession, @unchecked Sendable {
    let stream: AsyncStream<AgyProcessOutput>
    private let continuation: AsyncStream<AgyProcessOutput>.Continuation
    private let lock = NSLock()
    private var cancelled = false
    private var cancelWaiter: CheckedContinuation<Void, Never>?

    init() {
        let (stream, continuation) = AsyncStream.makeStream(of: AgyProcessOutput.self)
        self.stream = stream
        self.continuation = continuation
    }

    func emit(_ outputs: [AgyProcessOutput]) {
        for output in outputs {
            continuation.yield(output)
        }
        continuation.finish()
    }

    func cancel() async {
        let waiter: CheckedContinuation<Void, Never>? = lock.withLock {
            cancelled = true
            let w = cancelWaiter
            cancelWaiter = nil
            return w
        }
        waiter?.resume()
    }

    func waitUntilCancelled() async {
        let already = lock.withLock { cancelled }
        if already { return }
        await withCheckedContinuation { cont in
            let shouldResume = lock.withLock { () -> Bool in
                if cancelled { return true }
                cancelWaiter = cont
                return false
            }
            if shouldResume {
                cont.resume()
            }
        }
    }
}

private actor MockAgyExecutor: AgyProcessExecuting {
    typealias Handler = @Sendable (MockAgyProcessSession) async -> [AgyProcessOutput]

    private let handlers: [Handler]
    private var recorded: [[String]] = []

    init(handlers: [Handler]) {
        self.handlers = handlers
    }

    nonisolated func start(arguments: [String], config: LocalAgyConfig) throws -> any AgyProcessSession {
        let session = MockAgyProcessSession()
        Task {
            await self.runSession(session, arguments: arguments)
        }
        return session
    }

    private func runSession(_ session: MockAgyProcessSession, arguments: [String]) async {
        let index = recorded.count
        recorded.append(arguments)
        if index < handlers.count {
            let outputs = await handlers[index](session)
            session.emit(outputs)
        } else {
            session.emit([.terminated(0)])
        }
    }

    func invocationCount() -> Int {
        recorded.count
    }

    func recordedArguments(at index: Int) -> [String] {
        guard index < recorded.count else { return [] }
        return recorded[index]
    }
}

private actor BindingRecorder {
    private var bounds: [(String, String)] = []
    private var cleared: [String] = []

    func recordBound(contextId: String, conversationId: String) {
        bounds.append((contextId, conversationId))
    }

    func recordCleared(contextId: String) {
        cleared.append(contextId)
    }

    func boundPairs() -> [(String, String)] { bounds }
    func clearedContexts() -> [String] { cleared }
}

private actor StreamEventCollector {
    private var events: [A2AStreamEventPayload] = []
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func append(_ event: A2AStreamEventPayload) {
        events.append(event)
        let currentWaiters = waiters
        waiters.removeAll()
        for waiter in currentWaiters {
            waiter.resume()
        }
    }

    func waitForFirstEvent() async {
        while events.isEmpty {
            await withCheckedContinuation { cont in
                waiters.append(cont)
            }
        }
    }

    func waitForTerminal(expectedCountAtLeast minCount: Int) async -> [A2AStreamEventPayload] {
        while true {
            if let last = events.last,
               (last.kind == .done || last.kind == .error),
               events.count >= minCount {
                return events
            }
            if let last = events.last, last.kind == .error {
                return events
            }
            await withCheckedContinuation { cont in
                waiters.append(cont)
            }
        }
    }
}
