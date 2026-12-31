import Foundation

enum RubricConstants {
    static let localAgentId = "local-agy"
    static let virtualA2ABaseURL = "https://rubric-a2a.local"
    static let bridgeHandlerName = "rubricBridge"
    static let localScheme = "rubric-app"
    static let localHost = "localhost"
}

enum QuoteMode: String, Codable, Sendable, Equatable {
    case ask
    case deepTranslate = "deep_translate"
    case explain
}

enum BridgeColorScheme: String, Codable, Sendable, Equatable {
    case light
    case dark
}

struct DocumentMetadata: Codable, Sendable, Equatable {
    let docId: String
    let title: String
    let pageCount: Int
    let currentPage: Int
    let a2aContextId: String?

    init(
        docId: String,
        title: String,
        pageCount: Int,
        currentPage: Int,
        a2aContextId: String? = nil
    ) {
        self.docId = docId
        self.title = title
        self.pageCount = pageCount
        self.currentPage = currentPage
        self.a2aContextId = a2aContextId
    }
}

struct OutlineItem: Codable, Sendable, Equatable, Identifiable {
    let id: UUID
    let title: String
    let page: Int
    let children: [OutlineItem]

    init(id: UUID = UUID(), title: String, page: Int, children: [OutlineItem] = []) {
        self.id = id
        self.title = title
        self.page = page
        self.children = children
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = UUID()
        self.title = try container.decode(String.self, forKey: .title)
        self.page = try container.decode(Int.self, forKey: .page)
        self.children = try container.decode([OutlineItem].self, forKey: .children)
    }

    static func == (lhs: OutlineItem, rhs: OutlineItem) -> Bool {
        lhs.title == rhs.title && lhs.page == rhs.page && lhs.children == rhs.children
    }

    enum CodingKeys: String, CodingKey {
        case title
        case page
        case children
    }
}

// MARK: - JS -> Swift RPC Payloads

enum BridgeMethodName: String, Codable, Sendable {
    case pdfJumpTo = "pdf.jumpTo"
    case pdfGetMetadata = "pdf.getMetadata"
    case pdfGetPageText = "pdf.getPageText"
    case pdfGetOutline = "pdf.getOutline"
    case a2aFetch = "a2a.fetch"
    case a2aStreamStart = "a2a.streamStart"
    case a2aStreamCancel = "a2a.streamCancel"
    case appGetInitialState = "app.getInitialState"
    case appOpenExternalURL = "app.openExternalURL"
}

struct PdfJumpToParams: Codable, Sendable {
    let page: Int
    let rects: [[Double]]?
    let flash: Bool?
}

struct OkResult: Codable, Sendable, Equatable {
    let ok: Bool
}

struct PdfGetPageTextParams: Codable, Sendable {
    let pages: [Int]
}

struct PdfGetPageTextResult: Codable, Sendable, Equatable {
    let texts: [String: String]
}

struct PdfGetOutlineResult: Codable, Sendable, Equatable {
    let items: [OutlineItem]
}

struct A2AFetchParams: Codable, Sendable {
    let agentId: String
    let path: String
    let method: String
    let headers: [String: String]?
    let body: String?
}

struct A2AFetchResult: Codable, Sendable, Equatable {
    let status: Int
    let headers: [String: String]
    let body: String
}

struct A2AStreamStartParams: Codable, Sendable {
    let streamId: String
    let agentId: String
    let body: String
    let headers: [String: String]?
}

struct A2AStreamStartResult: Codable, Sendable, Equatable {
    let started: Bool
}

struct A2AStreamCancelParams: Codable, Sendable {
    let streamId: String
    let taskId: String?
}

struct A2AStreamCancelResult: Codable, Sendable, Equatable {
    let cancelled: Bool
}

struct AppInitialStateResult: Codable, Sendable, Equatable {
    let colorScheme: BridgeColorScheme
    let accentHex: String
    let activeAgentId: String
    let docMeta: DocumentMetadata?

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(colorScheme, forKey: .colorScheme)
        try container.encode(accentHex, forKey: .accentHex)
        try container.encode(activeAgentId, forKey: .activeAgentId)
        try container.encode(docMeta, forKey: .docMeta)
    }

    private enum CodingKeys: String, CodingKey {
        case colorScheme
        case accentHex
        case activeAgentId
        case docMeta
    }
}

struct AppOpenExternalURLParams: Codable, Sendable {
    let url: String
}

// MARK: - Swift -> JS Push Events

struct ThemeChangedPayload: Codable, Sendable, Equatable {
    let colorScheme: BridgeColorScheme
    let accentHex: String
}

struct AttachQuotePayload: Codable, Sendable, Equatable {
    let text: String
    let page: Int
    let rects: [[Double]]
    let mode: QuoteMode
}

enum A2AStreamEventKind: String, Codable, Sendable {
    case data
    case done
    case error
}

struct A2AStreamEventPayload: Codable, Sendable, Equatable {
    let streamId: String
    let kind: A2AStreamEventKind
    let payload: String?
    let message: String?
}

enum BridgePushEvent: Sendable, Equatable {
    case themeChanged(ThemeChangedPayload)
    case documentChanged(DocumentMetadata?)
    case contextAttachQuote(AttachQuotePayload)
    case a2aStreamEvent(A2AStreamEventPayload)

    var eventName: String {
        switch self {
        case .themeChanged: return "theme.changed"
        case .documentChanged: return "document.changed"
        case .contextAttachQuote: return "context.attachQuote"
        case .a2aStreamEvent: return "a2a.streamEvent"
        }
    }

    func encodeJSONString() throws -> String {
        let encoder = JSONEncoder()
        let envelopeData: Data
        switch self {
        case .themeChanged(let payload):
            envelopeData = try encoder.encode(BridgeEventEnvelope(event: eventName, payload: payload))
        case .documentChanged(let payload):
            envelopeData = try encoder.encode(BridgeNullableEventEnvelope(event: eventName, payload: payload))
        case .contextAttachQuote(let payload):
            envelopeData = try encoder.encode(BridgeEventEnvelope(event: eventName, payload: payload))
        case .a2aStreamEvent(let payload):
            envelopeData = try encoder.encode(BridgeEventEnvelope(event: eventName, payload: payload))
        }
        guard let string = String(data: envelopeData, encoding: .utf8) else {
            throw CocoaError(.fileWriteInapplicableStringEncoding)
        }
        return string
    }
}

private struct BridgeEventEnvelope<Payload: Encodable & Sendable>: Encodable, Sendable {
    let event: String
    let payload: Payload
}

private struct BridgeNullableEventEnvelope<Payload: Encodable & Sendable>: Encodable, Sendable {
    let event: String
    let payload: Payload?

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(event, forKey: .event)
        try container.encode(payload, forKey: .payload)
    }

    private enum CodingKeys: String, CodingKey {
        case event
        case payload
    }
}

// MARK: - A2A v1.0 & PDF Context Wire Contracts

struct PdfContextDataPart: Codable, Sendable, Equatable {
    let type: String
    let docId: String
    let title: String
    let page: Int
    let rects: [[Double]]
    let text: String
    let mode: QuoteMode

    init(
        docId: String,
        title: String,
        page: Int,
        rects: [[Double]],
        text: String,
        mode: QuoteMode
    ) {
        self.type = "pdf_context"
        self.docId = docId
        self.title = title
        self.page = page
        self.rects = rects
        self.text = text
        self.mode = mode
    }
}

enum JSONValue: Codable, Sendable, Equatable {
    case string(String)
    case number(Double)
    case bool(Bool)
    case object([String: JSONValue])
    case array([JSONValue])
    case null

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let boolVal = try? container.decode(Bool.self) {
            self = .bool(boolVal)
        } else if let intVal = try? container.decode(Int.self) {
            self = .number(Double(intVal))
        } else if let doubleVal = try? container.decode(Double.self) {
            self = .number(doubleVal)
        } else if let stringVal = try? container.decode(String.self) {
            self = .string(stringVal)
        } else if let arrayVal = try? container.decode([JSONValue].self) {
            self = .array(arrayVal)
        } else if let dictVal = try? container.decode([String: JSONValue].self) {
            self = .object(dictVal)
        } else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Unsupported JSON value"
            )
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .string(let s): try container.encode(s)
        case .number(let n):
            if n.rounded(.towardZero) == n, n >= Double(Int.min), n <= Double(Int.max) {
                try container.encode(Int(n))
            } else {
                try container.encode(n)
            }
        case .bool(let b): try container.encode(b)
        case .object(let dict): try container.encode(dict)
        case .array(let arr): try container.encode(arr)
        case .null: try container.encodeNil()
        }
    }

    var stringValue: String? {
        if case .string(let s) = self { return s }
        return nil
    }

    var objectValue: [String: JSONValue]? {
        if case .object(let obj) = self { return obj }
        return nil
    }
}

struct JSONRPCRequestEnvelope: Codable, Sendable {
    let jsonrpc: String?
    let id: JSONValue?
    let method: String
    let params: [String: JSONValue]?
}
