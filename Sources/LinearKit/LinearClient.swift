import Foundation

/// How requests are signed: a personal API key, or an OAuth token that is refreshed as it expires.
public enum LinearCredential: Codable, Sendable, Hashable {
    case apiKey(String)
    case oauth(LinearOAuthToken)

    /// The `Authorization` header: OAuth tokens are bearer tokens, API keys go in bare.
    public var authorization: String {
        switch self {
        case .apiKey(let key): key
        case .oauth(let token): "Bearer \(token.accessToken)"
        }
    }

    public var isOAuth: Bool { if case .oauth = self { true } else { false } }
}

/// Linear's GraphQL API over URLSession.
///
/// One client per connection. OAuth tokens last a day, so the client refreshes them itself and hands
/// the new one to `onCredentialChange` to be stored.
public actor LinearClient {
    public typealias Transport = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)

    public static let endpoint = URL(string: "https://api.linear.app/graphql")!

    private var credential: LinearCredential
    private let transport: Transport
    private let onCredentialChange: (@Sendable (LinearCredential) -> Void)?
    private var refreshing: Task<LinearOAuthToken, Error>?

    public init(
        credential: LinearCredential, transport: Transport? = nil,
        onCredentialChange: (@Sendable (LinearCredential) -> Void)? = nil
    ) {
        self.credential = credential
        self.transport = transport ?? Self.urlSessionTransport
        self.onCredentialChange = onCredentialChange
    }

    public static let urlSessionTransport: Transport = { request in
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw LinearError(.network, "Linear sent an unexpected response.")
            }
            return (data, http)
        } catch let error as LinearError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch {
            throw LinearError(.network, "Couldn't reach Linear: \(error.localizedDescription)")
        }
    }

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 30
        config.httpAdditionalHeaders = ["User-Agent": "Domestique"]
        return URLSession(configuration: config)
    }()

    // MARK: - Queries

    public func account() async throws -> LinearAccount {
        let data: ViewerData = try await run(Queries.viewer)
        return LinearAccount(user: data.viewer.model, organization: data.viewer.organization.model)
    }

    /// Every team the account can see, with its workflow states.
    public func teams() async throws -> [LinearTeam] {
        var teams: [LinearTeam] = []
        var cursor: String?
        repeat {
            let data: TeamsData = try await run(Queries.teams, cursor.map { ["after": $0] } ?? [:])
            teams += data.teams.nodes.map(\.model)
            cursor = data.teams.pageInfo.next
        } while cursor != nil
        return teams.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// A team's board: every open issue, plus those finished since `finishedSince`.
    /// `mineOnly` keeps it to issues assigned to the signed-in user.
    public func issues(teamID: String, mineOnly: Bool, finishedSince: Date, limit: Int = 600) async throws -> [LinearIssue] {
        let since = finishedSince.formatted(.iso8601)
        var filter: [String: Any] = [
            "team": ["id": ["eq": teamID]],
            "or": [
                ["state": ["type": ["in": ["triage", "backlog", "unstarted", "started"]]]],
                ["completedAt": ["gt": since]],
            ],
        ]
        if mineOnly { filter["assignee"] = ["isMe": ["eq": true]] }
        var issues: [LinearIssue] = []
        var cursor: String?
        repeat {
            var variables: [String: Any] = ["filter": filter]
            if let cursor { variables["after"] = cursor }
            let data: IssuesData = try await run(Queries.issues, variables)
            issues += data.issues.nodes.map(\.model)
            cursor = data.issues.pageInfo.next
        } while cursor != nil && issues.count < limit
        return issues
    }

    /// One issue by id or identifier ("ENG-123"), with its sub-issues.
    public func issue(_ id: String) async throws -> LinearIssue {
        let data: IssueData = try await run(Queries.issue, ["id": id])
        return data.issue.model
    }

    // MARK: - Mutations

    /// Moves an issue to another workflow state (and, optionally, to a position in that column).
    @discardableResult
    public func move(issueID: String, toState stateID: String, sortOrder: Double? = nil) async throws -> LinearIssue {
        var input: [String: Any] = ["stateId": stateID]
        if let sortOrder { input["sortOrder"] = sortOrder }
        return try await update(issueID: issueID, input: input)
    }

    @discardableResult
    public func assign(issueID: String, to userID: String?) async throws -> LinearIssue {
        try await update(issueID: issueID, input: ["assigneeId": userID.map { $0 as Any } ?? NSNull()])
    }

    /// Start of work: in one call, moves the issue to `stateID` and assigns it to `userID` if nobody has it.
    @discardableResult
    public func start(issueID: String, stateID: String?, assignTo userID: String?) async throws -> LinearIssue {
        var input: [String: Any] = [:]
        if let stateID { input["stateId"] = stateID }
        if let userID { input["assigneeId"] = userID }
        return try await update(issueID: issueID, input: input)
    }

    private func update(issueID: String, input: [String: Any]) async throws -> LinearIssue {
        let data: IssueUpdateData = try await run(Queries.issueUpdate, ["id": issueID, "input": input])
        guard data.issueUpdate.success, let issue = data.issueUpdate.issue else {
            throw LinearError(.request, "Linear didn't apply the change.")
        }
        return issue.model
    }

    // MARK: - Transport

    private func run<T: Decodable>(_ query: String, _ variables: [String: Any] = [:]) async throws -> T {
        let body = try JSONSerialization.data(withJSONObject: ["query": query, "variables": variables])
        let header = try await authorization()
        do {
            return try await send(body, authorization: header)
        } catch let error as LinearError where error.kind == .unauthorized {
            // An access token Linear no longer accepts (revoked or expired early): one refresh, one retry.
            guard case .oauth(let token) = credential, token.refreshToken != nil else { throw error }
            let fresh = try await refreshed(token, force: true)
            return try await send(body, authorization: "Bearer \(fresh.accessToken)")
        }
    }

    private func send<T: Decodable>(_ body: Data, authorization: String) async throws -> T {
        var request = URLRequest(url: Self.endpoint)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(authorization, forHTTPHeaderField: "Authorization")
        let (data, http) = try await transport(request)
        return try Self.decode(data, status: http.statusCode)
    }

    /// Turns a GraphQL response into `T`, or the error it describes.
    static func decode<T: Decodable>(_ data: Data, status: Int) throws -> T {
        let envelope = try? decoder.decode(Envelope<T>.self, from: data)
        if let first = envelope?.errors?.first {
            let code = first.extensions?.code ?? ""
            let message = first.extensions?.userPresentableMessage ?? first.message
            if status == 401 || code == "AUTHENTICATION_ERROR" {
                throw LinearError(.unauthorized, "Linear didn't accept the sign-in. Connect again in Settings → Linear.")
            }
            if status == 429 || code == "RATELIMITED" {
                throw LinearError(.rateLimited, "Linear is rate limiting requests. Try again in a few minutes.")
            }
            throw LinearError(.request, message)
        }
        if status == 401 {
            throw LinearError(.unauthorized, "Linear didn't accept the sign-in. Connect again in Settings → Linear.")
        }
        if status == 429 {
            throw LinearError(.rateLimited, "Linear is rate limiting requests. Try again in a few minutes.")
        }
        guard (200..<300).contains(status) else {
            throw LinearError(.request, "Linear returned an error (HTTP \(status)).")
        }
        if let value = envelope?.data { return value }
        // Decode again for the real reason, so a schema mismatch is diagnosable.
        do {
            _ = try decoder.decode(Envelope<T>.self, from: data)
        } catch {
            throw LinearError(.request, "Couldn't read Linear's answer: \(error.localizedDescription)")
        }
        throw LinearError(.request, "Linear sent an empty answer.")
    }

    // MARK: - Auth

    private func authorization() async throws -> String {
        guard case .oauth(let token) = credential else { return credential.authorization }
        if token.needsRefresh() { return "Bearer \(try await refreshed(token, force: false).accessToken)" }
        return credential.authorization
    }

    /// Refreshes the OAuth token once, however many requests are waiting on it.
    private func refreshed(_ token: LinearOAuthToken, force: Bool) async throws -> LinearOAuthToken {
        if let refreshing { return try await refreshing.value }
        // Another request may have refreshed while this one waited its turn.
        if !force, case .oauth(let current) = credential, !current.needsRefresh() { return current }
        let transport = self.transport
        let task = Task { try await LinearOAuth.refresh(token, transport: transport) }
        refreshing = task
        defer { refreshing = nil }
        let fresh = try await task.value
        credential = .oauth(fresh)
        onCredentialChange?(credential)
        return fresh
    }

    // MARK: - Decoding

    static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .custom { decoder in
            let text = try decoder.singleValueContainer().decode(String.self)
            if let date = try? Date(text, strategy: .iso8601.year().month().day().time(includingFractionalSeconds: true)) {
                return date
            }
            if let date = try? Date(text, strategy: .iso8601) { return date }
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Not a date: \(text)"))
        }
        return d
    }()
}

// MARK: - GraphQL documents

enum Queries {
    static let viewer = """
        query Viewer {
          viewer { id name displayName email avatarUrl organization { id name urlKey } }
        }
        """

    static let teams = """
        query Teams($after: String) {
          teams(first: 50, after: $after) {
            nodes { id key name states(first: 50) { nodes { id name type color position } } }
            pageInfo { hasNextPage endCursor }
          }
        }
        """

    // Sized to stay well inside Linear's 10,000-point limit per query: 50 issues, each with at most
    // 10 labels and 25 sub-issues.
    private static let issueFields = """
        id identifier title description url branchName priority estimate sortOrder createdAt updatedAt
        team { id }
        state { id name type color position }
        assignee { id name displayName avatarUrl }
        labels(first: 10) { nodes { id name color } }
        parent { id identifier title state { id name type color position } }
        children(first: 25) { nodes { id identifier title subIssueSortOrder state { id name type color position } } }
        project { id name }
        """

    static let issues = """
        query Board($filter: IssueFilter, $after: String) {
          issues(first: 50, after: $after, filter: $filter, orderBy: updatedAt) {
            nodes { \(issueFields) }
            pageInfo { hasNextPage endCursor }
          }
        }
        """

    static let issue = """
        query Issue($id: String!) {
          issue(id: $id) { \(issueFields) }
        }
        """

    static let issueUpdate = """
        mutation MoveIssue($id: String!, $input: IssueUpdateInput!) {
          issueUpdate(id: $id, input: $input) { success issue { \(issueFields) } }
        }
        """

    static let all = [viewer, teams, issues, issue, issueUpdate]
}

// MARK: - Wire types

private struct Envelope<T: Decodable>: Decodable {
    struct GraphQLError: Decodable {
        struct Extensions: Decodable {
            var code: String?
            var userPresentableMessage: String?
        }
        var message: String
        var extensions: Extensions?
    }
    var data: T?
    var errors: [GraphQLError]?
}

private struct PageInfo: Decodable {
    var hasNextPage: Bool
    var endCursor: String?
    var next: String? { hasNextPage ? endCursor : nil }
}

private struct Nodes<T: Decodable>: Decodable {
    var nodes: [T]
}

private struct ViewerData: Decodable {
    struct Viewer: Decodable {
        struct Organization: Decodable {
            var id: String
            var name: String
            var urlKey: String
            var model: LinearOrganization { LinearOrganization(id: id, name: name, urlKey: urlKey) }
        }
        var id: String
        var name: String
        var displayName: String
        var email: String?
        var avatarUrl: String?
        var organization: Organization
        var model: LinearUser {
            LinearUser(id: id, name: name, displayName: displayName, email: email, avatarURL: avatarUrl)
        }
    }
    var viewer: Viewer
}

private struct WireState: Decodable {
    var id: String
    var name: String
    var type: String
    var color: String?
    var position: Double?
    var model: LinearWorkflowState {
        // A category Linear adds later is shown with the unstarted ones rather than dropped.
        LinearWorkflowState(
            id: id, name: name, kind: LinearWorkflowState.Kind(rawValue: type) ?? .unstarted,
            colorHex: color ?? "#95A2B3", position: position ?? 0)
    }
}

private struct TeamsData: Decodable {
    struct Team: Decodable {
        var id: String
        var key: String
        var name: String
        var states: Nodes<WireState>
        var model: LinearTeam { LinearTeam(id: id, key: key, name: name, states: states.nodes.map(\.model)) }
    }
    struct Page: Decodable {
        var nodes: [Team]
        var pageInfo: PageInfo
    }
    var teams: Page
}

private struct WireIssue: Decodable {
    struct Ref: Decodable { var id: String }
    struct User: Decodable {
        var id: String
        var name: String
        var displayName: String?
        var avatarUrl: String?
    }
    struct Label: Decodable {
        var id: String
        var name: String
        var color: String?
    }
    struct Related: Decodable {
        var id: String
        var identifier: String
        var title: String
        var subIssueSortOrder: Double?
        var state: WireState?
        var model: LinearIssueSummary {
            LinearIssueSummary(id: id, identifier: identifier, title: title, state: state?.model)
        }
    }
    struct Project: Decodable {
        var id: String
        var name: String
    }

    var id: String
    var identifier: String
    var title: String
    var description: String?
    var url: String
    var branchName: String?
    var priority: Double?
    var estimate: Double?
    var sortOrder: Double?
    var createdAt: Date
    var updatedAt: Date
    var team: Ref?
    var state: WireState
    var assignee: User?
    var labels: Nodes<Label>?
    var parent: Related?
    var children: Nodes<Related>?
    var project: Project?

    var model: LinearIssue {
        let kids = (children?.nodes ?? []).sorted { ($0.subIssueSortOrder ?? 0) < ($1.subIssueSortOrder ?? 0) }
        return LinearIssue(
            id: id, identifier: identifier, title: title,
            description: description.flatMap { $0.isEmpty ? nil : $0 }, url: url, branchName: branchName ?? "",
            priority: Int(priority ?? 0), estimate: estimate, sortOrder: sortOrder ?? 0, state: state.model,
            assignee: assignee.map {
                LinearUser(id: $0.id, name: $0.name, displayName: $0.displayName, avatarURL: $0.avatarUrl)
            },
            labels: (labels?.nodes ?? []).map { LinearLabel(id: $0.id, name: $0.name, colorHex: $0.color ?? "#95A2B3") },
            parent: parent?.model, children: kids.map(\.model), projectName: project?.name,
            teamID: team?.id ?? "", createdAt: createdAt, updatedAt: updatedAt)
    }
}

private struct IssuesData: Decodable {
    struct Page: Decodable {
        var nodes: [WireIssue]
        var pageInfo: PageInfo
    }
    var issues: Page
}

private struct IssueData: Decodable {
    var issue: WireIssue
}

private struct IssueUpdateData: Decodable {
    struct Payload: Decodable {
        var success: Bool
        var issue: WireIssue?
    }
    var issueUpdate: Payload
}
