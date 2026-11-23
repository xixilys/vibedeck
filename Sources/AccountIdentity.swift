import Foundation

/// Provider-issued, non-secret account metadata. Credentials and email addresses never belong here.
public struct AccountIdentity: Codable, Hashable, @unchecked Sendable {
    fileprivate final class Storage: @unchecked Sendable {
        let provider: String
        let accountID: String
        let workspaceID: String?
        let displayLabel: String?
        let key: String

        init(provider: String, accountID: String, workspaceID: String?, displayLabel: String?) {
            self.provider = provider
            self.accountID = accountID
            self.workspaceID = workspaceID
            self.displayLabel = displayLabel
            self.key = provider + "\u{1f}" + accountID + "\u{1f}" + (workspaceID ?? "")
        }
    }

    private struct CacheKey: Hashable {
        let provider: String
        let accountID: String
        let workspaceID: String?
        let displayLabel: String?
    }

    private static let internLock = NSLock()
    private static var rawIntern: [CacheKey: Storage] = [:]
    private static var canonicalIntern: [CacheKey: Storage] = [:]

    private let storage: Storage

    public var provider: String { storage.provider }
    public var accountID: String { storage.accountID }
    public var workspaceID: String? { storage.workspaceID }
    public var displayLabel: String? { storage.displayLabel }

    public init?(provider: String, accountID: String, workspaceID: String? = nil, displayLabel: String? = nil) {
        let rawLookup = CacheKey(provider: provider, accountID: accountID, workspaceID: workspaceID, displayLabel: displayLabel)
        Self.internLock.lock()
        if let hit = Self.rawIntern[rawLookup] {
            Self.internLock.unlock()
            self.storage = hit
            return
        }
        Self.internLock.unlock()

        func identifier(_ raw: String) -> String? {
            let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty, !value.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else { return nil }
            return UUID(uuidString: value)?.uuidString.lowercased() ?? value
        }
        guard let subject = identifier(accountID), let rawProvider = identifier(provider) else { return nil }
        // A device can reach the same ChatGPT account through a gateway instead of api.openai.com; its logs then
        // name the gateway (e.g. "magpie", "openai-routed"). Those are labels for the same upstream account, so they
        // collapse onto "openai" — the account id still separates two genuinely different logins.
        let normProvider: String
        switch rawProvider.lowercased() {
        case "codex", "openai", "openai-routed", "magpie": normProvider = "openai"
        case "claude", "anthropic": normProvider = "anthropic"
        default: normProvider = rawProvider.lowercased()
        }
        let normWorkspace = workspaceID.flatMap(identifier)
        let normLabel = displayLabel?.trimmingCharacters(in: .whitespacesAndNewlines)
        let canonLookup = CacheKey(provider: normProvider, accountID: subject, workspaceID: normWorkspace, displayLabel: normLabel)

        Self.internLock.lock()
        if let hit = Self.canonicalIntern[canonLookup] {
            if Self.rawIntern.count < 4096 { Self.rawIntern[rawLookup] = hit }
            Self.internLock.unlock()
            self.storage = hit
            return
        }
        let created = Storage(provider: normProvider, accountID: subject, workspaceID: normWorkspace, displayLabel: normLabel)
        if Self.canonicalIntern.count < 4096 { Self.canonicalIntern[canonLookup] = created }
        if Self.rawIntern.count < 4096 { Self.rawIntern[rawLookup] = created }
        Self.internLock.unlock()
        self.storage = created
    }

    public var key: String { storage.key }
    public static func == (lhs: Self, rhs: Self) -> Bool { lhs.storage === rhs.storage || lhs.storage.key == rhs.storage.key }
    public func hash(into hasher: inout Hasher) { hasher.combine(storage.key) }

    private enum CodingKeys: String, CodingKey { case provider, accountID, workspaceID, displayLabel }
    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        guard let identity = Self(provider: try fields.decode(String.self, forKey: .provider),
                                  accountID: try fields.decode(String.self, forKey: .accountID),
                                  workspaceID: try fields.decodeIfPresent(String.self, forKey: .workspaceID),
                                  displayLabel: try fields.decodeIfPresent(String.self, forKey: .displayLabel)) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Invalid account identity"))
        }
        self = identity
    }
    public func encode(to encoder: Encoder) throws {
        var fields = encoder.container(keyedBy: CodingKeys.self)
        try fields.encode(provider, forKey: .provider)
        try fields.encode(accountID, forKey: .accountID)
        try fields.encodeIfPresent(workspaceID, forKey: .workspaceID)
        try fields.encodeIfPresent(displayLabel, forKey: .displayLabel)
    }
}

/// A completed Codex turn's own first-token metric, separate from usage records and HTTP first-byte timing.
public struct TurnLatencySample: Codable, Equatable, Identifiable {
    public var turnID: String
    public var source: String
    public var timestamp: TimeInterval
    public var startedAt: TimeInterval?
    public var milliseconds: Double
    public var model: String?
    public var account: AccountIdentity?
    public var failed: Bool

    public init(turnID: String, source: String, timestamp: TimeInterval, milliseconds: Double,
                startedAt: TimeInterval? = nil, model: String? = nil, account: AccountIdentity? = nil, failed: Bool = false) {
        self.turnID = turnID; self.source = source; self.timestamp = timestamp; self.milliseconds = milliseconds
        self.startedAt = startedAt; self.model = model; self.account = account; self.failed = failed
    }

    public var id: String { source + "\u{0}" + turnID }
    /// Codex records a true first-token time; Claude / opencode samples are first-response approximations.
    public var isNativeFirstToken: Bool { UsageHistory.cli(of: source) == "Codex" }
    public var isSuccessfulSample: Bool {
        !failed && !turnID.isEmpty && timestamp.isFinite && timestamp > 0 && milliseconds.isFinite && milliseconds >= 0
    }
}
