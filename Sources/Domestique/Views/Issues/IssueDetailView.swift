import DQCore
import LinearKit
import SwiftUI

/// The board's side panel for one issue: what it is, the workspaces on it, and, for a larger issue,
/// its sub-issues with the choice of doing them in one workspace or one each.
struct IssueDetailView: View {
    @Environment(AppModel.self) private var app
    let linear: LinearModel
    let issue: LinearIssue
    /// Sub-issues ticked for the next start.
    @State private var picked: Set<String> = []

    var body: some View {
        let workspaces = linear.workspacesByIssue()
        let linked = workspaces[issue.identifier.uppercased()] ?? []
        VStack(spacing: 0) {
            header
            Hairline()
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    summary
                    work(linked)
                    if issue.hasChildren { subIssues(workspaces) }
                    if let description = issue.description {
                        VStack(alignment: .leading, spacing: 8) {
                            SectionLabel(title: "Description")
                            MarkdownView(text: description, compact: true)
                        }
                    }
                }
                .padding(.horizontal, 18)
                .padding(.top, 16)
                .padding(.bottom, 28)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .background(Theme.panel)
        .onAppear { picked = Set(startable(workspaces).map(\.id)) }
    }

    private var team: LinearTeam? { linear.team(of: issue) }

    /// Sub-issues still open that no workspace is on yet.
    private func startable(_ workspaces: [String: [Workspace]]) -> [LinearIssueSummary] {
        issue.children.filter {
            $0.state?.kind.isOpen != false && workspaces[$0.identifier.uppercased()]?.isEmpty != false
        }
    }

    // MARK: header

    private var header: some View {
        HStack(spacing: 8) {
            Text(issue.identifier).font(Theme.uiMedium).foregroundStyle(Theme.text2).textSelection(.enabled)
            Spacer()
            OpenInLinearButton(url: issue.url)
            IconButton(symbol: "xmark", help: "Close (Esc)", size: 11) { linear.selectedIssueID = nil }
        }
        .padding(.leading, 18)
        .padding(.trailing, 10)
        .frame(height: 40)
    }

    // MARK: summary

    private var summary: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let parent = issue.parent {
                Button {
                    if linear.issue(parent.id) != nil { linear.selectedIssueID = parent.id }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.turn.left.up").font(.system(size: 9, weight: .semibold))
                        Text("\(parent.identifier) \(parent.title)").lineLimit(1)
                    }
                    .font(Theme.small)
                    .foregroundStyle(Theme.text2)
                }
                .buttonStyle(.plain)
                .help("Sub-issue of \(parent.identifier)")
            }
            Text(issue.title)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Theme.text)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            HStack(spacing: 8) {
                stateMenu
                PropertyChip {
                    PriorityIcon(priority: issue.priority, size: 12)
                    Text(issue.priorityLabel)
                }
                PropertyChip {
                    PersonAvatar(user: issue.assignee, size: 14)
                    Text(issue.assignee?.name ?? "Unassigned").lineLimit(1)
                }
            }
            if !issue.labels.isEmpty || issue.projectName != nil {
                HStack(spacing: 5) {
                    ForEach(issue.labels) { IssueLabelChip(label: $0) }
                    if let project = issue.projectName {
                        HStack(spacing: 3) {
                            Image(systemName: "hexagon").font(.system(size: 9))
                            Text(project).lineLimit(1)
                        }
                        .font(Theme.tiny)
                        .foregroundStyle(Theme.text3)
                    }
                }
            }
        }
    }

    /// The state, as a menu: the same move as dragging the card.
    private var stateMenu: some View {
        Menu {
            if let team {
                Picker("State", selection: Binding(
                    get: { issue.state.id },
                    set: { id in
                        if let state = team.states.first(where: { $0.id == id }) { linear.move(issue.id, to: state) }
                    }
                )) {
                    ForEach(team.states.filter { $0.kind != .canceled }) { Text($0.name).tag($0.id) }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            }
        } label: {
            PropertyChip {
                IssueStateIcon(state: issue.state, team: team, size: 12)
                Text(issue.state.name).foregroundStyle(Theme.text)
                Image(systemName: "chevron.down").font(.system(size: 7, weight: .bold)).foregroundStyle(Theme.text3)
            }
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Move to another state")
    }

    // MARK: work

    @ViewBuilder
    private func work(_ linked: [Workspace]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionLabel(title: linked.count > 1 ? "Workspaces" : "Workspace")
            if linked.isEmpty {
                Text(
                    issue.hasChildren
                        ? "Nothing is working on this yet. Start it below, with the sub-issues you choose."
                        : "Nothing is working on this yet."
                )
                .font(Theme.small)
                .foregroundStyle(Theme.text3)
                .fixedSize(horizontal: false, vertical: true)
            } else {
                VStack(spacing: 4) {
                    ForEach(linked) { ws in
                        HStack(spacing: 4) {
                            IssueWorkspaceLine(workspace: ws)
                            if ws.issues?.contains(where: { $0.id == issue.id }) == true {
                                IconButton(symbol: "xmark", help: "Unlink \(ws.name) from this issue", size: 10) {
                                    linear.unlink(issue, from: ws.id)
                                }
                            }
                        }
                    }
                }
            }
            if !issue.hasChildren {
                StartWorkspaceMenu(
                    linear: linear, issue: issue, title: linked.isEmpty ? "Start workspace" : "Start another",
                    prominent: linked.isEmpty)
            }
        }
    }

    // MARK: sub-issues

    private func subIssues(_ workspaces: [String: [Workspace]]) -> some View {
        let progress = issue.childProgress
        let choices = startable(workspaces)
        let chosen = choices.filter { picked.contains($0.id) }.map(\.id)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                SectionLabel(title: "Sub-issues")
                SubIssueProgress(done: progress.done, total: progress.total, size: 11)
                Text("\(progress.done) of \(progress.total)").font(Theme.small).foregroundStyle(Theme.text3)
            }
            VStack(spacing: 0) {
                ForEach(Array(issue.children.enumerated()), id: \.element.id) { i, child in
                    if i > 0 { Hairline().padding(.leading, 34) }
                    DetailSubIssueRow(
                        linear: linear, team: team, child: child,
                        workspace: workspaces[child.identifier.uppercased()]?.first,
                        canPick: choices.contains { $0.id == child.id },
                        picked: Binding(
                            get: { picked.contains(child.id) },
                            set: { on in if on { picked.insert(child.id) } else { picked.remove(child.id) } }))
                }
            }
            .background(Theme.raised, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.hairline, lineWidth: 0.5))
            startChoices(chosen)
        }
    }

    /// One workspace for the lot, or one each.
    private func startChoices(_ chosen: [String]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                StartWorkspaceMenu(
                    linear: linear, issue: issue, grouping: chosen,
                    title: chosen.isEmpty ? "Start workspace" : "Start together", prominent: true)
                if chosen.count > 1 {
                    SeparateStartMenu(linear: linear, parent: issue, subIssueIDs: chosen)
                }
            }
            Text(startHint(chosen.count))
                .font(Theme.small)
                .foregroundStyle(Theme.text3)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func startHint(_ count: Int) -> String {
        switch count {
        case 0: "One workspace for \(issue.identifier) itself. Tick sub-issues to include them."
        case 1: "One workspace for \(issue.identifier) and the ticked sub-issue."
        default: "Together: one workspace and one branch for \(issue.identifier) and its \(count) ticked sub-issues. One each: \(count) workspaces, a branch per sub-issue."
        }
    }
}

/// "One each": a workspace per ticked sub-issue.
private struct SeparateStartMenu: View {
    @Environment(AppModel.self) private var app
    let linear: LinearModel
    let parent: LinearIssue
    let subIssueIDs: [String]

    var body: some View {
        let repo = linear.repository(for: parent)
        Group {
            if let repo {
                Menu { choices } label: { label } primaryAction: { start(in: repo) }
            } else {
                Menu { choices } label: { label }
            }
        }
        .menuStyle(.button)
        .buttonStyle(.soft)
        .fixedSize()
        .disabled(app.repositories.isEmpty)
        .help("A workspace of its own for each of the \(subIssueIDs.count) ticked sub-issues")
    }

    private var label: some View {
        Label("One each", systemImage: "square.split.2x1").labelStyle(.titleAndIcon)
    }

    @ViewBuilder
    private var choices: some View {
        ForEach(app.repositories) { repo in
            Button(repo.title) { start(in: repo) }
        }
    }

    private func start(in repo: Repository) {
        Task { await linear.startSeparately(subIssueIDs, of: parent, in: repo) }
    }
}

private struct DetailSubIssueRow: View {
    @Environment(AppModel.self) private var app
    let linear: LinearModel
    let team: LinearTeam?
    let child: LinearIssueSummary
    let workspace: Workspace?
    /// Open and without a workspace, so it can be part of the next start.
    let canPick: Bool
    @Binding var picked: Bool
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 8) {
            Toggle("Include \(child.identifier)", isOn: $picked)
                .toggleStyle(.checkbox)
                .labelsHidden()
                .controlSize(.small)
                .disabled(!canPick)
                // Finished or already being worked on: nothing to tick, but the column stays aligned.
                .opacity(canPick ? 1 : 0)
                .accessibilityHidden(!canPick)
                .help("Include in the next start")
            if let state = child.state {
                IssueStateIcon(state: state, team: team, size: 12)
            }
            Button {
                if linear.issue(child.id) != nil { linear.selectedIssueID = child.id }
            } label: {
                HStack(spacing: 6) {
                    Text(child.identifier).font(Theme.monoDigits).foregroundStyle(Theme.text3)
                    Text(child.title)
                        .font(Theme.ui)
                        .foregroundStyle(child.state?.kind.isOpen == false ? Theme.text3 : Theme.text)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if let workspace {
                Button {
                    if app.workspace(workspace.id) != nil { app.selectedWorkspaceID = workspace.id }
                } label: {
                    HStack(spacing: 4) {
                        WorkspaceGlyph(workspace: workspace, model: app.existingModel(for: workspace.id))
                        Text(workspace.name).font(Theme.small).foregroundStyle(Theme.text2)
                    }
                }
                .buttonStyle(.plain)
                .help("Open workspace \(workspace.name)")
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 34)
        .background(hovering ? Theme.hover : .clear)
        .onHover { hovering = $0 }
    }
}

// MARK: - Pieces

/// Linear's mark as a button: opens the issue there.
struct OpenInLinearButton: View {
    let url: String
    @State private var hovering = false

    var body: some View {
        Button {
            if let url = URL(string: url) { NSWorkspace.shared.open(url) }
        } label: {
            LinearIcon(size: 12)
                .frame(width: 26, height: 26)
                .background(RoundedRectangle(cornerRadius: 6).fill(hovering ? Theme.hover : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("Open in Linear")
        .accessibilityLabel("Open in Linear")
    }
}

private struct SectionLabel: View {
    let title: String
    var body: some View {
        Text(title).font(Theme.smallMedium).foregroundStyle(Theme.text2)
    }
}

/// A property of the issue (state, priority, assignee) as a quiet pill.
private struct PropertyChip<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        HStack(spacing: 5) { content }
            .font(Theme.small)
            .foregroundStyle(Theme.text2)
            .padding(.horizontal, 8)
            .frame(height: 24)
            .background(Theme.raised, in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.border, lineWidth: 0.5))
    }
}
