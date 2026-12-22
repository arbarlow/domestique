import Foundation

/// A team's issues laid out as a kanban board: one column per workflow state.
public enum LinearBoard {
    public struct Column: Identifiable, Sendable, Hashable {
        public var state: LinearWorkflowState
        public var issues: [LinearIssue]
        public var id: String { state.id }
    }

    /// - Parameters:
    ///   - nestSubIssues: a sub-issue whose parent is on the board is shown inside the parent's card,
    ///     not as a card of its own.
    ///   - search: keeps issues whose identifier, title or (when nested) sub-issues match.
    public static func columns(
        team: LinearTeam, issues: [LinearIssue], nestSubIssues: Bool, search: String = ""
    ) -> [Column] {
        let onBoard = Set(issues.map(\.id))
        let query = search.trimmingCharacters(in: .whitespaces)
        var byState: [String: [LinearIssue]] = [:]
        for issue in issues {
            if nestSubIssues, let parent = issue.parent, onBoard.contains(parent.id) { continue }
            guard query.isEmpty || matches(issue, query, includingChildren: nestSubIssues) else { continue }
            byState[issue.state.id, default: []].append(issue)
        }
        return team.states.compactMap { state in
            let cards = (byState[state.id] ?? []).sorted {
                ($0.sortOrder, $1.updatedAt) < ($1.sortOrder, $0.updatedAt)
            }
            switch state.kind {
            // Cancelled work isn't loaded; triage only earns a column when something is in it.
            case .canceled: return nil
            case .triage where cards.isEmpty: return nil
            default: return Column(state: state, issues: cards)
            }
        }
    }

    static func matches(_ issue: LinearIssue, _ query: String, includingChildren: Bool) -> Bool {
        if issue.identifier.localizedStandardContains(query) || issue.title.localizedStandardContains(query) { return true }
        if issue.labels.contains(where: { $0.name.localizedStandardContains(query) }) { return true }
        guard includingChildren else { return false }
        return issue.children.contains {
            $0.identifier.localizedStandardContains(query) || $0.title.localizedStandardContains(query)
        }
    }
}
