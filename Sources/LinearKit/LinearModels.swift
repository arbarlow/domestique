import Foundation

// MARK: - People and teams

public struct LinearUser: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var name: String
    public var displayName: String
    public var email: String?
    public var avatarURL: String?

    public init(id: String, name: String, displayName: String? = nil, email: String? = nil, avatarURL: String? = nil) {
        self.id = id
        self.name = name
        self.displayName = displayName ?? name
        self.email = email
        self.avatarURL = avatarURL
    }

    /// "AB" for "Alex Barlow", for avatars without a picture.
    public var initials: String {
        let words = name.split(separator: " ").prefix(2)
        return words.compactMap(\.first).map { String($0).uppercased() }.joined()
    }
}

/// The Linear workspace ("organization" in their API) an account belongs to.
public struct LinearOrganization: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var name: String
    public var urlKey: String

    public init(id: String, name: String, urlKey: String) {
        self.id = id
        self.name = name
        self.urlKey = urlKey
    }
}

/// Who is signed in, and where.
public struct LinearAccount: Codable, Sendable, Hashable {
    public var user: LinearUser
    public var organization: LinearOrganization

    public init(user: LinearUser, organization: LinearOrganization) {
        self.user = user
        self.organization = organization
    }
}

/// One column of a team's workflow ("Todo", "In Progress", "In Review", …).
public struct LinearWorkflowState: Codable, Sendable, Hashable, Identifiable {
    /// Linear's fixed categories. Every team names its own states, but each belongs to one of these.
    public enum Kind: String, Codable, Sendable, CaseIterable {
        case triage, backlog, unstarted, started, completed, canceled

        /// Left-to-right order on a board.
        public var order: Int {
            switch self {
            case .triage: 0
            case .backlog: 1
            case .unstarted: 2
            case .started: 3
            case .completed: 4
            case .canceled: 5
            }
        }

        /// Work that still needs doing.
        public var isOpen: Bool { self != .completed && self != .canceled }
    }

    public var id: String
    public var name: String
    public var kind: Kind
    /// "#RRGGBB".
    public var colorHex: String
    /// Order within its kind.
    public var position: Double

    public init(id: String, name: String, kind: Kind, colorHex: String = "#95A2B3", position: Double = 0) {
        self.id = id
        self.name = name
        self.kind = kind
        self.colorHex = colorHex
        self.position = position
    }
}

public struct LinearTeam: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    /// The prefix of its issue identifiers, e.g. "ENG".
    public var key: String
    public var name: String
    /// Sorted the way a board shows them.
    public var states: [LinearWorkflowState]

    public init(id: String, key: String, name: String, states: [LinearWorkflowState]) {
        self.id = id
        self.key = key
        self.name = name
        self.states = states.sorted { ($0.kind.order, $0.position) < ($1.kind.order, $1.position) }
    }

    /// The state work moves to when someone starts on it: the first "started" one.
    public var startedState: LinearWorkflowState? { states.first { $0.kind == .started } }

    /// How far through the team's "started" states this one is (0…1), for the half-filled state icon.
    public func progress(of state: LinearWorkflowState) -> Double {
        switch state.kind {
        case .triage, .backlog, .unstarted: return 0
        case .completed, .canceled: return 1
        case .started:
            let started = states.filter { $0.kind == .started }
            guard let i = started.firstIndex(where: { $0.id == state.id }) else { return 0.5 }
            return Double(i + 1) / Double(started.count + 1)
        }
    }
}

// MARK: - Issues

public struct LinearLabel: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var name: String
    public var colorHex: String

    public init(id: String, name: String, colorHex: String) {
        self.id = id
        self.name = name
        self.colorHex = colorHex
    }
}

/// The little that's known about an issue's parent or sub-issue without loading it in full.
public struct LinearIssueSummary: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var identifier: String
    public var title: String
    public var state: LinearWorkflowState?

    public init(id: String, identifier: String, title: String, state: LinearWorkflowState? = nil) {
        self.id = id
        self.identifier = identifier
        self.title = title
        self.state = state
    }
}

public struct LinearIssue: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    /// "ENG-123".
    public var identifier: String
    public var title: String
    /// Markdown.
    public var description: String?
    public var url: String
    /// The branch name Linear suggests (the account's own format), which its GitHub integration recognises.
    public var branchName: String
    /// 0 none, 1 urgent, 2 high, 3 medium, 4 low.
    public var priority: Int
    public var estimate: Double?
    /// Position within its column (lower is higher up).
    public var sortOrder: Double
    public var state: LinearWorkflowState
    public var assignee: LinearUser?
    public var labels: [LinearLabel]
    public var parent: LinearIssueSummary?
    /// Sub-issues, in Linear's order.
    public var children: [LinearIssueSummary]
    public var projectName: String?
    public var teamID: String
    public var createdAt: Date
    public var updatedAt: Date

    public init(
        id: String, identifier: String, title: String, description: String? = nil, url: String = "",
        branchName: String = "", priority: Int = 0, estimate: Double? = nil, sortOrder: Double = 0,
        state: LinearWorkflowState, assignee: LinearUser? = nil, labels: [LinearLabel] = [],
        parent: LinearIssueSummary? = nil, children: [LinearIssueSummary] = [], projectName: String? = nil,
        teamID: String = "", createdAt: Date = .now, updatedAt: Date = .now
    ) {
        self.id = id
        self.identifier = identifier
        self.title = title
        self.description = description
        self.url = url
        self.branchName = branchName
        self.priority = priority
        self.estimate = estimate
        self.sortOrder = sortOrder
        self.state = state
        self.assignee = assignee
        self.labels = labels
        self.parent = parent
        self.children = children
        self.projectName = projectName
        self.teamID = teamID
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    public var summary: LinearIssueSummary {
        LinearIssueSummary(id: id, identifier: identifier, title: title, state: state)
    }

    public var hasChildren: Bool { !children.isEmpty }

    /// Sub-issues finished (completed or cancelled) out of all of them.
    public var childProgress: (done: Int, total: Int) {
        (children.count { $0.state?.kind.isOpen == false }, children.count)
    }

    public var priorityLabel: String {
        switch priority {
        case 1: "Urgent"
        case 2: "High"
        case 3: "Medium"
        case 4: "Low"
        default: "No priority"
        }
    }
}

// MARK: - Errors

public struct LinearError: Error, LocalizedError, Sendable, Equatable {
    public enum Kind: Sendable, Equatable {
        /// The key or token was refused: connect again.
        case unauthorized
        case rateLimited
        /// Linear answered, but with an error for this request.
        case request
        case network
        /// Sign-in in the browser didn't finish.
        case authorization
    }

    public var kind: Kind
    public var message: String

    public init(_ kind: Kind, _ message: String) {
        self.kind = kind
        self.message = message
    }

    public var errorDescription: String? { message }
}
