import DQCore
import Foundation
import GitKit
import ServerKit

extension AppModel {
    /// Whether the workspace's branch can be renamed now, and if not, why.
    func branchRenameBlocker(_ ws: Workspace) -> String? {
        if let pr = ws.prNumber { return "Pull request #\(pr) is tied to this branch name." }
        if ws.isArchived { return "Restore the workspace to rename its branch." }
        switch ws.state {
        case .ready, .failed: return nil
        default: return "The workspace is still being set up."
        }
    }

    /// Renames a workspace: its title (empty = name it from its chats again) and its local branch.
    /// The worktree folder keeps its name. Returns an error message, or nil on success.
    func rename(_ ws: Workspace, title: String, branch: String) async -> String? {
        let title = title.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let branch = branch.trimmingCharacters(in: .whitespacesAndNewlines)
        let newTitle: String? = title == (ws.title ?? "") ? nil : title
        let newBranch: String? = branch == ws.branch ? nil : branch
        if newTitle == nil, newBranch == nil { return nil }
        if newBranch != nil {
            if branch.isEmpty { return "The branch needs a name." }
            if let why = branchRenameBlocker(ws) { return why }
        }
        do {
            if let link = link(for: ws) {
                try await link.renameWorkspace(ws, title: newTitle, branch: newBranch)
            } else if let newBranch {
                // boat.dev sandboxes and workspaces this Mac runs itself: rename it in the worktree.
                try await Git.renameBranch(path: ws.path, from: ws.branch, to: newBranch, host: model(for: ws.id).host)
            }
        } catch {
            return error.localizedDescription
        }
        updateWorkspace(ws.id) {
            if let newTitle { $0.title = newTitle.isEmpty ? nil : newTitle }
            if let newBranch { $0.branch = newBranch }
        }
        return nil
    }
}
