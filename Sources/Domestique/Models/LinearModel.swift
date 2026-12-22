import AppKit
import DQCore
import Foundation
import LinearKit
import Observation
import Security

/// The Linear connection: who is signed in, the selected team's board, and the actions on it
/// (moving issues, starting workspaces from them).
///
/// App-wide, like the server list: the sign-in lives in this Mac's Keychain and the board is read
/// straight from Linear, so it's the same whichever server a workspace runs on.
@MainActor
@Observable
final class LinearModel {
    enum Connection: Equatable {
        case disconnected
        case connecting
        case connected(LinearAccount)
        /// The saved sign-in no longer works (revoked, expired): the board is kept, but nothing loads.
        case failed(String)
    }

    /// Whose issues the board shows.
    enum Scope: String, CaseIterable, Identifiable {
        case mine, everyone
        var id: String { rawValue }
        var title: String { self == .mine ? "My issues" : "All issues" }
    }

    private(set) var connection: Connection = .disconnected
    private(set) var teams: [LinearTeam] = []
    /// The selected team's open issues, plus those finished in the last two weeks.
    private(set) var issues: [LinearIssue] = []
    private(set) var isLoading = false
    private(set) var loadError: String?
    private(set) var loadedAt: Date?
    /// Waiting for the browser to come back from Linear's consent page.
    private(set) var isSigningIn = false
    /// The issue open in the board's detail panel.
    var selectedIssueID: String?

    var selectedTeamID: String? = UserDefaults.standard.string(forKey: "dq.linear.team") {
        didSet {
            guard selectedTeamID != oldValue else { return }
            UserDefaults.standard.set(selectedTeamID, forKey: "dq.linear.team")
            issues = []
            loadedAt = nil
            selectedIssueID = nil
            Task { await refresh() }
        }
    }

    var scope: Scope = UserDefaults.standard.string(forKey: "dq.linear.scope").flatMap(Scope.init) ?? .mine {
        didSet {
            guard scope != oldValue else { return }
            UserDefaults.standard.set(scope.rawValue, forKey: "dq.linear.scope")
            Task { await refresh() }
        }
    }

    /// Sub-issues sit inside their parent's card rather than as cards of their own.
    var nestSubIssues = UserDefaults.standard.object(forKey: "dq.linear.nest") as? Bool ?? true {
        didSet { UserDefaults.standard.set(nestSubIssues, forKey: "dq.linear.nest") }
    }

    /// `DOMESTIQUE_LINEAR_DEMO=1` shows a made-up board without an account (for design work and snapshots).
    let isDemo = ProcessInfo.processInfo.environment["DOMESTIQUE_LINEAR_DEMO"] == "1"

    @ObservationIgnored private unowned let app: AppModel
    @ObservationIgnored private var client: LinearClient?
    @ObservationIgnored private var credential: LinearCredential?
    @ObservationIgnored private var signInTask: Task<Void, Never>?
    /// Bumped per load, so an answer for a team or scope no longer on screen is dropped.
    @ObservationIgnored private var generation = 0
    /// Moves sent to Linear but not yet confirmed (issue id → state id), kept over a refresh that raced them.
    @ObservationIgnored private var pendingMoves: [String: String] = [:]

    init(app: AppModel) {
        self.app = app
    }

    // MARK: - Lookups

    var isConnected: Bool { if case .connected = connection { true } else { false } }

    var account: LinearAccount? { if case .connected(let account) = connection { account } else { nil } }

    var selectedTeam: LinearTeam? { teams.first { $0.id == selectedTeamID } ?? teams.first }

    var usesOAuth: Bool { credential?.isOAuth ?? false }

    func issue(_ id: String?) -> LinearIssue? {
        guard let id else { return nil }
        return issues.first { $0.id == id }
    }

    func team(of issue: LinearIssue) -> LinearTeam? { teams.first { $0.id == issue.teamID } ?? selectedTeam }

    /// Where Linear lists personal API keys and makes new ones.
    static let apiKeysURL = URL(string: "https://linear.app/settings/account/security")!

    /// A Linear personal API key on the clipboard, if that's what was just copied.
    static func apiKeyOnClipboard() -> String? {
        guard let text = NSPasteboard.general.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines),
            text.wholeMatch(of: /lin_api_[A-Za-z0-9]{16,}/) != nil
        else { return nil }
        return text
    }

    /// "Sign in with Linear" is offered only when the build carries an OAuth application's client ID
    /// (`LinearOAuthClientID` in Info.plist, or the environment). Nobody is asked to make one: without
    /// it, connecting is by API key.
    var clientID: String? { Self.builtInClientID }

    static let builtInClientID: String? = {
        let candidates = [
            ProcessInfo.processInfo.environment["DOMESTIQUE_LINEAR_CLIENT_ID"],
            Bundle.main.object(forInfoDictionaryKey: "LinearOAuthClientID") as? String,
        ]
        return candidates.compactMap { $0?.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty }
    }()

    // MARK: - Launch

    func start() {
        if isDemo {
            connection = .connected(LinearDemo.account)
            teams = [LinearDemo.team]
            issues = LinearDemo.issues
            loadedAt = .now
            return
        }
        guard let saved = LinearKeychain.load() else { return }
        // What was on screen last time, at once; Linear's answer replaces it.
        if let cache = LinearCache.load() {
            connection = .connected(cache.account)
            teams = cache.teams
            if cache.teamID == selectedTeam?.id, cache.scope == scope.rawValue { issues = cache.issues }
        } else {
            connection = .connecting
        }
        Task {
            do {
                try await adopt(saved, save: false)
            } catch {
                connectionFailed(error)
            }
        }
    }

    // MARK: - Connecting

    /// Connects with a personal API key (Linear → Settings → Security & access → Personal API keys).
    func connect(apiKey: String) async throws {
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw LinearError(.authorization, "Paste an API key first.") }
        try await adopt(.apiKey(key), save: true)
    }

    /// "Sign in with Linear": the consent page opens in the browser and comes back to this Mac.
    func signIn() {
        guard !isSigningIn else { return }
        guard let clientID else { return }
        isSigningIn = true
        signInTask = Task {
            defer { isSigningIn = false }
            do {
                let token = try await LinearOAuth.authorize(clientID: clientID) { url in
                    Task { @MainActor in NSWorkspace.shared.open(url) }
                }
                NSApp.activate()
                try await adopt(.oauth(token), save: true)
            } catch is CancellationError {
            } catch {
                app.alert = AppAlert(title: "Couldn't connect to Linear", message: error.localizedDescription)
            }
        }
    }

    func cancelSignIn() {
        signInTask?.cancel()
    }

    func disconnect() {
        signInTask?.cancel()
        if case .oauth(let token) = credential { Task.detached { await LinearOAuth.revoke(token) } }
        LinearKeychain.delete()
        LinearCache.delete()
        client = nil
        credential = nil
        generation += 1
        connection = .disconnected
        teams = []
        issues = []
        loadedAt = nil
        loadError = nil
        selectedIssueID = nil
        app.showingBoard = false
    }

    /// Checks `credential` against Linear, then makes it the connection.
    private func adopt(_ credential: LinearCredential, save: Bool) async throws {
        let wasConnected = isConnected
        if !wasConnected { connection = .connecting }
        let client = makeClient(credential)
        do {
            let account = try await client.account()
            let teams = try await client.teams()
            if save { try LinearKeychain.save(credential) }
            self.client = client
            self.credential = credential
            self.teams = teams
            connection = .connected(account)
            if !teams.contains(where: { $0.id == selectedTeamID }) {
                // Changing the team loads its board.
                selectedTeamID = teams.first?.id
            } else {
                await refresh()
            }
        } catch {
            if !wasConnected { connection = .disconnected }
            throw error
        }
    }

    private func makeClient(_ credential: LinearCredential) -> LinearClient {
        LinearClient(credential: credential, onCredentialChange: { [weak self] renewed in
            // Linear rotates the refresh token with every renewal: the new pair must be kept.
            Task { @MainActor in
                self?.credential = renewed
                try? LinearKeychain.save(renewed)
            }
        })
    }

    /// Another running Domestique may have renewed the token since: use the Keychain's copy if it differs.
    private func adoptKeychainCredentialIfChanged() -> Bool {
        guard let stored = LinearKeychain.load(), stored != credential else { return false }
        credential = stored
        client = makeClient(stored)
        return true
    }

    private func connectionFailed(_ error: Error) {
        if let error = error as? LinearError, error.kind == .unauthorized {
            connection = .failed(error.message)
        } else if !isConnected {
            // Offline at launch with nothing cached: still signed in, just not loaded.
            connection = .failed(error.localizedDescription)
        } else {
            loadError = error.localizedDescription
        }
    }

    /// Tries the saved sign-in again (after `.failed`).
    func reconnect() {
        guard let saved = LinearKeychain.load() else { return disconnect() }
        Task {
            do { try await adopt(saved, save: false) } catch { connectionFailed(error) }
        }
    }

    // MARK: - Loading

    func refreshIfStale() {
        guard !isLoading, loadedAt.map({ Date.now.timeIntervalSince($0) > 45 }) ?? true else { return }
        Task { await refresh() }
    }

    func refresh() async {
        guard !isDemo, let teamID = selectedTeam?.id else { return }
        _ = adoptKeychainCredentialIfChanged()
        guard let client else { return }
        generation += 1
        let generation = generation
        isLoading = true
        defer { if generation == self.generation { isLoading = false } }
        do {
            var loaded = try await load(teamID: teamID, with: client)
            guard generation == self.generation else { return }
            // A move still on its way to Linear wins over what this (older) answer says.
            for i in loaded.indices {
                if let stateID = pendingMoves[loaded[i].id], let state = selectedTeam?.states.first(where: { $0.id == stateID }) {
                    loaded[i].state = state
                }
            }
            issues = loaded
            loadedAt = .now
            loadError = nil
            if let account { LinearCache(account: account, teams: teams, teamID: teamID, scope: scope.rawValue, issues: loaded).save() }
        } catch is CancellationError {
        } catch {
            guard generation == self.generation else { return }
            connectionFailed(error)
        }
    }

    private func load(teamID: String, with client: LinearClient) async throws -> [LinearIssue] {
        let since = Date.now.addingTimeInterval(-14 * 86_400)
        do {
            return try await client.issues(teamID: teamID, mineOnly: scope == .mine, finishedSince: since)
        } catch let error as LinearError where error.kind == .unauthorized {
            // Once more with the Keychain's token, if another instance renewed it meanwhile.
            guard adoptKeychainCredentialIfChanged(), let client = self.client else { throw error }
            return try await client.issues(teamID: teamID, mineOnly: scope == .mine, finishedSince: since)
        }
    }

    // MARK: - Moving issues

    /// Moves an issue to another column: at once on screen, then in Linear (put back if Linear refuses).
    func move(_ issueID: String, to state: LinearWorkflowState) {
        guard let before = issue(issueID), before.state.id != state.id else { return }
        var moved = before
        moved.state = state
        // To the top of its new column.
        moved.sortOrder = (issues.filter { $0.state.id == state.id }.map(\.sortOrder).min() ?? 0) - 1
        apply(moved)
        guard !isDemo, let client else { return }
        pendingMoves[issueID] = state.id
        let sortOrder = moved.sortOrder
        Task {
            do {
                let confirmed = try await client.move(issueID: issueID, toState: state.id, sortOrder: sortOrder)
                pendingMoves[issueID] = nil
                apply(confirmed)
            } catch {
                pendingMoves[issueID] = nil
                apply(before)
                app.alert = AppAlert(title: "Couldn't move \(before.identifier)", message: error.localizedDescription)
            }
        }
    }

    /// Replaces an issue and updates what its parent and sub-issues say about it.
    private func apply(_ issue: LinearIssue) {
        for i in issues.indices {
            if issues[i].id == issue.id {
                issues[i] = issue
            } else if let c = issues[i].children.firstIndex(where: { $0.id == issue.id }) {
                issues[i].children[c].state = issue.state
            } else if issues[i].parent?.id == issue.id {
                issues[i].parent?.state = issue.state
            }
        }
    }

    // MARK: - Workspaces

    /// Active workspaces by the identifier ("ENG-123") of each issue they're for: the issues they were
    /// started from, or else whatever their branch name mentions (a workspace made on another Mac, or
    /// from Linear's "copy git branch name").
    func workspacesByIssue() -> [String: [Workspace]] {
        var index: [String: [Workspace]] = isDemo ? LinearDemo.workspaces : [:]
        for ws in app.state.workspaces where !ws.isArchived {
            let identifiers = ws.issues.map { $0.map(\.identifier) } ?? LinearWork.identifiers(in: ws.branch)
            for identifier in identifiers { index[identifier.uppercased(), default: []].append(ws) }
        }
        return index
    }

    /// Where work on `issue` would start: the repository last used for its team, else the only one.
    func repository(for issue: LinearIssue) -> Repository? {
        if let id = app.settings.linear.repositoryByTeam[issue.teamID], let repo = app.repo(id) { return repo }
        if app.repositories.count == 1 { return app.repositories.first }
        return app.selectedRepo
    }

    /// Starts one workspace for `issue`. `subIssueIDs` are sub-issues to do in the same workspace: it's
    /// linked to all of them and the brief covers each.
    func start(
        _ issue: LinearIssue, grouping subIssueIDs: [String] = [], in repo: Repository,
        provider: ProviderKind? = nil, select: Bool = true
    ) async {
        var subIssues: [LinearIssue] = []
        for id in subIssueIDs {
            if let sub = await fullIssue(id, summary: issue.children.first { $0.id == id }) { subIssues.append(sub) }
        }
        let taken = Set(app.state.workspaces.filter { $0.repoID == repo.id }.map(\.branch))
        let branch = LinearWork.uniqueBranch(
            LinearWork.branchName(for: issue, prefix: app.settings.branchPrefix), taken: taken)
        let covered = [issue] + subIssues
        let work = IssueWorkStart(
            branch: branch, issues: covered.map(\.link), tabTitle: "\(issue.identifier) \(issue.title)",
            brief: LinearWork.brief(for: issue, subIssues: subIssues), send: app.settings.linear.sendBriefOnStart,
            select: select)
        if !issue.teamID.isEmpty, app.settings.linear.repositoryByTeam[issue.teamID] != repo.id {
            app.settings.linear.repositoryByTeam[issue.teamID] = repo.id
        }
        // Creation runs on (fetch, worktree, setup); the board doesn't wait for it.
        Task { await app.createWorkspace(in: repo, provider: provider, issue: work) }
        markStarted(covered)
    }

    /// Starts a workspace of its own for each of these sub-issues of `parent`.
    func startSeparately(_ subIssueIDs: [String], of parent: LinearIssue, in repo: Repository, provider: ProviderKind? = nil) async {
        var started = 0
        for id in subIssueIDs {
            guard var sub = await fullIssue(id, summary: parent.children.first { $0.id == id }) else { continue }
            if sub.parent == nil { sub.parent = parent.summary }
            if sub.teamID.isEmpty { sub.teamID = parent.teamID }
            await start(sub, in: repo, provider: provider, select: false)
            started += 1
        }
        if started > 0 { app.toast = started == 1 ? "Started 1 workspace" : "Started \(started) workspaces" }
    }

    /// The whole issue (its description is needed for the brief): from the board, else from Linear.
    private func fullIssue(_ id: String, summary: LinearIssueSummary?) async -> LinearIssue? {
        if let loaded = issue(id) { return loaded }
        if let client, let fetched = try? await client.issue(id) { return fetched }
        return summary.map {
            LinearIssue(
                id: $0.id, identifier: $0.identifier, title: $0.title,
                state: $0.state ?? LinearWorkflowState(id: "", name: "", kind: .unstarted))
        }
    }

    /// Work has begun: issues not yet started move to the team's first "started" state and, when
    /// nobody has them, are assigned to the signed-in user (both can be turned off in Settings).
    private func markStarted(_ started: [LinearIssue]) {
        let settings = app.settings.linear
        for issue in started {
            let target = settings.moveOnStart && [.triage, .backlog, .unstarted].contains(issue.state.kind)
                ? team(of: issue)?.startedState : nil
            let assignee = settings.assignOnStart && issue.assignee == nil ? account?.user : nil
            guard target != nil || assignee != nil else { continue }
            var updated = issue
            if let target { updated.state = target }
            if let assignee { updated.assignee = assignee }
            apply(updated)
            guard !isDemo, let client else { continue }
            if let target { pendingMoves[issue.id] = target.id }
            Task {
                let confirmed = try? await client.start(issueID: issue.id, stateID: target?.id, assignTo: assignee?.id)
                pendingMoves[issue.id] = nil
                if let confirmed { apply(confirmed) }
            }
        }
    }

    /// Ties an existing workspace to an issue (e.g. work that began before the issue did).
    func link(_ issue: LinearIssue, to workspaceID: UUID) {
        app.updateWorkspace(workspaceID) { ws in
            var links = ws.issues ?? []
            if !links.contains(where: { $0.id == issue.id }) { links.append(issue.link) }
            ws.issues = links
        }
    }

    func unlink(_ issue: LinearIssue, from workspaceID: UUID) {
        app.updateWorkspace(workspaceID) { ws in
            // Keeps an empty list rather than nil, so the branch name doesn't link it straight back.
            ws.issues = (ws.issues ?? []).filter { $0.id != issue.id && $0.identifier != issue.identifier }
        }
    }

    /// Opens the board with `link`'s issue selected, loading its team if needed.
    func show(_ link: IssueLink) {
        app.showBoard()
        selectedIssueID = link.id
    }
}

extension LinearIssue {
    var link: IssueLink { IssueLink(id: id, identifier: identifier, title: title, url: url) }
}

// MARK: - Keychain

/// The Linear sign-in in the login Keychain (never in the settings database).
enum LinearKeychain {
    private static let service = "Domestique Linear"
    private static let account = "credential"

    private static var match: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
    }

    static func load() -> LinearCredential? {
        var query = match
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return try? JSONDecoder().decode(LinearCredential.self, from: data)
    }

    static func save(_ credential: LinearCredential) throws {
        let data = try JSONEncoder().encode(credential)
        var status = SecItemUpdate(match as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var add = match
            add[kSecValueData as String] = data
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            add[kSecAttrLabel as String] = "Domestique Linear sign-in"
            status = SecItemAdd(add as CFDictionary, nil)
        }
        guard status == errSecSuccess else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status), userInfo: [
                NSLocalizedDescriptionKey: "Couldn't save the Linear sign-in in the Keychain (\(status))."
            ])
        }
    }

    static func delete() {
        SecItemDelete(match as CFDictionary)
    }
}

// MARK: - Cache

/// The last board shown, so it's on screen at launch before Linear answers.
struct LinearCache: Codable {
    var account: LinearAccount
    var teams: [LinearTeam]
    var teamID: String
    var scope: String
    var issues: [LinearIssue]

    private static var url: URL { Paths.appSupport.appendingPathComponent("linear-board.json") }

    static func load() -> LinearCache? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(LinearCache.self, from: data)
    }

    func save() {
        guard let data = try? JSONEncoder().encode(self) else { return }
        let url = Self.url
        Task.detached(priority: .utility) { try? data.write(to: url, options: .atomic) }
    }

    static func delete() {
        try? FileManager.default.removeItem(at: url)
    }
}
