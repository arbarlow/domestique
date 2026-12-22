import DQCore
import Foundation
import LinearKit

/// A made-up team and board for `DOMESTIQUE_LINEAR_DEMO=1`: every card state the board can show,
/// without a Linear account. Used for design work and `DevSnapshots`.
enum LinearDemo {
    static let me = LinearUser(id: "u-alex", name: "Alex Barlow", displayName: "alex")
    static let sam = LinearUser(id: "u-sam", name: "Sam Okafor", displayName: "sam")
    static let account = LinearAccount(user: me, organization: LinearOrganization(id: "o1", name: "Acme", urlKey: "acme"))

    static let backlog = LinearWorkflowState(id: "s-backlog", name: "Backlog", kind: .backlog, colorHex: "#BEC2C8", position: 0)
    static let todo = LinearWorkflowState(id: "s-todo", name: "Todo", kind: .unstarted, colorHex: "#E2E2E2", position: 1)
    static let doing = LinearWorkflowState(id: "s-doing", name: "In Progress", kind: .started, colorHex: "#F2C94C", position: 2)
    static let review = LinearWorkflowState(id: "s-review", name: "In Review", kind: .started, colorHex: "#0F783C", position: 3)
    static let done = LinearWorkflowState(id: "s-done", name: "Done", kind: .completed, colorHex: "#5E6AD2", position: 4)

    static let team = LinearTeam(id: "t-eng", key: "ENG", name: "Engineering", states: [backlog, todo, doing, review, done])

    private static let feature = LinearLabel(id: "l1", name: "Feature", colorHex: "#BB87FC")
    private static let bug = LinearLabel(id: "l2", name: "Bug", colorHex: "#EB5757")
    private static let server = LinearLabel(id: "l3", name: "Server", colorHex: "#4EA7FC")
    private static let design = LinearLabel(id: "l4", name: "Design", colorHex: "#F2994A")

    private static func issue(
        _ n: Int, _ title: String, _ state: LinearWorkflowState, priority: Int = 0, order: Double,
        assignee: LinearUser? = me, labels: [LinearLabel] = [], description: String? = nil
    ) -> LinearIssue {
        LinearIssue(
            id: "demo-\(n)", identifier: "ENG-\(n)", title: title, description: description,
            url: "https://linear.app/acme/issue/ENG-\(n)",
            branchName: "alex/eng-\(n)-\(LinearWork.slug(title, maxLength: 32))", priority: priority, estimate: nil,
            sortOrder: order, state: state, assignee: assignee, labels: labels, teamID: team.id,
            createdAt: .now.addingTimeInterval(-Double(n) * 3600), updatedAt: .now.addingTimeInterval(-Double(n) * 600))
    }

    static let issues: [LinearIssue] = {
        var board = issue(
            212, "Linear board: plan and progress issues from Domestique", doing, priority: 2, order: 1,
            labels: [feature],
            description: """
                Connect a Linear account and show the team's issues as a kanban board.

                - Drag cards between columns to move them in Linear
                - Start a workspace from a card: the branch, the brief and the link are set up for you
                - Larger issues carry their sub-issues, which can share one workspace or get one each

                See the [design notes](https://linear.app/acme/document/board) for the card states.
                """)
        let subs = [
            issue(213, "Sign in with OAuth (PKCE) or an API key", done, priority: 2, order: 1, labels: [feature]),
            issue(214, "Kanban columns with drag and drop", review, priority: 2, order: 2, labels: [feature, design]),
            issue(215, "Start a workspace from an issue", doing, priority: 2, order: 3, labels: [feature]),
            issue(216, "Group sub-issues into one workspace", todo, priority: 3, order: 4, labels: [feature]),
            issue(217, "Show the linked issue in the workspace header", todo, priority: 4, order: 5, assignee: nil),
        ].map { sub -> LinearIssue in
            var sub = sub
            sub.parent = board.summary
            return sub
        }
        board.children = subs.map(\.summary)

        var rename = issue(
            198, "Rename a workspace and its branch", review, priority: 3, order: 2, labels: [feature, server])
        rename.projectName = "Collaboration"
        return [board] + subs + [
            issue(221, "Run dock loses scroll position when a task restarts", todo, priority: 1, order: 1, labels: [bug]),
            issue(219, "Push notifications for approvals on iPhone", todo, priority: 3, order: 2, assignee: sam, labels: [feature]),
            issue(224, "Share a workspace's ports with collaborators", todo, priority: 3, order: 3, assignee: nil, labels: [server]),
            issue(226, "Search transcripts across archived workspaces", backlog, priority: 4, order: 1, assignee: nil),
            issue(227, "Per-repository default model", backlog, order: 2, assignee: nil, labels: [feature]),
            issue(203, "Archived workspaces can be restored", done, priority: 2, order: 1, labels: [feature]),
            issue(207, "Codex can ask questions in every mode", done, priority: 3, order: 2, assignee: sam),
            rename,
            issue(209, "Transcript jumps when history loads", doing, priority: 2, order: 2, labels: [bug]),
        ]
    }()

    /// Stand-in workspaces for a few cards (never saved; opening one does nothing).
    static let workspaces: [String: [Workspace]] = {
        func ws(_ name: String, _ branch: String, pr: Int? = nil) -> Workspace {
            Workspace(
                repoID: UUID(), name: name, branch: branch, path: "", baseBranch: "master", portBase: 41_000,
                state: .ready, prNumber: pr)
        }
        let grouped = ws("falzarego", "alex/eng-212-linear-board")
        return [
            "ENG-212": [grouped],
            "ENG-214": [grouped],
            "ENG-215": [grouped],
            "ENG-198": [ws("stelvio", "alex/eng-198-rename-a-workspace", pr: 412)],
            "ENG-209": [ws("tourmalet", "alex/eng-209-transcript-jumps")],
        ]
    }()
}
