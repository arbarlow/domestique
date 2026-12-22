import Foundation
import Testing

@testable import LinearKit

/// Answers requests from a queue of canned responses and records what was sent.
private final class StubTransport: @unchecked Sendable {
    private let lock = NSLock()
    private var responses: [(Int, String)]
    private(set) var requests: [URLRequest] = []

    init(_ responses: [(Int, String)]) { self.responses = responses }

    var transport: LinearClient.Transport {
        { request in
            self.lock.withLock {
                self.requests.append(request)
                let (status, body) = self.responses.isEmpty ? (500, "{}") : self.responses.removeFirst()
                let http = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
                return (Data(body.utf8), http)
            }
        }
    }

    var sent: [URLRequest] { lock.withLock { requests } }

    func body(_ i: Int) -> String { String(data: sent[i].httpBody ?? Data(), encoding: .utf8) ?? "" }
}

private let issueJSON = """
    {
      "id": "i1", "identifier": "ENG-12", "title": "Board view", "description": "Build **it**.",
      "url": "https://linear.app/acme/issue/ENG-12/board-view", "branchName": "alex/eng-12-board-view",
      "priority": 2, "estimate": 3, "sortOrder": -41.5,
      "createdAt": "2026-12-01T09:30:00.000Z", "updatedAt": "2026-12-20T17:05:12.345Z",
      "team": { "id": "t1" },
      "state": { "id": "s2", "name": "In Progress", "type": "started", "color": "#f2c94c", "position": 2 },
      "assignee": { "id": "u1", "name": "Alex Barlow", "displayName": "alex", "avatarUrl": null },
      "labels": { "nodes": [{ "id": "l1", "name": "Feature", "color": "#BB87FC" }] },
      "parent": null,
      "children": { "nodes": [
        { "id": "c2", "identifier": "ENG-14", "title": "Drag and drop", "subIssueSortOrder": 2,
          "state": { "id": "s1", "name": "Todo", "type": "unstarted", "color": "#e2e2e2", "position": 1 } },
        { "id": "c1", "identifier": "ENG-13", "title": "Columns", "subIssueSortOrder": 1,
          "state": { "id": "s3", "name": "Done", "type": "completed", "color": "#5e6ad2", "position": 3 } }
      ] },
      "project": { "id": "p1", "name": "Linear integration" }
    }
    """

@Suite struct LinearClientTests {
    @Test func decodesABoardPageByPage() async throws {
        let stub = StubTransport([
            (200, #"{"data":{"issues":{"nodes":[\#(issueJSON)],"pageInfo":{"hasNextPage":true,"endCursor":"abc"}}}}"#),
            (200, #"{"data":{"issues":{"nodes":[],"pageInfo":{"hasNextPage":false,"endCursor":null}}}}"#),
        ])
        let client = LinearClient(credential: .apiKey("lin_api_x"), transport: stub.transport)
        let issues = try await client.issues(teamID: "t1", mineOnly: true, finishedSince: Date(timeIntervalSince1970: 0))

        #expect(issues.count == 1)
        let issue = try #require(issues.first)
        #expect(issue.identifier == "ENG-12")
        #expect(issue.priority == 2)
        #expect(issue.state.kind == .started)
        #expect(issue.labels.map(\.name) == ["Feature"])
        #expect(issue.projectName == "Linear integration")
        // Sub-issues come back in Linear's own order, with how many are finished.
        #expect(issue.children.map(\.identifier) == ["ENG-13", "ENG-14"])
        #expect(issue.childProgress == (1, 2))
        #expect(issue.updatedAt > issue.createdAt)

        // A personal key is sent bare; the second page asks from the first one's cursor.
        #expect(stub.sent.count == 2)
        #expect(stub.sent[0].value(forHTTPHeaderField: "Authorization") == "lin_api_x")
        #expect(stub.body(0).contains(#""isMe""#))
        #expect(!stub.body(0).contains(#""after""#))
        #expect(stub.body(1).contains(#""after":"abc""#))
    }

    @Test func teamsSortStatesTheWayABoardShowsThem() async throws {
        let stub = StubTransport([
            (200, """
                {"data":{"teams":{"nodes":[{"id":"t1","key":"ENG","name":"Engineering","states":{"nodes":[
                  {"id":"d","name":"Done","type":"completed","color":"#5e6ad2","position":4},
                  {"id":"r","name":"In Review","type":"started","color":"#0f783c","position":3},
                  {"id":"b","name":"Backlog","type":"backlog","color":"#bec2c8","position":0},
                  {"id":"p","name":"In Progress","type":"started","color":"#f2c94c","position":2},
                  {"id":"t","name":"Todo","type":"unstarted","color":"#e2e2e2","position":1}
                ]}}],"pageInfo":{"hasNextPage":false,"endCursor":null}}}}
                """)
        ])
        let teams = try await LinearClient(credential: .apiKey("k"), transport: stub.transport).teams()
        let team = try #require(teams.first)
        #expect(team.states.map(\.name) == ["Backlog", "Todo", "In Progress", "In Review", "Done"])
        #expect(team.startedState?.name == "In Progress")
        #expect(team.progress(of: team.states[2]) < team.progress(of: team.states[3]))
        #expect(team.progress(of: team.states[4]) == 1)
    }

    @Test func movingAnIssueSendsTheStateAndReturnsTheResult() async throws {
        let stub = StubTransport([(200, #"{"data":{"issueUpdate":{"success":true,"issue":\#(issueJSON)}}}"#)])
        let client = LinearClient(credential: .apiKey("k"), transport: stub.transport)
        let moved = try await client.move(issueID: "i1", toState: "s2", sortOrder: -41.5)
        #expect(moved.state.id == "s2")
        #expect(stub.body(0).contains(#""stateId":"s2""#))
        #expect(stub.body(0).contains(#""sortOrder":-41.5"#))
    }

    @Test func graphQLErrorsBecomeReadableOnes() async throws {
        let stub = StubTransport([
            (200, #"{"errors":[{"message":"internal","extensions":{"code":"INVALID_INPUT","userPresentableMessage":"That state belongs to another team."}}]}"#),
            (400, #"{"errors":[{"message":"nope","extensions":{"code":"AUTHENTICATION_ERROR"}}]}"#),
            (429, #"{"errors":[{"message":"slow down","extensions":{"code":"RATELIMITED"}}]}"#),
        ])
        let client = LinearClient(credential: .apiKey("k"), transport: stub.transport)
        await #expect(throws: LinearError(.request, "That state belongs to another team.")) { try await client.account() }
        let unauthorized = await #expect(throws: LinearError.self) { try await client.account() }
        #expect(unauthorized?.kind == .unauthorized)
        let limited = await #expect(throws: LinearError.self) { try await client.account() }
        #expect(limited?.kind == .rateLimited)
    }

    @Test func refreshesAnExpiringOAuthTokenBeforeUsingIt() async throws {
        let stub = StubTransport([
            (200, #"{"access_token":"new","token_type":"Bearer","expires_in":86399,"scope":"read write","refresh_token":"r2"}"#),
            (200, #"{"data":{"viewer":{"id":"u1","name":"Alex Barlow","displayName":"alex","email":"a@example.com","avatarUrl":null,"organization":{"id":"o1","name":"Acme","urlKey":"acme"}}}}"#),
        ])
        let saved = Saved()
        let old = LinearOAuthToken(accessToken: "old", refreshToken: "r1", expiresAt: .now.addingTimeInterval(60), clientID: "client")
        let client = LinearClient(credential: .oauth(old), transport: stub.transport, onCredentialChange: { saved.set($0) })

        let account = try await client.account()
        #expect(account.organization.urlKey == "acme")
        #expect(account.user.initials == "AB")

        // The refresh goes to the token endpoint without a secret; the query then uses the new token.
        #expect(stub.sent[0].url == LinearOAuth.tokenEndpoint)
        #expect(stub.body(0) == "client_id=client&grant_type=refresh_token&refresh_token=r1")
        #expect(stub.sent[1].value(forHTTPHeaderField: "Authorization") == "Bearer new")
        guard case .oauth(let token) = saved.value else { Issue.record("the new token wasn't handed back"); return }
        #expect(token.refreshToken == "r2")
        #expect(token.clientID == "client")
        #expect(!token.needsRefresh())
    }

    @Test func aRefusedRefreshMeansSigningInAgain() async throws {
        let stub = StubTransport([(400, #"{"error":"invalid_grant","error_description":"Refresh token expired"}"#)])
        let old = LinearOAuthToken(accessToken: "old", refreshToken: "r1", expiresAt: .now, clientID: "client")
        let client = LinearClient(credential: .oauth(old), transport: stub.transport)
        let error = await #expect(throws: LinearError.self) { try await client.account() }
        #expect(error?.kind == .unauthorized)
    }
}

private final class Saved: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: LinearCredential?
    func set(_ c: LinearCredential) { lock.withLock { stored = c } }
    var value: LinearCredential? { lock.withLock { stored } }
}

@Suite struct LinearOAuthTests {
    @Test func pkceChallengeMatchesTheRFCExample() {
        // RFC 7636, appendix B.
        let pkce = LinearOAuth.PKCE(verifier: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk")
        #expect(pkce.challenge == "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
        let random = LinearOAuth.PKCE.random()
        #expect(random.verifier.count >= 43)
        #expect(random.verifier != LinearOAuth.PKCE.random().verifier)
    }

    @Test func authorizeURLCarriesThePKCERequest() throws {
        let url = LinearOAuth.authorizeURL(clientID: "abc", state: "st", challenge: "ch")
        let items = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        let query = Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
        #expect(url.absoluteString.hasPrefix("https://linear.app/oauth/authorize?"))
        #expect(query["client_id"] == "abc")
        #expect(query["redirect_uri"] == "http://localhost:47611/linear/callback")
        #expect(query["response_type"] == "code")
        #expect(query["scope"] == "read,write")
        #expect(query["state"] == "st")
        #expect(query["code_challenge"] == "ch")
        #expect(query["code_challenge_method"] == "S256")
    }

    @Test func callbackGivesTheCodeOnlyForThisRequest() throws {
        #expect(try LinearOAuth.code(fromCallback: "/linear/callback?code=xyz&state=st", expectedState: "st") == "xyz")
        #expect(throws: LinearError.self) {
            try LinearOAuth.code(fromCallback: "/linear/callback?code=xyz&state=other", expectedState: "st")
        }
        #expect(throws: LinearError(.authorization, "Access to Linear wasn't approved.")) {
            try LinearOAuth.code(fromCallback: "/linear/callback?error=access_denied&state=st", expectedState: "st")
        }
        #expect(throws: LinearError.self) {
            try LinearOAuth.code(fromCallback: "/elsewhere?code=xyz&state=st", expectedState: "st")
        }
    }

    @Test func loopbackListenerHandsBackTheBrowsersRequest() async throws {
        // A port of its own, so the test never collides with a real sign-in.
        let port: UInt16 = 47_693
        let listener = try LoopbackCallbackListener(port: port, path: "/linear/callback")
        let target = try await listener.waitForCallback(timeout: .seconds(10)) {
            Task {
                let url = URL(string: "http://localhost:\(port)/linear/callback?code=c0de&state=s")!
                _ = try? await URLSession.shared.data(from: url)
            }
        }
        #expect(target == "/linear/callback?code=c0de&state=s")
    }

    @Test func tokenFormIsPercentEncoded() {
        let body = String(data: LinearOAuth.form(["b": "x y&z", "a": "1"]), encoding: .utf8)
        #expect(body == "a=1&b=x%20y%26z")
    }
}

@Suite struct LinearWorkTests {
    private let todo = LinearWorkflowState(id: "s1", name: "Todo", kind: .unstarted)
    private let done = LinearWorkflowState(id: "s3", name: "Done", kind: .completed)

    @Test func usesLinearsBranchNameAndFallsBackToOneLikeIt() {
        var issue = LinearIssue(id: "i", identifier: "ENG-12", title: "Fix the Login page (again)!", state: todo)
        #expect(LinearWork.branchName(for: issue, prefix: "alex") == "alex/eng-12-fix-the-login-page-again")
        #expect(LinearWork.branchName(for: issue, prefix: "") == "eng-12-fix-the-login-page-again")
        issue.branchName = "ab/eng-12-fix-login"
        #expect(LinearWork.branchName(for: issue, prefix: "alex") == "ab/eng-12-fix-login")
    }

    @Test func slugsStayShortAndCutAtAWord() {
        #expect(LinearWork.slug("Crème brûlée – déjà vu") == "creme-brulee-deja-vu")
        let long = LinearWork.slug("Support connecting to Linear using OAuth and a kanban style board for issues")
        #expect(long.count <= 48)
        #expect(!long.hasSuffix("-"))
        #expect(long.hasPrefix("support-connecting-to-linear"))
    }

    @Test func branchesAlreadyTakenGetASuffix() {
        #expect(LinearWork.uniqueBranch("a/eng-1", taken: []) == "a/eng-1")
        #expect(LinearWork.uniqueBranch("a/eng-1", taken: ["a/eng-1", "a/eng-1-2"]) == "a/eng-1-3")
    }

    @Test func findsIssueIdentifiersInBranchNames() {
        #expect(LinearWork.identifiers(in: "alex/eng-123-fix-login") == ["ENG-123"])
        #expect(LinearWork.identifiers(in: "feature/ENG-7_and_ops-22-tidy") == ["ENG-7", "OPS-22"])
        #expect(LinearWork.identifiers(in: "alex/galibier") == [])
        #expect(LinearWork.identifiers(in: "release-2026-12") == ["RELEASE-2026"])  // matched against real issues later
    }

    @Test func briefCoversTheIssueAndTheSubIssuesGroupedWithIt() {
        let parent = LinearIssue(
            id: "p", identifier: "ENG-12", title: "Board view", description: "Build it.\n",
            url: "https://linear.app/acme/issue/ENG-12", state: todo,
            children: [
                LinearIssueSummary(id: "a", identifier: "ENG-13", title: "Columns", state: done),
                LinearIssueSummary(id: "b", identifier: "ENG-14", title: "Drag and drop", state: todo),
            ])
        let alone = LinearWork.brief(for: parent)
        #expect(alone.hasPrefix("Work on Linear issue ENG-12: Board view\nhttps://linear.app/acme/issue/ENG-12\n\nBuild it."))
        // On its own, only the sub-issues still open are listed for context.
        #expect(alone.contains("- ENG-14: Drag and drop"))
        #expect(!alone.contains("ENG-13"))

        let sub = LinearIssue(id: "b", identifier: "ENG-14", title: "Drag and drop", description: "Between columns.", state: todo)
        let grouped = LinearWork.brief(for: parent, subIssues: [sub])
        #expect(grouped.contains("## ENG-14: Drag and drop\nBetween columns."))
        #expect(!grouped.contains("for context"))

        var child = sub
        child.parent = parent.summary
        #expect(LinearWork.brief(for: child).contains("It is a sub-issue of ENG-12: Board view"))
    }
}

@Suite struct LinearBoardTests {
    private let backlog = LinearWorkflowState(id: "b", name: "Backlog", kind: .backlog, position: 0)
    private let todo = LinearWorkflowState(id: "t", name: "Todo", kind: .unstarted, position: 1)
    private let doing = LinearWorkflowState(id: "p", name: "In Progress", kind: .started, position: 2)
    private let done = LinearWorkflowState(id: "d", name: "Done", kind: .completed, position: 3)
    private let triage = LinearWorkflowState(id: "g", name: "Triage", kind: .triage, position: 0)
    private let cancelled = LinearWorkflowState(id: "x", name: "Cancelled", kind: .canceled, position: 4)

    private var team: LinearTeam {
        LinearTeam(id: "t1", key: "ENG", name: "Engineering", states: [done, cancelled, doing, triage, todo, backlog])
    }

    private func issue(_ n: Int, _ title: String, _ state: LinearWorkflowState, order: Double = 0, parent: LinearIssue? = nil) -> LinearIssue {
        LinearIssue(id: "i\(n)", identifier: "ENG-\(n)", title: title, sortOrder: order, state: state, parent: parent?.summary)
    }

    @Test func oneColumnPerStateInWorkflowOrder() {
        let columns = LinearBoard.columns(
            team: team, issues: [issue(1, "B", todo, order: 2), issue(2, "A", todo, order: 1), issue(3, "C", done)],
            nestSubIssues: true)
        // Empty columns stay (they're drop targets); triage and cancelled don't.
        #expect(columns.map(\.state.name) == ["Backlog", "Todo", "In Progress", "Done"])
        #expect(columns[1].issues.map(\.identifier) == ["ENG-2", "ENG-1"])
        #expect(columns[0].issues.isEmpty)
    }

    @Test func triageAppearsOnlyWhenSomethingIsInIt() {
        let columns = LinearBoard.columns(team: team, issues: [issue(1, "New report", triage)], nestSubIssues: true)
        #expect(columns.first?.state.name == "Triage")
    }

    @Test func subIssuesNestUnderAParentOnTheBoard() {
        var parent = issue(1, "Board view", doing)
        let child = issue(2, "Drag and drop", todo, parent: parent)
        let orphan = issue(3, "Sub-issue of something not loaded", todo, parent: issue(99, "Elsewhere", doing))
        parent.children = [child.summary]

        let nested = LinearBoard.columns(team: team, issues: [parent, child, orphan], nestSubIssues: true)
        #expect(nested[1].issues.map(\.identifier) == ["ENG-3"])
        #expect(nested[2].issues.map(\.identifier) == ["ENG-1"])

        let flat = LinearBoard.columns(team: team, issues: [parent, child, orphan], nestSubIssues: false)
        #expect(Set(flat[1].issues.map(\.identifier)) == ["ENG-2", "ENG-3"])

        // Searching for a nested sub-issue finds the card it lives in.
        let found = LinearBoard.columns(team: team, issues: [parent, child, orphan], nestSubIssues: true, search: "drag")
        #expect(found.flatMap(\.issues).map(\.identifier) == ["ENG-1"])
        let byID = LinearBoard.columns(team: team, issues: [parent, child, orphan], nestSubIssues: false, search: "eng-3")
        #expect(byID.flatMap(\.issues).map(\.identifier) == ["ENG-3"])
    }
}
