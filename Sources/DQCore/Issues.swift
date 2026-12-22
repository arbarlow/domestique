import Foundation

/// An issue in a tracker (Linear) that a workspace is doing the work for. A workspace can carry
/// several: a larger issue and the sub-issues being done alongside it.
public struct IssueLink: Codable, Sendable, Hashable, Identifiable {
    /// The tracker's own id.
    public var id: String
    /// What people call it, e.g. "ENG-123".
    public var identifier: String
    public var title: String
    public var url: String

    public init(id: String, identifier: String, title: String, url: String) {
        self.id = id
        self.identifier = identifier
        self.title = title
        self.url = url
    }
}

/// App-wide Linear preferences. The sign-in itself (an API key, or an OAuth token) lives in the Keychain.
public struct LinearSettings: Codable, Sendable, Hashable {
    /// Starting a workspace from an issue moves it to the team's first "started" state.
    public var moveOnStart: Bool = true
    /// …and assigns it to you when nobody has it.
    public var assignOnStart: Bool = true
    /// Send the issue to the agent straight away instead of leaving it in the composer to review.
    public var sendBriefOnStart: Bool = false
    /// The repository last used for each Linear team's issues (team id → repository id).
    public var repositoryByTeam: [String: UUID] = [:]

    public init() {}

    // Tolerant decoding: fields added later fall back to their defaults.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = LinearSettings()
        moveOnStart = try c.decodeIfPresent(Bool.self, forKey: .moveOnStart) ?? d.moveOnStart
        assignOnStart = try c.decodeIfPresent(Bool.self, forKey: .assignOnStart) ?? d.assignOnStart
        sendBriefOnStart = try c.decodeIfPresent(Bool.self, forKey: .sendBriefOnStart) ?? d.sendBriefOnStart
        repositoryByTeam = try c.decodeIfPresent([String: UUID].self, forKey: .repositoryByTeam) ?? [:]
    }
}
