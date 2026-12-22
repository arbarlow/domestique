import DQCore
import LinearKit
import SwiftUI

/// The Linear board: the selected team's issues in a column per workflow state. Cards are dragged
/// between columns to move them in Linear, and opened to start (or get back to) their workspace.
struct IssueBoardView: View {
    @Environment(AppModel.self) private var app
    @State private var search = ""

    private static let detailWidth: CGFloat = 420

    var body: some View {
        let linear = app.linear!
        let selected = linear.issue(linear.selectedIssueID)
        VStack(spacing: 0) {
            IssueBoardHeader(linear: linear, search: $search)
            Hairline()
            if let problem = problem(linear) {
                BoardNotice(text: problem.text, actionTitle: problem.action, action: problem.run)
            }
            HStack(spacing: 0) {
                board(linear)
                if let selected {
                    Hairline(vertical: true)
                    IssueDetailView(linear: linear, issue: selected)
                        .id(selected.id)
                        .frame(width: Self.detailWidth)
                        .transition(.move(edge: .trailing))
                }
            }
        }
        .background(Theme.canvas)
        .animation(.snappy(duration: 0.22), value: selected?.id)
        .onKeyPress(.escape) {
            guard linear.selectedIssueID != nil else { return .ignored }
            linear.selectedIssueID = nil
            return .handled
        }
        .task {
            // Keeps the board current while it's on screen.
            while !Task.isCancelled {
                linear.refreshIfStale()
                try? await Task.sleep(for: .seconds(60))
            }
        }
    }

    @ViewBuilder
    private func board(_ linear: LinearModel) -> some View {
        if let team = linear.selectedTeam {
            let columns = LinearBoard.columns(
                team: team, issues: linear.issues, nestSubIssues: linear.nestSubIssues, search: search)
            if linear.issues.isEmpty, linear.loadedAt == nil {
                BoardPlaceholder(loading: linear.isLoading)
            } else {
                let workspaces = linear.workspacesByIssue()
                ScrollView(.horizontal) {
                    HStack(alignment: .top, spacing: 10) {
                        ForEach(columns) { column in
                            IssueColumnView(linear: linear, team: team, column: column, workspaces: workspaces)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.top, 12)
                    .frame(maxHeight: .infinity, alignment: .top)
                }
                .scrollIndicators(.automatic)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } else {
            BoardPlaceholder(loading: linear.isLoading || linear.connection == .connecting)
        }
    }

    private func problem(_ linear: LinearModel) -> (text: String, action: String, run: () -> Void)? {
        if case .failed(let why) = linear.connection {
            return (why, "Reconnect", { linear.reconnect() })
        }
        if let error = linear.loadError {
            return (error, "Try again", { Task { await linear.refresh() } })
        }
        return nil
    }
}

// MARK: - Header

private struct IssueBoardHeader: View {
    @Environment(AppModel.self) private var app
    @Bindable var linear: LinearModel
    @Binding var search: String
    @FocusState private var searching: Bool

    var body: some View {
        HStack(spacing: 10) {
            if !app.sidebarVisible {
                Spacer().frame(width: 70)
                IconButton(symbol: "sidebar.left", help: "Show sidebar (⌘\\)") { app.sidebarVisible = true }
            }
            LinearIcon(size: 13)
            Text("Issues").font(Theme.uiMedium).foregroundStyle(Theme.text)
            teamPicker
            // Grey pills, not the accent-coloured segmented control: colour here is for issue status.
            HStack(spacing: 2) {
                ForEach(LinearModel.Scope.allCases) { scope in
                    PillTab(title: scope.title, selected: linear.scope == scope) { linear.scope = scope }
                }
            }
            Spacer(minLength: 12)
            searchField
            if linear.isLoading {
                Spinner(size: 11).frame(width: 26, height: 26)
            } else {
                IconButton(symbol: "arrow.clockwise", help: updatedHelp, size: 12) { Task { await linear.refresh() } }
            }
            optionsMenu
            IconButton(symbol: "xmark", help: "Close the board (Esc)") { app.showingBoard = false }
        }
        .padding(.horizontal, 12)
        .headerBar()
    }

    @ViewBuilder
    private var teamPicker: some View {
        if let team = linear.selectedTeam {
            if linear.teams.count > 1 {
                Menu {
                    Picker("Team", selection: Binding(get: { team.id }, set: { linear.selectedTeamID = $0 })) {
                        ForEach(linear.teams) { Text($0.name).tag($0.id) }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                } label: {
                    HStack(spacing: 4) {
                        Text(team.name)
                        Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold))
                    }
                    .font(Theme.ui)
                    .foregroundStyle(Theme.text2)
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Switch team")
            } else {
                Text(team.name).font(Theme.ui).foregroundStyle(Theme.text2)
            }
        }
    }

    private var searchField: some View {
        HStack(spacing: 5) {
            Image(systemName: "magnifyingglass").font(.system(size: 11)).foregroundStyle(Theme.text3)
            TextField("Filter", text: $search)
                .textFieldStyle(.plain)
                .font(Theme.small)
                .focused($searching)
            if !search.isEmpty {
                Button { search = "" } label: {
                    Image(systemName: "xmark.circle.fill").font(.system(size: 11)).foregroundStyle(Theme.text3)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear filter")
            }
        }
        .padding(.horizontal, 7)
        .frame(width: 170, height: 24)
        .background(Theme.field, in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(searching ? Theme.border : Theme.hairline, lineWidth: 0.5))
    }

    private var optionsMenu: some View {
        Menu {
            Toggle("Show sub-issues inside their parent", isOn: $linear.nestSubIssues)
            Divider()
            if let key = linear.account?.organization.urlKey, let url = URL(string: "https://linear.app/\(key)") {
                Button("Open Linear") { NSWorkspace.shared.open(url) }
            }
            Button("Linear settings…") { app.settingsRoute = .linear }
        } label: {
            Image(systemName: "ellipsis").font(.system(size: 13)).foregroundStyle(Theme.text2)
                .frame(width: 26, height: 26)
                .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Board options")
    }

    private var updatedHelp: String {
        guard let at = linear.loadedAt else { return "Refresh" }
        return "Refresh (updated \(at.formatted(.relative(presentation: .named))))"
    }
}

// MARK: - Column

private struct IssueColumnView: View {
    let linear: LinearModel
    let team: LinearTeam
    let column: LinearBoard.Column
    let workspaces: [String: [Workspace]]
    @State private var targeted = false

    static let width: CGFloat = 284

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 7) {
                IssueStateIcon(state: column.state, team: team)
                Text(column.state.name).font(Theme.uiMedium).foregroundStyle(Theme.text)
                Text(verbatim: "\(column.issues.count)").font(Theme.small).foregroundStyle(Theme.text3)
                    .contentTransition(.numericText())
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .frame(height: 36)
            ScrollView {
                LazyVStack(spacing: 6) {
                    ForEach(column.issues) { issue in
                        IssueCardView(linear: linear, team: team, issue: issue, workspaces: workspaces)
                            .draggable(issue.id) { IssueDragPreview(issue: issue) }
                    }
                }
                .padding(.horizontal, 6)
                .padding(.bottom, 10)
                .animation(.snappy(duration: 0.22), value: column.issues.map(\.id))
            }
            .scrollIndicators(.never)
        }
        .frame(width: Self.width)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(
            RoundedRectangle(cornerRadius: Theme.cardRadius)
                .fill(targeted ? Theme.selected : Theme.sunken.opacity(0.7)))
        .overlay {
            if targeted {
                RoundedRectangle(cornerRadius: Theme.cardRadius).strokeBorder(Theme.text3, lineWidth: 1)
            }
        }
        .padding(.bottom, 12)
        .dropDestination(for: String.self) { ids, _ in
            guard let id = ids.first, let issue = linear.issue(id), issue.state.id != column.state.id else { return false }
            withAnimation(.snappy(duration: 0.22)) { linear.move(id, to: column.state) }
            return true
        } isTargeted: { targeted = $0 }
        .animation(.easeOut(duration: 0.12), value: targeted)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(column.state.name), \(column.issues.count) issues")
    }
}

private struct IssueDragPreview: View {
    let issue: LinearIssue

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(issue.identifier).font(Theme.tiny).foregroundStyle(Theme.text3)
            Text(issue.title).font(Theme.ui).foregroundStyle(Theme.text).lineLimit(2)
        }
        .padding(10)
        .frame(width: IssueColumnView.width - 12, alignment: .leading)
        .background(Theme.raised, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.border, lineWidth: 0.5))
    }
}

// MARK: - Empty and error states

private struct BoardPlaceholder: View {
    let loading: Bool

    var body: some View {
        VStack(spacing: 10) {
            if loading {
                Spinner(size: 16)
                Text("Loading issues from Linear…").font(Theme.ui).foregroundStyle(Theme.text2)
            } else {
                Text("No issues to show").font(Theme.ui).foregroundStyle(Theme.text2)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// A one-line problem with the way out of it, under the header.
private struct BoardNotice: View {
    let text: String
    let actionTitle: String
    let action: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 12)).foregroundStyle(Theme.warning)
            Text(text).font(Theme.ui).foregroundStyle(Theme.text).lineLimit(2)
            Spacer(minLength: 8)
            Button(actionTitle, action: action).buttonStyle(.softCompact)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Theme.sunken)
        .overlay(alignment: .bottom) { Hairline() }
    }
}
