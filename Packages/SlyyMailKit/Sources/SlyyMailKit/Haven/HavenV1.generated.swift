// Generated from contracts/haven/v1/haven.schema.json (sha256 6ea61ad92753756294832ded6f19a3da9aab67821ad609c8bf8ba8c36baa6708) by mySlyy/.github
// scripts/gen_contracts.py v2. Do not edit: change the hub schema and regenerate.

import Foundation

/// Types and names of haven.v1.
public enum HavenV1 {}

extension HavenV1 {
    /// Method names (`x-methods`).
    public enum Method {
        public static let havenInitialize = "haven/initialize"
        public static let modelsList = "models/list"
        public static let grantsRequest = "grants/request"
        public static let grantsList = "grants/list"
        public static let grantsDecide = "grants/decide"
        public static let grantsRevoke = "grants/revoke"
        public static let configGet = "config/get"
        public static let configSet = "config/set"
        public static let chatStream = "chat/stream"
        public static let chatCancel = "chat/cancel"
        public static let linkPair = "link/pair"
        public static let linkStatus = "link/status"
        public static let linkUnpair = "link/unpair"
        public static let agentOpen = "agent/open"
        public static let agentSend = "agent/send"
        public static let agentClose = "agent/close"
        public static let assistRun = "assist/run"
        public static let assistCancel = "assist/cancel"
        public static let assistConfirm = "assist/confirm"
    }
    /// Requests the server sends to the client (`x-server-requests`).
    public enum ServerRequest {
        public static let appToolsCall = "app_tools/call"
    }
    /// Notification names (`x-notifications`).
    public enum Notification {
        public static let grantsDecided = "grants/decided"
        public static let chatDelta = "chat/delta"
        public static let agentFrame = "agent/frame"
        public static let agentClosed = "agent/closed"
        public static let linkChanged = "link/changed"
        public static let assistEvent = "assist/event"
    }
    /// Error codes (`x-errors`).
    public enum ErrorCode {
        public static let parseError = -32700
        public static let invalidRequest = -32600
        public static let methodNotFound = -32601
        public static let invalidParams = -32602
        public static let `internal` = -32603
        public static let protocolMismatch = -32001
        public static let notInitialized = -32002
        public static let grantDenied = -32003
        public static let forbidden = -32004
        public static let budgetExceeded = -32005
        public static let providerError = -32006
        public static let slyydUnavailable = -32007
        public static let pairingRejected = -32008
    }
}

extension HavenV1 {
    /// Slyyd maps a class to a concrete model. Unknown values decode to unknown (ADR 0002).
    public enum ModelClass: Codable, Hashable, Sendable {
        case fast
        case smart
        case vision
        case embed
        /// A value this build does not know (newer peer, same major).
        case unknown(String)
        public init(rawValue: String) {
            switch rawValue {
            case "fast": self = .fast
            case "smart": self = .smart
            case "vision": self = .vision
            case "embed": self = .embed
            default: self = .unknown(rawValue)
            }
        }
        public var rawValue: String {
            switch self {
            case .fast: return "fast"
            case .smart: return "smart"
            case .vision: return "vision"
            case .embed: return "embed"
            case .unknown(let s): return s
            }
        }
        public init(from decoder: Decoder) throws {
            self.init(rawValue: try decoder.singleValueContainer().decode(String.self))
        }
        public func encode(to encoder: Encoder) throws {
            var c = encoder.singleValueContainer()
            try c.encode(rawValue)
        }
    }
}

extension HavenV1 {
    public struct AppGrant: Codable, Hashable, Sendable {
        public var classes: [ModelClass]
        public var agent: Bool
        public init(classes: [ModelClass], agent: Bool) {
            self.classes = classes
            self.agent = agent
        }
        enum CodingKeys: String, CodingKey {
            case classes = "classes"
            case agent = "agent"
        }
        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(self.classes, forKey: .classes)
            try c.encode(self.agent, forKey: .agent)
        }
    }
}

extension HavenV1 {
    /// At least one class or agent=true. Duplicates dropped.
    public struct Ask: Codable, Hashable, Sendable {
        public var classes: [ModelClass]?
        public var agent: Bool?
        public init(classes: [ModelClass]? = nil, agent: Bool? = nil) {
            self.classes = classes
            self.agent = agent
        }
        enum CodingKeys: String, CodingKey {
            case classes = "classes"
            case agent = "agent"
        }
        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encodeIfPresent(self.classes, forKey: .classes)
            try c.encodeIfPresent(self.agent, forKey: .agent)
        }
    }
}

extension HavenV1 {
    public struct ChatMessage: Codable, Hashable, Sendable {
        public var role: ChatMessageRole
        public var content: String
        public init(role: ChatMessageRole, content: String) {
            self.role = role
            self.content = content
        }
        enum CodingKeys: String, CodingKey {
            case role = "role"
            case content = "content"
        }
        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(self.role, forKey: .role)
            try c.encode(self.content, forKey: .content)
        }
    }
}

extension HavenV1 {
    public enum ChatMessageRole: Codable, Hashable, Sendable {
        case system
        case user
        case assistant
        /// A value this build does not know (newer peer, same major).
        case unknown(String)
        public init(rawValue: String) {
            switch rawValue {
            case "system": self = .system
            case "user": self = .user
            case "assistant": self = .assistant
            default: self = .unknown(rawValue)
            }
        }
        public var rawValue: String {
            switch self {
            case .system: return "system"
            case .user: return "user"
            case .assistant: return "assistant"
            case .unknown(let s): return s
            }
        }
        public init(from decoder: Decoder) throws {
            self.init(rawValue: try decoder.singleValueContainer().decode(String.self))
        }
        public func encode(to encoder: Encoder) throws {
            var c = encoder.singleValueContainer()
            try c.encode(rawValue)
        }
    }
}

extension HavenV1 {
    public struct Error: Codable, Hashable, Sendable {
        public var code: Int
        public var message: String
        public var data: ErrorData?
        public init(code: Int, message: String, data: ErrorData? = nil) {
            self.code = code
            self.message = message
            self.data = data
        }
        enum CodingKeys: String, CodingKey {
            case code = "code"
            case message = "message"
            case data = "data"
        }
        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(self.code, forKey: .code)
            try c.encode(self.message, forKey: .message)
            try c.encodeIfPresent(self.data, forKey: .data)
        }
    }
}

extension HavenV1 {
    /// Optional error.data. PROTOCOL_MISMATCH -> required; GRANT_DENIED -> hint, retry_after; SLYYD_UNAVAILABLE -> configured.
    public struct ErrorData: Codable, Hashable, Sendable {
        public var required: String?
        public var hint: String?
        /// Unix seconds when a new grants/request is accepted (24 h deny cooldown)
        public var retryAfter: Int?
        public var configured: Bool?
        public init(required: String? = nil, hint: String? = nil, retryAfter: Int? = nil, configured: Bool? = nil) {
            self.required = required
            self.hint = hint
            self.retryAfter = retryAfter
            self.configured = configured
        }
        enum CodingKeys: String, CodingKey {
            case required = "required"
            case hint = "hint"
            case retryAfter = "retry_after"
            case configured = "configured"
        }
        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encodeIfPresent(self.required, forKey: .required)
            try c.encodeIfPresent(self.hint, forKey: .hint)
            try c.encodeIfPresent(self.retryAfter, forKey: .retryAfter)
            try c.encodeIfPresent(self.configured, forKey: .configured)
        }
    }
}

extension HavenV1 {
    public struct InitializeParams: Codable, Hashable, Sendable {
        public var `protocol`: String
        public var app: InitializeParamsApp?
        /// What the app supports (haven.v1.1). app_tools: the app answers app_tools/call.
        public var capabilities: InitializeParamsCapabilities?
        public init(`protocol`: String, app: InitializeParamsApp? = nil, capabilities: InitializeParamsCapabilities? = nil) {
            self.`protocol` = `protocol`
            self.app = app
            self.capabilities = capabilities
        }
        enum CodingKeys: String, CodingKey {
            case `protocol` = "protocol"
            case app = "app"
            case capabilities = "capabilities"
        }
        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(self.`protocol`, forKey: .`protocol`)
            try c.encodeIfPresent(self.app, forKey: .app)
            try c.encodeIfPresent(self.capabilities, forKey: .capabilities)
        }
    }
}

extension HavenV1 {
    public struct InitializeParamsApp: Codable, Hashable, Sendable {
        /// Display only. No control or format (bidi) characters. Identity is the socket peer, never this: the consent sheet shows the verified app key and signature_verified next to it.
        public var name: String?
        public var version: String?
        public init(name: String? = nil, version: String? = nil) {
            self.name = name
            self.version = version
        }
        enum CodingKeys: String, CodingKey {
            case name = "name"
            case version = "version"
        }
        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encodeIfPresent(self.name, forKey: .name)
            try c.encodeIfPresent(self.version, forKey: .version)
        }
    }
}

extension HavenV1 {
    /// What the app supports (haven.v1.1). app_tools: the app answers app_tools/call.
    public struct InitializeParamsCapabilities: Codable, Hashable, Sendable {
        public var appTools: Bool?
        public init(appTools: Bool? = nil) {
            self.appTools = appTools
        }
        enum CodingKeys: String, CodingKey {
            case appTools = "app_tools"
        }
        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encodeIfPresent(self.appTools, forKey: .appTools)
        }
    }
}

extension HavenV1 {
    public struct InitializeResult: Codable, Hashable, Sendable {
        /// Highest version both sides speak, e.g. haven.v1.1
        public var `protocol`: String
        public var server: InitializeResultServer
        public var peer: InitializeResultPeer
        public var capabilities: [String]
        public var grants: AppGrant
        public init(`protocol`: String, server: InitializeResultServer, peer: InitializeResultPeer, capabilities: [String], grants: AppGrant) {
            self.`protocol` = `protocol`
            self.server = server
            self.peer = peer
            self.capabilities = capabilities
            self.grants = grants
        }
        enum CodingKeys: String, CodingKey {
            case `protocol` = "protocol"
            case server = "server"
            case peer = "peer"
            case capabilities = "capabilities"
            case grants = "grants"
        }
        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(self.`protocol`, forKey: .`protocol`)
            try c.encode(self.server, forKey: .server)
            try c.encode(self.peer, forKey: .peer)
            try c.encode(self.capabilities, forKey: .capabilities)
            try c.encode(self.grants, forKey: .grants)
        }
    }
}

extension HavenV1 {
    public struct InitializeResultServer: Codable, Hashable, Sendable {
        public var name: String
        public var version: String
        public init(name: String, version: String) {
            self.name = name
            self.version = version
        }
        enum CodingKeys: String, CodingKey {
            case name = "name"
            case version = "version"
        }
        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(self.name, forKey: .name)
            try c.encode(self.version, forKey: .version)
        }
    }
}

extension HavenV1 {
    public struct InitializeResultPeer: Codable, Hashable, Sendable {
        /// App key Haven derived from the peer
        public var app: String
        public var signatureVerified: Bool
        public init(app: String, signatureVerified: Bool) {
            self.app = app
            self.signatureVerified = signatureVerified
        }
        enum CodingKeys: String, CodingKey {
            case app = "app"
            case signatureVerified = "signature_verified"
        }
        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(self.app, forKey: .app)
            try c.encode(self.signatureVerified, forKey: .signatureVerified)
        }
    }
}

extension HavenV1 {
    public struct ModelsListResult: Codable, Hashable, Sendable {
        public var classes: [ModelsListResultClassesItem]
        public var slyydConfigured: Bool
        public init(classes: [ModelsListResultClassesItem], slyydConfigured: Bool) {
            self.classes = classes
            self.slyydConfigured = slyydConfigured
        }
        enum CodingKeys: String, CodingKey {
            case classes = "classes"
            case slyydConfigured = "slyyd_configured"
        }
        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(self.classes, forKey: .classes)
            try c.encode(self.slyydConfigured, forKey: .slyydConfigured)
        }
    }
}

extension HavenV1 {
    public struct ModelsListResultClassesItem: Codable, Hashable, Sendable {
        public var `class`: ModelClass
        public var granted: Bool
        public init(`class`: ModelClass, granted: Bool) {
            self.`class` = `class`
            self.granted = granted
        }
        enum CodingKeys: String, CodingKey {
            case `class` = "class"
            case granted = "granted"
        }
        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(self.`class`, forKey: .`class`)
            try c.encode(self.granted, forKey: .granted)
        }
    }
}

extension HavenV1 {
    public struct GrantsRequestResult: Codable, Hashable, Sendable {
        public var status: GrantsRequestResultStatus
        /// Only when pending
        public var requestId: String?
        public init(status: GrantsRequestResultStatus, requestId: String? = nil) {
            self.status = status
            self.requestId = requestId
        }
        enum CodingKeys: String, CodingKey {
            case status = "status"
            case requestId = "request_id"
        }
        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(self.status, forKey: .status)
            try c.encodeIfPresent(self.requestId, forKey: .requestId)
        }
    }
}

extension HavenV1 {
    public enum GrantsRequestResultStatus: Codable, Hashable, Sendable {
        case granted
        case pending
        /// A value this build does not know (newer peer, same major).
        case unknown(String)
        public init(rawValue: String) {
            switch rawValue {
            case "granted": self = .granted
            case "pending": self = .pending
            default: self = .unknown(rawValue)
            }
        }
        public var rawValue: String {
            switch self {
            case .granted: return "granted"
            case .pending: return "pending"
            case .unknown(let s): return s
            }
        }
        public init(from decoder: Decoder) throws {
            self.init(rawValue: try decoder.singleValueContainer().decode(String.self))
        }
        public func encode(to encoder: Encoder) throws {
            var c = encoder.singleValueContainer()
            try c.encode(rawValue)
        }
    }
}

extension HavenV1 {
    /// Caller is an app: its own grant
    public struct GrantsListResultApp: Codable, Hashable, Sendable {
        public var app: String
        public var grants: AppGrant
        public init(app: String, grants: AppGrant) {
            self.app = app
            self.grants = grants
        }
        enum CodingKeys: String, CodingKey {
            case app = "app"
            case grants = "grants"
        }
        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(self.app, forKey: .app)
            try c.encode(self.grants, forKey: .grants)
        }
    }
}

extension HavenV1 {
    /// Caller is Haven's own UI: all apps
    public struct GrantsListResultHaven: Codable, Hashable, Sendable {
        public var apps: [GrantsListResultHavenAppsItem]
        public var pending: [GrantsListResultHavenPendingItem]
        public init(apps: [GrantsListResultHavenAppsItem], pending: [GrantsListResultHavenPendingItem]) {
            self.apps = apps
            self.pending = pending
        }
        enum CodingKeys: String, CodingKey {
            case apps = "apps"
            case pending = "pending"
        }
        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(self.apps, forKey: .apps)
            try c.encode(self.pending, forKey: .pending)
        }
    }
}

extension HavenV1 {
    public struct GrantsListResultHavenAppsItem: Codable, Hashable, Sendable {
        public var app: String
        public var name: String
        public var classes: [ModelClass]
        public var agent: Bool
        /// Unix seconds, 0 = never
        public var deniedAt: Int
        public init(app: String, name: String, classes: [ModelClass], agent: Bool, deniedAt: Int) {
            self.app = app
            self.name = name
            self.classes = classes
            self.agent = agent
            self.deniedAt = deniedAt
        }
        enum CodingKeys: String, CodingKey {
            case app = "app"
            case name = "name"
            case classes = "classes"
            case agent = "agent"
            case deniedAt = "denied_at"
        }
        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(self.app, forKey: .app)
            try c.encode(self.name, forKey: .name)
            try c.encode(self.classes, forKey: .classes)
            try c.encode(self.agent, forKey: .agent)
            try c.encode(self.deniedAt, forKey: .deniedAt)
        }
    }
}

extension HavenV1 {
    public struct GrantsListResultHavenPendingItem: Codable, Hashable, Sendable {
        public var requestId: String
        public var app: String
        public var name: String
        public var ask: Ask
        public init(requestId: String, app: String, name: String, ask: Ask) {
            self.requestId = requestId
            self.app = app
            self.name = name
            self.ask = ask
        }
        enum CodingKeys: String, CodingKey {
            case requestId = "request_id"
            case app = "app"
            case name = "name"
            case ask = "ask"
        }
        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(self.requestId, forKey: .requestId)
            try c.encode(self.app, forKey: .app)
            try c.encode(self.name, forKey: .name)
            try c.encode(self.ask, forKey: .ask)
        }
    }
}

extension HavenV1 {
    public struct GrantsDecideParams: Codable, Hashable, Sendable {
        public var requestId: String
        public var allow: Bool
        public init(requestId: String, allow: Bool) {
            self.requestId = requestId
            self.allow = allow
        }
        enum CodingKeys: String, CodingKey {
            case requestId = "request_id"
            case allow = "allow"
        }
        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(self.requestId, forKey: .requestId)
            try c.encode(self.allow, forKey: .allow)
        }
    }
}

extension HavenV1 {
    public struct GrantsRevokeParams: Codable, Hashable, Sendable {
        public var app: String
        public init(app: String) {
            self.app = app
        }
        enum CodingKeys: String, CodingKey {
            case app = "app"
        }
        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(self.app, forKey: .app)
        }
    }
}

extension HavenV1 {
    public struct ConfigGetResult: Codable, Hashable, Sendable {
        /// host:port
        public var slyyd: String?
        public init(slyyd: String? = nil) {
            self.slyyd = slyyd
        }
        enum CodingKeys: String, CodingKey {
            case slyyd = "slyyd"
        }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.slyyd = try c.decode(String?.self, forKey: .slyyd)
        }
        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(self.slyyd, forKey: .slyyd)
        }
    }
}

extension HavenV1 {
    /// Developer override of the DART endpoint. Normal path: link/pair sets it from the pairing code (ADR 0005, P7).
    public struct ConfigSetParams: Codable, Hashable, Sendable {
        /// host:port, or null to clear
        public var slyyd: String?
        public init(slyyd: String? = nil) {
            self.slyyd = slyyd
        }
        enum CodingKeys: String, CodingKey {
            case slyyd = "slyyd"
        }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.slyyd = try c.decode(String?.self, forKey: .slyyd)
        }
        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(self.slyyd, forKey: .slyyd)
        }
    }
}

extension HavenV1 {
    /// No tools: agent runs with tools use assist/run (haven.v1.1, ADR 0008). class defaults to smart.
    public struct ChatStreamParams: Codable, Hashable, Sendable {
        public var `class`: ModelClass?
        public var messages: [ChatMessage]
        public var maxTokens: Int?
        public init(`class`: ModelClass? = nil, messages: [ChatMessage], maxTokens: Int? = nil) {
            self.`class` = `class`
            self.messages = messages
            self.maxTokens = maxTokens
        }
        enum CodingKeys: String, CodingKey {
            case `class` = "class"
            case messages = "messages"
            case maxTokens = "max_tokens"
        }
        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encodeIfPresent(self.`class`, forKey: .`class`)
            try c.encode(self.messages, forKey: .messages)
            try c.encodeIfPresent(self.maxTokens, forKey: .maxTokens)
        }
    }
}

extension HavenV1 {
    public struct ChatStreamResult: Codable, Hashable, Sendable {
        public var streamId: String
        public init(streamId: String) {
            self.streamId = streamId
        }
        enum CodingKeys: String, CodingKey {
            case streamId = "stream_id"
        }
        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(self.streamId, forKey: .streamId)
        }
    }
}

extension HavenV1 {
    public struct ChatCancelParams: Codable, Hashable, Sendable {
        public var streamId: String
        public init(streamId: String) {
            self.streamId = streamId
        }
        enum CodingKeys: String, CodingKey {
            case streamId = "stream_id"
        }
        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(self.streamId, forKey: .streamId)
        }
    }
}

extension HavenV1 {
    public struct GrantsDecidedParams: Codable, Hashable, Sendable {
        public var requestId: String
        public var allowed: Bool
        public init(requestId: String, allowed: Bool) {
            self.requestId = requestId
            self.allowed = allowed
        }
        enum CodingKeys: String, CodingKey {
            case requestId = "request_id"
            case allowed = "allowed"
        }
        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(self.requestId, forKey: .requestId)
            try c.encode(self.allowed, forKey: .allowed)
        }
    }
}

extension HavenV1 {
    /// Zero or more deltas with text, then exactly one with finish. error only with finish=error.
    public struct ChatDeltaParams: Codable, Hashable, Sendable {
        public var streamId: String
        public var text: String?
        public var finish: ChatDeltaParamsFinish?
        public var error: Error?
        public init(streamId: String, text: String? = nil, finish: ChatDeltaParamsFinish? = nil, error: Error? = nil) {
            self.streamId = streamId
            self.text = text
            self.finish = finish
            self.error = error
        }
        enum CodingKeys: String, CodingKey {
            case streamId = "stream_id"
            case text = "text"
            case finish = "finish"
            case error = "error"
        }
        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(self.streamId, forKey: .streamId)
            try c.encodeIfPresent(self.text, forKey: .text)
            try c.encodeIfPresent(self.finish, forKey: .finish)
            try c.encodeIfPresent(self.error, forKey: .error)
        }
    }
}

extension HavenV1 {
    public enum ChatDeltaParamsFinish: Codable, Hashable, Sendable {
        case stop
        case length
        case cancelled
        case error
        /// A value this build does not know (newer peer, same major).
        case unknown(String)
        public init(rawValue: String) {
            switch rawValue {
            case "stop": self = .stop
            case "length": self = .length
            case "cancelled": self = .cancelled
            case "error": self = .error
            default: self = .unknown(rawValue)
            }
        }
        public var rawValue: String {
            switch self {
            case .stop: return "stop"
            case .length: return "length"
            case .cancelled: return "cancelled"
            case .error: return "error"
            case .unknown(let s): return s
            }
        }
        public init(from decoder: Decoder) throws {
            self.init(rawValue: try decoder.singleValueContainer().decode(String.self))
        }
        public func encode(to encoder: Encoder) throws {
            var c = encoder.singleValueContainer()
            try c.encode(rawValue)
        }
    }
}

extension HavenV1 {
    public struct LinkPairParams: Codable, Hashable, Sendable {
        /// QR payload {"slyy":1,"url","token":"ppt1.…","exp","spki","spki_next"} as text, or the ppt1. code alone when url is set
        public var code: String
        /// Only when code is a bare ppt1. token
        public var url: String?
        public init(code: String, url: String? = nil) {
            self.code = code
            self.url = url
        }
        enum CodingKeys: String, CodingKey {
            case code = "code"
            case url = "url"
        }
        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(self.code, forKey: .code)
            try c.encodeIfPresent(self.url, forKey: .url)
        }
    }
}

extension HavenV1 {
    /// Never contains the device token (ground rule 11 as amended by ADR 0005).
    public struct LinkStatus: Codable, Hashable, Sendable {
        /// repair_needed: the DART key matches neither pin (ADR 0005 pin rotation); Haven refuses to connect until paired again
        public var state: LinkStatusState
        /// wss://<dart-host>/v1/racp/ws
        public var url: String?
        public var deviceId: String?
        public var spkiPinned: Bool?
        /// RACP version negotiated, e.g. racp.v1
        public var racp: String?
        public init(state: LinkStatusState, url: String? = nil, deviceId: String? = nil, spkiPinned: Bool? = nil, racp: String? = nil) {
            self.state = state
            self.url = url
            self.deviceId = deviceId
            self.spkiPinned = spkiPinned
            self.racp = racp
        }
        enum CodingKeys: String, CodingKey {
            case state = "state"
            case url = "url"
            case deviceId = "device_id"
            case spkiPinned = "spki_pinned"
            case racp = "racp"
        }
        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(self.state, forKey: .state)
            try c.encodeIfPresent(self.url, forKey: .url)
            try c.encodeIfPresent(self.deviceId, forKey: .deviceId)
            try c.encodeIfPresent(self.spkiPinned, forKey: .spkiPinned)
            try c.encodeIfPresent(self.racp, forKey: .racp)
        }
    }
}

extension HavenV1 {
    /// repair_needed: the DART key matches neither pin (ADR 0005 pin rotation); Haven refuses to connect until paired again
    public enum LinkStatusState: Codable, Hashable, Sendable {
        case unpaired
        case paired
        case connecting
        case connected
        case revoked
        case repairNeeded
        /// A value this build does not know (newer peer, same major).
        case unknown(String)
        public init(rawValue: String) {
            switch rawValue {
            case "unpaired": self = .unpaired
            case "paired": self = .paired
            case "connecting": self = .connecting
            case "connected": self = .connected
            case "revoked": self = .revoked
            case "repair_needed": self = .repairNeeded
            default: self = .unknown(rawValue)
            }
        }
        public var rawValue: String {
            switch self {
            case .unpaired: return "unpaired"
            case .paired: return "paired"
            case .connecting: return "connecting"
            case .connected: return "connected"
            case .revoked: return "revoked"
            case .repairNeeded: return "repair_needed"
            case .unknown(let s): return s
            }
        }
        public init(from decoder: Decoder) throws {
            self.init(rawValue: try decoder.singleValueContainer().decode(String.self))
        }
        public func encode(to encoder: Encoder) throws {
            var c = encoder.singleValueContainer()
            try c.encode(rawValue)
        }
    }
}

extension HavenV1 {
    public struct AgentOpenParams: Codable, Hashable, Sendable {
        public var subprotocol: String
        public init(subprotocol: String) {
            self.subprotocol = subprotocol
        }
        enum CodingKeys: String, CodingKey {
            case subprotocol = "subprotocol"
        }
        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(self.subprotocol, forKey: .subprotocol)
        }
    }
}

extension HavenV1 {
    public struct AgentOpenResult: Codable, Hashable, Sendable {
        public var channelId: String
        public var racp: String
        public init(channelId: String, racp: String) {
            self.channelId = channelId
            self.racp = racp
        }
        enum CodingKeys: String, CodingKey {
            case channelId = "channel_id"
            case racp = "racp"
        }
        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(self.channelId, forKey: .channelId)
            try c.encode(self.racp, forKey: .racp)
        }
    }
}

extension HavenV1 {
    public struct AgentFrame: Codable, Hashable, Sendable {
        public var channelId: String
        /// One RACP JSON-RPC text frame, opaque to Haven (not parsed beyond size). Auth frames are refused: Haven adds its own device credential.
        public var frame: String
        public init(channelId: String, frame: String) {
            self.channelId = channelId
            self.frame = frame
        }
        enum CodingKeys: String, CodingKey {
            case channelId = "channel_id"
            case frame = "frame"
        }
        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(self.channelId, forKey: .channelId)
            try c.encode(self.frame, forKey: .frame)
        }
    }
}

extension HavenV1 {
    public struct AgentCloseParams: Codable, Hashable, Sendable {
        public var channelId: String
        public init(channelId: String) {
            self.channelId = channelId
        }
        enum CodingKeys: String, CodingKey {
            case channelId = "channel_id"
        }
        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(self.channelId, forKey: .channelId)
        }
    }
}

extension HavenV1 {
    public struct AgentClosedParams: Codable, Hashable, Sendable {
        public var channelId: String
        /// WebSocket close code from Slyyd, e.g. 4401 revoked
        public var code: Int
        public var reason: String?
        public init(channelId: String, code: Int, reason: String? = nil) {
            self.channelId = channelId
            self.code = code
            self.reason = reason
        }
        enum CodingKeys: String, CodingKey {
            case channelId = "channel_id"
            case code = "code"
            case reason = "reason"
        }
        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(self.channelId, forKey: .channelId)
            try c.encode(self.code, forKey: .code)
            try c.encodeIfPresent(self.reason, forKey: .reason)
        }
    }
}

extension HavenV1 {
    /// A tool the app answers itself, for one run. Name is <agent>__<tool>; input_schema is JSON Schema. Read-only by contract: app tools never change data.
    public struct AppTool: Codable, Hashable, Sendable {
        public var name: String
        public var description: String
        public var inputSchema: JSONValue
        public init(name: String, description: String, inputSchema: JSONValue) {
            self.name = name
            self.description = description
            self.inputSchema = inputSchema
        }
        enum CodingKeys: String, CodingKey {
            case name = "name"
            case description = "description"
            case inputSchema = "input_schema"
        }
        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(self.name, forKey: .name)
            try c.encode(self.description, forKey: .description)
            try c.encode(self.inputSchema, forKey: .inputSchema)
        }
    }
}

extension HavenV1 {
    /// What the app knows where the user asked. kind is app-defined (Mailr: composing, reading, mailbox).
    public struct AssistContext: Codable, Hashable, Sendable {
        public var kind: String
        public var text: String?
        /// IANA name, e.g. Europe/Berlin
        public var timeZone: String?
        public var now: String?
        public init(kind: String, text: String? = nil, timeZone: String? = nil, now: String? = nil) {
            self.kind = kind
            self.text = text
            self.timeZone = timeZone
            self.now = now
        }
        enum CodingKeys: String, CodingKey {
            case kind = "kind"
            case text = "text"
            case timeZone = "time_zone"
            case now = "now"
        }
        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(self.kind, forKey: .kind)
            try c.encodeIfPresent(self.text, forKey: .text)
            try c.encodeIfPresent(self.timeZone, forKey: .timeZone)
            try c.encodeIfPresent(self.now, forKey: .now)
        }
    }
}

extension HavenV1 {
    public struct AssistRunParams: Codable, Hashable, Sendable {
        /// Pi-Host agent profile, e.g. mailr. Slyyd decides which profiles an app key may run.
        public var agent: String
        public var prompt: String
        public var context: AssistContext?
        public var tools: [AppTool]?
        public init(agent: String, prompt: String, context: AssistContext? = nil, tools: [AppTool]? = nil) {
            self.agent = agent
            self.prompt = prompt
            self.context = context
            self.tools = tools
        }
        enum CodingKeys: String, CodingKey {
            case agent = "agent"
            case prompt = "prompt"
            case context = "context"
            case tools = "tools"
        }
        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(self.agent, forKey: .agent)
            try c.encode(self.prompt, forKey: .prompt)
            try c.encodeIfPresent(self.context, forKey: .context)
            try c.encodeIfPresent(self.tools, forKey: .tools)
        }
    }
}

extension HavenV1 {
    public struct AssistRunResult: Codable, Hashable, Sendable {
        public var runId: String
        public init(runId: String) {
            self.runId = runId
        }
        enum CodingKeys: String, CodingKey {
            case runId = "run_id"
        }
        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(self.runId, forKey: .runId)
        }
    }
}

extension HavenV1 {
    public struct AssistRunRef: Codable, Hashable, Sendable {
        public var runId: String
        public init(runId: String) {
            self.runId = runId
        }
        enum CodingKeys: String, CodingKey {
            case runId = "run_id"
        }
        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(self.runId, forKey: .runId)
        }
    }
}

extension HavenV1 {
    public struct AssistConfirmParams: Codable, Hashable, Sendable {
        public var runId: String
        public var proposalId: String
        public init(runId: String, proposalId: String) {
            self.runId = runId
            self.proposalId = proposalId
        }
        enum CodingKeys: String, CodingKey {
            case runId = "run_id"
            case proposalId = "proposal_id"
        }
        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(self.runId, forKey: .runId)
            try c.encode(self.proposalId, forKey: .proposalId)
        }
    }
}

extension HavenV1 {
    public struct AssistConfirmResult: Codable, Hashable, Sendable {
        /// What the write did, for the user
        public var text: String
        public init(text: String) {
            self.text = text
        }
        enum CodingKeys: String, CodingKey {
            case text = "text"
        }
        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(self.text, forKey: .text)
        }
    }
}

extension HavenV1 {
    /// Never applied by the agent; the app shows it and the user decides. draft: body, subject?, to?, cc?. event: title, start, end?, all_day?, location?, attendees?, video?, notes? (ISO 8601). action: proposal_id, title, detail, tool, arguments; runs only after assist/confirm.
    public struct Proposal: Codable, Hashable, Sendable {
        public var type: ProposalType
        public var body: String?
        public var subject: String?
        public var to: [String]?
        public var cc: [String]?
        public var title: String?
        public var start: String?
        public var end: String?
        public var allDay: Bool?
        public var location: String?
        public var attendees: [String]?
        public var video: Bool?
        public var notes: String?
        public var proposalId: String?
        public var detail: String?
        /// <source>__<tool> on Pi-Host
        public var tool: String?
        public var arguments: JSONValue?
        public init(type: ProposalType, body: String? = nil, subject: String? = nil, to: [String]? = nil, cc: [String]? = nil, title: String? = nil, start: String? = nil, end: String? = nil, allDay: Bool? = nil, location: String? = nil, attendees: [String]? = nil, video: Bool? = nil, notes: String? = nil, proposalId: String? = nil, detail: String? = nil, tool: String? = nil, arguments: JSONValue? = nil) {
            self.type = type
            self.body = body
            self.subject = subject
            self.to = to
            self.cc = cc
            self.title = title
            self.start = start
            self.end = end
            self.allDay = allDay
            self.location = location
            self.attendees = attendees
            self.video = video
            self.notes = notes
            self.proposalId = proposalId
            self.detail = detail
            self.tool = tool
            self.arguments = arguments
        }
        enum CodingKeys: String, CodingKey {
            case type = "type"
            case body = "body"
            case subject = "subject"
            case to = "to"
            case cc = "cc"
            case title = "title"
            case start = "start"
            case end = "end"
            case allDay = "all_day"
            case location = "location"
            case attendees = "attendees"
            case video = "video"
            case notes = "notes"
            case proposalId = "proposal_id"
            case detail = "detail"
            case tool = "tool"
            case arguments = "arguments"
        }
        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(self.type, forKey: .type)
            try c.encodeIfPresent(self.body, forKey: .body)
            try c.encodeIfPresent(self.subject, forKey: .subject)
            try c.encodeIfPresent(self.to, forKey: .to)
            try c.encodeIfPresent(self.cc, forKey: .cc)
            try c.encodeIfPresent(self.title, forKey: .title)
            try c.encodeIfPresent(self.start, forKey: .start)
            try c.encodeIfPresent(self.end, forKey: .end)
            try c.encodeIfPresent(self.allDay, forKey: .allDay)
            try c.encodeIfPresent(self.location, forKey: .location)
            try c.encodeIfPresent(self.attendees, forKey: .attendees)
            try c.encodeIfPresent(self.video, forKey: .video)
            try c.encodeIfPresent(self.notes, forKey: .notes)
            try c.encodeIfPresent(self.proposalId, forKey: .proposalId)
            try c.encodeIfPresent(self.detail, forKey: .detail)
            try c.encodeIfPresent(self.tool, forKey: .tool)
            try c.encodeIfPresent(self.arguments, forKey: .arguments)
        }
    }
}

extension HavenV1 {
    public enum ProposalType: Codable, Hashable, Sendable {
        case draft
        case event
        case action
        /// A value this build does not know (newer peer, same major).
        case unknown(String)
        public init(rawValue: String) {
            switch rawValue {
            case "draft": self = .draft
            case "event": self = .event
            case "action": self = .action
            default: self = .unknown(rawValue)
            }
        }
        public var rawValue: String {
            switch self {
            case .draft: return "draft"
            case .event: return "event"
            case .action: return "action"
            case .unknown(let s): return s
            }
        }
        public init(from decoder: Decoder) throws {
            self.init(rawValue: try decoder.singleValueContainer().decode(String.self))
        }
        public func encode(to encoder: Encoder) throws {
            var c = encoder.singleValueContainer()
            try c.encode(rawValue)
        }
    }
}

extension HavenV1 {
    /// In order per run; may arrive before the assist/run response (buffer by run_id). Unknown kinds are ignored. text: append text. step: what the agent did. source: a cited non-app source. proposal: see Proposal. done / error: end of run.
    public struct AssistEvent: Codable, Hashable, Sendable {
        public var runId: String
        public var kind: AssistEventKind
        public var text: String?
        public var title: String?
        public var uri: String?
        public var proposal: Proposal?
        public var error: Error?
        public init(runId: String, kind: AssistEventKind, text: String? = nil, title: String? = nil, uri: String? = nil, proposal: Proposal? = nil, error: Error? = nil) {
            self.runId = runId
            self.kind = kind
            self.text = text
            self.title = title
            self.uri = uri
            self.proposal = proposal
            self.error = error
        }
        enum CodingKeys: String, CodingKey {
            case runId = "run_id"
            case kind = "kind"
            case text = "text"
            case title = "title"
            case uri = "uri"
            case proposal = "proposal"
            case error = "error"
        }
        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(self.runId, forKey: .runId)
            try c.encode(self.kind, forKey: .kind)
            try c.encodeIfPresent(self.text, forKey: .text)
            try c.encodeIfPresent(self.title, forKey: .title)
            try c.encodeIfPresent(self.uri, forKey: .uri)
            try c.encodeIfPresent(self.proposal, forKey: .proposal)
            try c.encodeIfPresent(self.error, forKey: .error)
        }
    }
}

extension HavenV1 {
    public enum AssistEventKind: Codable, Hashable, Sendable {
        case text
        case step
        case source
        case proposal
        case done
        case error
        /// A value this build does not know (newer peer, same major).
        case unknown(String)
        public init(rawValue: String) {
            switch rawValue {
            case "text": self = .text
            case "step": self = .step
            case "source": self = .source
            case "proposal": self = .proposal
            case "done": self = .done
            case "error": self = .error
            default: self = .unknown(rawValue)
            }
        }
        public var rawValue: String {
            switch self {
            case .text: return "text"
            case .step: return "step"
            case .source: return "source"
            case .proposal: return "proposal"
            case .done: return "done"
            case .error: return "error"
            case .unknown(let s): return s
            }
        }
        public init(from decoder: Decoder) throws {
            self.init(rawValue: try decoder.singleValueContainer().decode(String.self))
        }
        public func encode(to encoder: Encoder) throws {
            var c = encoder.singleValueContainer()
            try c.encode(rawValue)
        }
    }
}

extension HavenV1 {
    public struct AppToolsCallParams: Codable, Hashable, Sendable {
        public var runId: String
        public var name: String
        public var arguments: JSONValue
        public init(runId: String, name: String, arguments: JSONValue) {
            self.runId = runId
            self.name = name
            self.arguments = arguments
        }
        enum CodingKeys: String, CodingKey {
            case runId = "run_id"
            case name = "name"
            case arguments = "arguments"
        }
        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(self.runId, forKey: .runId)
            try c.encode(self.name, forKey: .name)
            try c.encode(self.arguments, forKey: .arguments)
        }
    }
}

extension HavenV1 {
    public struct ToolContent: Codable, Hashable, Sendable {
        public var type: ToolContentType
        public var text: String
        public init(type: ToolContentType, text: String) {
            self.type = type
            self.text = text
        }
        enum CodingKeys: String, CodingKey {
            case type = "type"
            case text = "text"
        }
        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(self.type, forKey: .type)
            try c.encode(self.text, forKey: .text)
        }
    }
}

extension HavenV1 {
    public enum ToolContentType: Codable, Hashable, Sendable {
        case text
        /// A value this build does not know (newer peer, same major).
        case unknown(String)
        public init(rawValue: String) {
            switch rawValue {
            case "text": self = .text
            default: self = .unknown(rawValue)
            }
        }
        public var rawValue: String {
            switch self {
            case .text: return "text"
            case .unknown(let s): return s
            }
        }
        public init(from decoder: Decoder) throws {
            self.init(rawValue: try decoder.singleValueContainer().decode(String.self))
        }
        public func encode(to encoder: Encoder) throws {
            var c = encoder.singleValueContainer()
            try c.encode(rawValue)
        }
    }
}

extension HavenV1 {
    /// A failing tool is a result with is_error=true (the agent sees it), not a JSON-RPC error.
    public struct AppToolsCallResult: Codable, Hashable, Sendable {
        public var content: [ToolContent]
        public var isError: Bool?
        public init(content: [ToolContent], isError: Bool? = nil) {
            self.content = content
            self.isError = isError
        }
        enum CodingKeys: String, CodingKey {
            case content = "content"
            case isError = "is_error"
        }
        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(self.content, forKey: .content)
            try c.encodeIfPresent(self.isError, forKey: .isError)
        }
    }
}
