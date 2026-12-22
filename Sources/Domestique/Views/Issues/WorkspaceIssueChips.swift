import DQCore
import LinearKit
import SwiftUI

/// In a workspace's header: the issues it's for. Each is a menu back to the board, to Linear, and
/// to the issue's next state.
struct WorkspaceIssueChips: View {
    @Environment(AppModel.self) private var app
    let workspace: Workspace

    var body: some View {
        let links = links
        if !links.isEmpty {
            HStack(spacing: 4) {
                ForEach(links.prefix(3)) { IssueChip(link: $0) }
                if links.count > 3 {
                    Text(verbatim: "+\(links.count - 3)").font(Theme.small).foregroundStyle(Theme.text3)
                        .help(links.dropFirst(3).map(\.identifier).joined(separator: ", "))
                }
            }
        }
    }

    /// The issues it was started from, else loaded issues its branch name mentions.
    private var links: [IssueLink] {
        if let issues = workspace.issues { return issues }
        guard app.linear.isConnected else { return [] }
        let mentioned = Set(LinearWork.identifiers(in: workspace.branch))
        guard !mentioned.isEmpty else { return [] }
        return app.linear.issues.filter { mentioned.contains($0.identifier.uppercased()) }.map(\.link)
    }
}

private struct IssueChip: View {
    @Environment(AppModel.self) private var app
    let link: IssueLink
    @State private var hovering = false

    var body: some View {
        let linear = app.linear!
        // Live state when the issue is on the loaded board; the saved link otherwise.
        let issue = linear.issue(link.id)
        Menu {
            Text(issue?.title ?? link.title)
            if linear.isConnected {
                Button("Show on board") { linear.show(link) }
            }
            Button("Open in Linear") { if let url = URL(string: link.url) { NSWorkspace.shared.open(url) } }
            if let issue, let team = linear.team(of: issue) {
                Divider()
                Picker("Move to", selection: Binding(
                    get: { issue.state.id },
                    set: { id in
                        if let state = team.states.first(where: { $0.id == id }) { linear.move(issue.id, to: state) }
                    }
                )) {
                    ForEach(team.states.filter { $0.kind != .canceled }) { Text($0.name).tag($0.id) }
                }
            }
        } label: {
            HStack(spacing: 4) {
                if let issue {
                    IssueStateIcon(state: issue.state, team: linear.team(of: issue), size: 11)
                } else {
                    LinearIcon(size: 10, color: Theme.text3)
                }
                Text(link.identifier).font(Theme.monoDigits)
            }
            .foregroundStyle(Theme.text2)
            .padding(.horizontal, 6)
            .frame(height: 22)
            .background(RoundedRectangle(cornerRadius: 6).fill(hovering ? Theme.selected : Theme.hover))
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .onHover { hovering = $0 }
        .help("\(link.identifier): \(issue?.title ?? link.title)\(issue.map { " · \($0.state.name)" } ?? "")")
    }
}
