import DQCore
import LinearKit
import SwiftUI

/// One issue on the board. Beyond what Linear shows (priority, assignee, labels, sub-issue progress),
/// a card carries the workspace doing the work and what it's up to right now.
struct IssueCardView: View {
    @Environment(AppModel.self) private var app
    let linear: LinearModel
    let team: LinearTeam
    let issue: LinearIssue
    /// Active workspaces by issue identifier.
    let workspaces: [String: [Workspace]]
    @State private var hovering = false
    @State private var expanded = false

    private var linked: [Workspace] { workspaces[issue.identifier.uppercased()] ?? [] }
    private var selected: Bool { linear.selectedIssueID == issue.id }
    private var finished: Bool { !issue.state.kind.isOpen }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            header
            Text(issue.title)
                .font(Theme.ui)
                .foregroundStyle(finished ? Theme.text2 : Theme.text)
                .lineLimit(3)
                .lineSpacing(1.5)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            if !issue.labels.isEmpty || issue.projectName != nil { tags }
            if issue.hasChildren { subIssues }
            ForEach(linked) { ws in
                IssueWorkspaceLine(workspace: ws)
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 10).fill(Theme.raised))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(selected ? Theme.text3 : hovering ? Theme.border : Theme.hairline, lineWidth: selected ? 1 : 0.5))
        .shadow(color: .black.opacity(hovering || selected ? 0.07 : 0.03), radius: hovering ? 5 : 1.5, y: 1)
        .contentShape(RoundedRectangle(cornerRadius: 10))
        .onTapGesture { linear.selectedIssueID = selected ? nil : issue.id }
        .onHover { hovering = $0 }
        .overlay(alignment: .bottomTrailing) {
            // Nothing is working on it yet: one click starts a workspace.
            if hovering, linked.isEmpty, !finished {
                StartWorkspaceMenu(linear: linear, issue: issue, compact: true)
                    .padding(8)
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.12), value: hovering)
        .contextMenu { IssueContextMenu(linear: linear, team: team, issue: issue, linked: linked) }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel("\(issue.identifier), \(issue.title), \(issue.state.name)")
    }

    private var header: some View {
        HStack(spacing: 6) {
            Text(issue.identifier)
                .font(Theme.monoDigits)
                .foregroundStyle(Theme.text3)
            if let parent = issue.parent {
                // A sub-issue shown as a card of its own says whose it is.
                HStack(spacing: 3) {
                    Image(systemName: "arrow.turn.down.right").font(.system(size: 8, weight: .semibold))
                    Text(parent.identifier).font(Theme.monoDigits)
                }
                .foregroundStyle(Theme.text3)
                .help("Sub-issue of \(parent.identifier): \(parent.title)")
            }
            Spacer(minLength: 4)
            PriorityIcon(priority: issue.priority, size: 13)
            PersonAvatar(user: issue.assignee, size: 17)
        }
    }

    private var tags: some View {
        HStack(spacing: 4) {
            ForEach(issue.labels.prefix(3)) { IssueLabelChip(label: $0) }
            if issue.labels.count > 3 {
                Text(verbatim: "+\(issue.labels.count - 3)").font(Theme.tiny).foregroundStyle(Theme.text3)
            }
            if let project = issue.projectName, issue.labels.count < 3 {
                HStack(spacing: 3) {
                    Image(systemName: "hexagon").font(.system(size: 8))
                    Text(project).lineLimit(1)
                }
                .font(Theme.tiny)
                .foregroundStyle(Theme.text3)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .clipped()
    }

    private var subIssues: some View {
        let progress = issue.childProgress
        return VStack(alignment: .leading, spacing: 5) {
            Button {
                withAnimation(.snappy(duration: 0.2)) { expanded.toggle() }
            } label: {
                HStack(spacing: 6) {
                    SubIssueProgress(done: progress.done, total: progress.total)
                    Text("\(progress.done) of \(progress.total) sub-issues")
                        .font(Theme.small)
                        .foregroundStyle(Theme.text2)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 8, weight: .semibold))
                        .foregroundStyle(Theme.text3)
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(expanded ? "Hide sub-issues" : "Show sub-issues")
            if expanded {
                VStack(alignment: .leading, spacing: 1) {
                    ForEach(issue.children) { child in
                        SubIssueRow(
                            linear: linear, team: team, child: child,
                            hasWorkspace: workspaces[child.identifier.uppercased()]?.isEmpty == false)
                    }
                }
                .padding(.leading, 1)
                .transition(.opacity)
            }
        }
        .padding(.top, 1)
    }
}

/// A sub-issue inside its parent's card: state, name, and whether a workspace is on it.
private struct SubIssueRow: View {
    let linear: LinearModel
    let team: LinearTeam
    let child: LinearIssueSummary
    let hasWorkspace: Bool
    @State private var hovering = false

    var body: some View {
        Button {
            // Opens the sub-issue itself when it's loaded; otherwise there's nothing more to show.
            if linear.issue(child.id) != nil { linear.selectedIssueID = child.id }
        } label: {
            HStack(spacing: 6) {
                if let state = child.state {
                    IssueStateIcon(state: state, team: team, size: 11)
                }
                Text(child.title)
                    .font(Theme.small)
                    .foregroundStyle(child.state?.kind.isOpen == false ? Theme.text3 : Theme.text2)
                    .strikethrough(child.state?.kind == .canceled)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if hasWorkspace {
                    Image(systemName: "arrow.triangle.branch").font(.system(size: 9)).foregroundStyle(Theme.text3)
                        .help("A workspace is on this")
                }
            }
            .padding(.horizontal, 4)
            .frame(height: 22)
            .background(RoundedRectangle(cornerRadius: 5).fill(hovering ? Theme.hover : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("\(child.identifier) · \(child.state?.name ?? "")")
    }
}

/// The workspace working on an issue, with the same live status the sidebar shows. Click to go there.
struct IssueWorkspaceLine: View {
    @Environment(AppModel.self) private var app
    let workspace: Workspace
    @State private var hovering = false

    var body: some View {
        let model = app.existingModel(for: workspace.id)
        Button {
            // Stand-in workspaces on the demo board aren't real.
            if app.workspace(workspace.id) != nil { app.selectedWorkspaceID = workspace.id }
        } label: {
            HStack(spacing: 6) {
                WorkspaceGlyph(workspace: workspace, model: model)
                    .frame(width: 14)
                Text(workspace.name)
                    .font(Theme.smallMedium)
                    .foregroundStyle(Theme.text2)
                    .lineLimit(1)
                    .layoutPriority(1)
                WorkspaceStatusLine(workspace: workspace, model: model, archiving: false)
                Spacer(minLength: 0)
                if hovering {
                    Image(systemName: "arrow.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(Theme.text3)
                }
            }
            .padding(.horizontal, 7)
            .frame(height: 26)
            .background(RoundedRectangle(cornerRadius: 6).fill(hovering ? Theme.selected : Theme.hover))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("Open workspace \(workspace.name) · \(workspace.branch)")
    }
}

// MARK: - Menus

/// Right-click on a card: move it, start on it, link it, copy things.
struct IssueContextMenu: View {
    @Environment(AppModel.self) private var app
    let linear: LinearModel
    let team: LinearTeam
    let issue: LinearIssue
    let linked: [Workspace]

    var body: some View {
        ForEach(linked) { ws in
            if app.workspace(ws.id) != nil {
                Button("Open workspace \(ws.name)") { app.selectedWorkspaceID = ws.id }
            }
        }
        Menu("Start workspace in") {
            ForEach(app.repositories) { repo in
                Button(repo.title) { Task { await linear.start(issue, in: repo) } }
            }
        }
        .disabled(app.repositories.isEmpty)
        Menu("Link to workspace") {
            ForEach(linkable) { ws in
                Button(ws.displayTitle) { linear.link(issue, to: ws.id) }
            }
        }
        .disabled(linkable.isEmpty)
        Divider()
        Picker("Move to", selection: Binding(get: { issue.state.id }, set: move)) {
            ForEach(team.states.filter { $0.kind != .canceled }) { state in
                Text(state.name).tag(state.id)
            }
        }
        Divider()
        Button("Open in Linear") { if let url = URL(string: issue.url) { NSWorkspace.shared.open(url) } }
        Button("Copy \(issue.identifier)") { copy(issue.identifier) }
        Button("Copy link") { copy(issue.url) }
        Button("Copy branch name") { copy(LinearWork.branchName(for: issue, prefix: app.settings.branchPrefix)) }
    }

    private var linkable: [Workspace] {
        let already = Set(linked.map(\.id))
        return app.repositories.flatMap { app.activeWorkspaces(in: $0) }.filter { !already.contains($0.id) }
    }

    private func move(_ stateID: String) {
        guard let state = team.states.first(where: { $0.id == stateID }) else { return }
        linear.move(issue.id, to: state)
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

/// "Start workspace": one click when the repository is known (the one last used for this team, or the
/// only one), with the other repositories and the other agent in the menu.
struct StartWorkspaceMenu: View {
    @Environment(AppModel.self) private var app
    let linear: LinearModel
    let issue: LinearIssue
    /// Sub-issues to do in the same workspace.
    var grouping: [String] = []
    var title = "Start workspace"
    var compact = false
    var prominent = false

    var body: some View {
        let repo = linear.repository(for: issue)
        Group {
            if let repo {
                Menu { choices } label: { label } primaryAction: { start(in: repo, provider: nil) }
            } else {
                // Several repositories and none used for this team yet: the menu is the only way in.
                Menu { choices } label: { label }
            }
        }
        .menuStyle(.button)
        .buttonStyle(SoftButtonStyle(prominent: prominent, compact: compact))
        .fixedSize()
        .disabled(app.repositories.isEmpty)
        .help(help(repo))
    }

    private var label: some View {
        Label(compact ? "Start" : title, systemImage: "play.fill").labelStyle(.titleAndIcon)
    }

    @ViewBuilder
    private var choices: some View {
        ForEach(ProviderKind.allCases) { provider in
            Section("With \(provider.displayName)") {
                ForEach(app.repositories) { repo in
                    Button(repo.title) { start(in: repo, provider: provider) }
                }
            }
        }
    }

    private func start(in repo: Repository, provider: ProviderKind?) {
        Task { await linear.start(issue, grouping: grouping, in: repo, provider: provider) }
    }

    private func help(_ repo: Repository?) -> String {
        if app.repositories.isEmpty { return "Add a repository first" }
        guard let repo else { return "Choose the repository to start \(issue.identifier) in" }
        return "New workspace for \(issue.identifier) in \(repo.title), on a branch Linear recognises"
    }
}
