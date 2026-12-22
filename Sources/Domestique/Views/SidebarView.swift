import AgentKit
import DQCore
import GitHubKit
import SwiftUI

struct SidebarView: View {
    @Environment(AppModel.self) private var app
    @State private var showArchived: Set<UUID> = []
    @State private var collapsed: Set<UUID> = []

    var body: some View {
        VStack(spacing: 0) {
            // Header: traffic lights live on the left of this row.
            HStack(spacing: 2) {
                Spacer()
                IconButton(symbol: "sidebar.left", help: "Hide sidebar (⌘\\)") { app.sidebarVisible = false }
            }
            .padding(.horizontal, 10)
            .headerBar()

            ScrollView {
                VStack(alignment: .leading, spacing: 1) {
                    if app.linear.isConnected { BoardRow() }
                    ForEach(app.repositories) { repo in
                        RepoSection(
                            repo: repo,
                            collapsed: collapsed.contains(repo.id),
                            showArchived: showArchived.contains(repo.id),
                            toggleCollapsed: { toggle(&collapsed, repo.id) },
                            toggleArchived: { toggle(&showArchived, repo.id) }
                        )
                    }

                    if app.repositories.isEmpty {
                        Text("No repositories yet")
                            .font(Theme.ui)
                            .foregroundStyle(Theme.text3)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 6)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.top, 6)
                .padding(.bottom, 12)
            }
            .scrollIndicators(.never)

            SidebarFooter()
        }
        .background(Theme.sidebar)
    }

    private func toggle(_ set: inout Set<UUID>, _ id: UUID) {
        if set.contains(id) { set.remove(id) } else { set.insert(id) }
    }
}

private struct RepoSection: View {
    @Environment(AppModel.self) private var app
    let repo: Repository
    let collapsed: Bool
    let showArchived: Bool
    let toggleCollapsed: () -> Void
    let toggleArchived: () -> Void
    @State private var hovering = false

    /// This project's home page is on screen.
    private var isHome: Bool {
        app.selectedWorkspaceID == nil && app.selectedRepoID == repo.id && app.settingsRoute == nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 7) {
                RepoIconView(repo: repo, size: 18)
                    .overlay {
                        // Hovering the icon turns it into the collapse toggle.
                        if hovering {
                            Button(action: toggleCollapsed) {
                                Image(systemName: collapsed ? "chevron.right" : "chevron.down")
                                    .font(.system(size: 9, weight: .bold))
                                    .foregroundStyle(Theme.text2)
                                    .frame(width: 18, height: 18)
                                    .background(RoundedRectangle(cornerRadius: 5).fill(Theme.sidebar))
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .help(collapsed ? "Expand" : "Collapse")
                        }
                    }
                Text(repo.title)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(Theme.textSoft)
                    .lineLimit(1)
                if repo.shipMode == .trunk {
                    Text("trunk")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(Theme.text2)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Theme.hover, in: Capsule())
                }
                Spacer(minLength: 4)
                if hovering {
                    Menu {
                        Button("New workspace with Claude") { Task { await app.createWorkspace(in: repo, provider: .claude) } }
                        Button("New workspace with Codex") { Task { await app.createWorkspace(in: repo, provider: .codex) } }
                        if repo.githubSlug != nil {
                            Button("New workspace from pull request…") { app.pullRequestPickerRepo = repo }
                        }
                        Divider()
                        Menu("New workspace on") {
                            NewWorkspaceMenuSections(
                                locations: app.workspaceLocations, defaultLocation: app.defaultLocation(for: repo)
                            ) { loc in Task { await app.createWorkspace(in: repo, location: loc) } }
                        }
                        RepoLocationPicker(repo: repo, title: "Run new workspaces on")
                        Divider()
                        Picker("Ship mode", selection: Binding(
                            get: { repo.shipMode },
                            set: { mode in app.updateRepo(repo.id) { $0.shipMode = mode } }
                        )) {
                            ForEach(ShipMode.allCases) { Text($0.displayName).tag($0) }
                        }
                        Button(showArchived ? "Hide archived" : "Show archived", action: toggleArchived)
                        Button("Repository settings…") { app.settingsRoute = .repo(repo.id) }
                        Button("Reveal in Finder") {
                            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: repo.path)])
                        }
                        Divider()
                        Button("Remove repository", role: .destructive) { app.removeRepository(repo) }
                    } label: {
                        Image(systemName: "ellipsis").font(.system(size: 12)).foregroundStyle(Theme.text2)
                            .frame(width: 22, height: 22)
                    }
                    .menuStyle(.button)
                    .buttonStyle(.plain)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    if let choices = app.newWorkspaceChoices(for: repo) {
                        let def = app.defaultLocation(for: repo)
                        Menu {
                            Text("New workspace from origin/\(repo.defaultBranch) on")
                            NewWorkspaceMenuSections(locations: choices, defaultLocation: def) { loc in
                                Task { await app.createWorkspace(in: repo, location: loc) }
                            }
                        } label: {
                            Image(systemName: "plus").font(.system(size: 12)).foregroundStyle(Theme.text2)
                                .frame(width: 26, height: 26)
                                .contentShape(Rectangle())
                        }
                        .menuStyle(.button)
                        .buttonStyle(.plain)
                        .menuIndicator(.hidden)
                        .fixedSize()
                        .help("New workspace from origin/\(repo.defaultBranch)…")
                    } else {
                        IconButton(
                            symbol: "plus",
                            help: "New workspace from origin/\(repo.defaultBranch): \(app.longLocationName(app.defaultLocation(for: repo)))",
                            size: 12
                        ) {
                            Task { await app.createWorkspace(in: repo) }
                        }
                    }
                }
            }
            .padding(.horizontal, 8)
            .frame(height: 30)
            .background(
                RoundedRectangle(cornerRadius: Theme.rowRadius)
                    .fill(isHome ? Theme.selected : hovering ? Theme.hover : .clear))
            .contentShape(Rectangle())
            .onTapGesture { app.showProject(repo) }
            .onHover { hovering = $0 }
            .help("Open \(repo.title)")

            if !collapsed {
                ForEach(app.activeWorkspaces(in: repo)) { ws in
                    WorkspaceRow(workspace: ws)
                }
                if showArchived {
                    ForEach(app.archivedWorkspaces(in: repo)) { ws in
                        WorkspaceRow(workspace: ws).opacity(0.5)
                    }
                }
            }
        }
        .padding(.bottom, 6)
    }
}

/// The way to the Linear board, above the projects (only once Linear is connected).
private struct BoardRow: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let selected = app.showingBoard && app.settingsRoute == nil
        HoverRow(selected: selected, height: 30, action: { app.showBoard() }) {
            HStack(spacing: 7) {
                LinearIcon(size: 13)
                    .frame(width: 18, height: 18)
                Text("Issues")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(Theme.textSoft)
                Spacer(minLength: 4)
                if let team = app.linear.selectedTeam {
                    Text(team.key).font(.system(size: 10, weight: .medium)).foregroundStyle(Theme.text3)
                }
            }
        }
        .help("Linear issue board (⇧⌘B)")
        .padding(.bottom, 6)
    }
}

struct RepoMonogram: View {
    let name: String
    var body: some View {
        Text(String(name.prefix(1)).uppercased())
            .font(.system(size: 10, weight: .bold))
            .foregroundStyle(.white)
            .frame(width: 18, height: 18)
            .background(RoundedRectangle(cornerRadius: 5).fill(color))
    }
    private var color: Color {
        let palette: [Color] = [.indigo, .teal, .orange, .pink, .blue, .green, .purple, .brown]
        let h = name.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF }
        return palette[h % palette.count]
    }
}

/// How much a sidebar workspace row shows (Settings → Appearance).
enum SidebarDensity: String, CaseIterable, Identifiable {
    /// Two lines: the chat title, then what the worktree is doing right now.
    case comfortable
    /// One line per workspace.
    case compact
    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .comfortable: "Comfortable"
        case .compact: "Compact"
        }
    }
    static let storageKey = "dq.sidebarDensity"
}

struct WorkspaceRow: View {
    @Environment(AppModel.self) private var app
    let workspace: Workspace
    @State private var hovering = false
    @AppStorage(SidebarDensity.storageKey) private var density: SidebarDensity = .comfortable

    private var isArchiving: Bool { app.archiving.contains(workspace.id) }
    private var isRestoring: Bool { app.restoring.contains(workspace.id) }
    private var showsRestore: Bool { hovering && workspace.isArchived && !isRestoring }

    /// Hovering an active, settled workspace swaps its trailing badge for an archive button.
    private var showsArchive: Bool {
        hovering && !isArchiving && !workspace.isArchived && workspace.state != .creating && workspace.state != .settingUp
    }

    var body: some View {
        let model = app.existingModel(for: workspace.id)
        let selected = app.selectedWorkspaceID == workspace.id
        let comfortable = density == .comfortable
        HoverRow(
            selected: selected, height: comfortable ? 50 : 32,
            action: { if !isArchiving { app.selectedWorkspaceID = workspace.id } }
        ) {
            HStack(alignment: comfortable ? .top : .center, spacing: 9) {
                Group {
                    if isArchiving || isRestoring {
                        Spinner(size: 11)
                    } else {
                        WorkspaceGlyph(workspace: workspace, model: model)
                    }
                }
                .frame(width: 16, height: comfortable ? 17 : nil)
                VStack(alignment: .leading, spacing: 2) {
                    titleLine(model)
                    if comfortable { WorkspaceStatusLine(workspace: workspace, model: model, archiving: isArchiving) }
                }
            }
            .padding(.vertical, comfortable ? 7 : 0)
        }
        .opacity(isArchiving ? 0.6 : 1)
        .allowsHitTesting(!isArchiving)
        .overlay(alignment: comfortable ? .topTrailing : .trailing) {
            if showsArchive {
                IconButton(symbol: "archivebox", help: "Archive \(workspace.name)", size: 11.5) {
                    Task { await app.archive(workspace) }
                }
                .padding(.trailing, 4)
                .padding(.top, comfortable ? 3 : 0)
            } else if showsRestore {
                IconButton(symbol: "arrow.uturn.backward", help: "Restore \(workspace.name)", size: 11.5) {
                    Task { await app.restore(workspace) }
                }
                .padding(.trailing, 4)
                .padding(.top, comfortable ? 3 : 0)
            }
        }
        .onHover { hovering = $0 }
        .help("\(workspace.displayTitle) · \(workspace.branch)")
        .contextMenu { WorkspaceContextMenu(workspace: workspace) }
        .padding(.leading, 8)
        .animation(.snappy(duration: 0.2), value: density)
    }

    private func titleLine(_ model: WorkspaceModel?) -> some View {
        HStack(spacing: 6) {
            Text(title(model))
                .font(workspace.hasUnread ? Theme.uiMedium : Theme.ui)
                .foregroundStyle(app.selectedWorkspaceID == workspace.id || workspace.hasUnread ? Theme.text : Theme.textSoft)
                .lineLimit(1)
                .truncationMode(.tail)
            if workspace.isSandbox, !workspace.isArchived { MachineGlyph(workspace: workspace) }
            if let server = workspace.host, server.provider == .server, !workspace.isArchived {
                ServerGlyph(name: server.machineName ?? "Server")
            }
            Spacer(minLength: 6)
            if showsArchive || showsRestore {
                // Reserves room for the button overlaid on top.
                Color.clear.frame(width: 18, height: 16)
            } else if let model, !model.diffFiles.isEmpty {
                DiffCount(additions: model.diffStat.additions, deletions: model.diffStat.deletions)
            } else if workspace.hasUnread {
                Circle().fill(Theme.running).frame(width: 6, height: 6)
            }
        }
    }

    private func title(_ model: WorkspaceModel?) -> String {
        if isRestoring { return density == .comfortable ? workspace.displayTitle : "Restoring \(workspace.name)…" }
        if density == .comfortable, isArchiving || workspace.state == .creating || workspace.state == .settingUp {
            return workspace.name.capitalized
        }
        if isArchiving { return "Archiving \(workspace.name)…" }
        switch workspace.state {
        case .creating:
            if let server = workspace.host, server.provider == .server {
                return "Creating \(workspace.name) on \(server.machineName ?? "Server")…"
            }
            return workspace.isSandbox || workspace.path.hasPrefix("/home/user") ? "Starting \(workspace.name) on boat.dev…" : "Creating \(workspace.name)…"
        case .settingUp: return "Setting up \(workspace.name)…"
        case .failed: return "\(workspace.name) (failed)"
        default:
            return workspace.displayTitle
        }
    }
}

/// The second line of a comfortable sidebar row: what this worktree is doing right now.
/// Colour only where it's a status you act on (needs you, failing checks, failure).
struct WorkspaceStatusLine: View {
    @Environment(AppModel.self) private var app
    let workspace: Workspace
    let model: WorkspaceModel?
    let archiving: Bool

    var body: some View {
        let (text, tone) = status
        HStack(spacing: 5) {
            if tone == .serving {
                Circle().fill(Theme.added).frame(width: 5, height: 5)
            }
            Text(text)
                .lineLimit(1)
                .truncationMode(.tail)
                .contentTransition(.opacity)
        }
        .font(.system(size: 11.5))
        .foregroundStyle(color(tone))
        .shimmering(tone == .live)
        .animation(.easeInOut(duration: 0.2), value: text)
    }

    private enum Tone { case quiet, live, serving, attention, problem }

    private func color(_ tone: Tone) -> Color {
        switch tone {
        case .quiet, .live, .serving: Theme.text3
        case .attention: Theme.warning
        case .problem: Theme.removed
        }
    }

    private var status: (String, Tone) {
        if archiving { return ("Archiving…", .live) }
        if app.restoring.contains(workspace.id) { return (app.creationSteps[workspace.id] ?? "Restoring…", .live) }
        switch workspace.state {
        case .creating, .settingUp:
            return (app.creationSteps[workspace.id] ?? "Setting up…", .live)
        case .failed(let why):
            return (why, .problem)
        case .archived:
            return ("Archived · \(workspace.branch)", .quiet)
        case .ready:
            break
        }
        if model?.needsAttention == true { return ("Waiting for you", .attention) }
        if model?.isAgentRunning == true { return (model?.liveActivity ?? "Working…", .live) }
        if model?.supervisor?.anyRunning == true {
            if let port = model?.openTargets.first?.port { return ("Running · :\(port)", .serving) }
            return ("Running", .serving)
        }
        if let pr = model?.prStatus {
            let n = "PR #\(pr.pr.number)"
            switch pr.pr.state {
            case .merged: return ("\(n) merged", .quiet)
            case .closed: return ("\(n) closed", .quiet)
            case .open:
                switch pr.overall {
                case .failing: return ("\(n) · checks failing", .problem)
                case .pending: return ("\(n) · checks running", .quiet)
                case .passing: return ("\(n) · checks passing", .quiet)
                case .none: return (n, .quiet)
                }
            }
        }
        if workspace.prNumber == nil, workspace.isPushedToTrunk { return ("Pushed to \(workspace.baseBranch)", .quiet) }
        return (workspace.branch, .quiet)
    }
}

/// Branch glyph that doubles as status: spinner while the agent works, hand when it needs you,
/// PR colours once a PR exists.
struct WorkspaceGlyph: View {
    let workspace: Workspace
    let model: WorkspaceModel?

    var body: some View {
        switch workspace.state {
        case .creating, .settingUp:
            Spinner(size: 11)
        case .failed:
            Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 11)).foregroundStyle(Theme.warning)
        case .archived:
            Image(systemName: "archivebox").font(.system(size: 11)).foregroundStyle(Theme.text3)
        case .ready:
            if model?.needsAttention == true {
                Image(systemName: "hand.raised.fill").font(.system(size: 11)).foregroundStyle(Theme.warning)
            } else if model?.isAgentRunning == true {
                Spinner(size: 11)
            } else if workspace.prNumber == nil, workspace.isPushedToTrunk {
                // Pushed straight to the base branch: shown like a merged PR.
                Image(systemName: "arrow.up.to.line")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.merged)
                    .help("Pushed to \(workspace.baseBranch)")
            } else {
                Image(systemName: workspace.prNumber != nil ? "arrow.triangle.pull" : "arrow.triangle.branch")
                    .font(.system(size: 11.5))
                    .foregroundStyle(glyphColor)
            }
        }
    }

    private var glyphColor: Color {
        guard let status = model?.prStatus else {
            return model?.supervisor?.anyRunning == true ? Theme.added : Theme.text2
        }
        if status.pr.state == .merged { return Theme.merged }
        if status.pr.state == .closed { return Theme.text3 }
        switch status.overall {
        case .failing: return Theme.removed
        case .pending: return Theme.warning
        default: return Theme.added
        }
    }
}

private struct SidebarFooter: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        HStack(spacing: 4) {
            Menu {
                Button("Clone from GitHub…  ⌥⌘O") { app.showGitHubPicker = true }
                Button("Add local repository…  ⇧⌘O") { app.promptAddRepository() }
            } label: {
                Image(systemName: "plus.rectangle.on.folder").font(.system(size: 13)).foregroundStyle(Theme.text2)
                    .frame(width: 26, height: 26)
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Add repository")
            UpdateButton(updater: app.updater)
            ClaudeCLIButton(updater: app.claudeCLI)
            ServerStatusDots()
            Spacer(minLength: 4)
            ForEach([ProviderKind.claude, .codex], id: \.self) { p in
                if let u = app.usage[p] { UsageRing(provider: p, usage: u) }
            }
            IconButton(symbol: "gearshape", help: "Settings (⌘,)", active: app.settingsRoute != nil) {
                app.settingsRoute = app.settingsRoute == nil ? .general : nil
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 44)
    }
}

/// One dot per server: green when connected, amber while connecting, red when it can't be reached.
/// Clicking opens Settings → Servers.
private struct ServerStatusDots: View {
    @Environment(AppModel.self) private var app

    private var links: [ServerLink] { app.serverLinks.filter(\.isEnabled) }

    var body: some View {
        if !links.isEmpty {
            Button { app.settingsRoute = .servers } label: {
                HStack(spacing: 5) {
                    ForEach(links, id: \.displayName) { link in
                        Circle().fill(color(link.status)).frame(width: 7, height: 7).help(summary(link))
                    }
                }
                .padding(.horizontal, 6)
                .frame(height: 26)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(links.map(summary).joined(separator: ", "))
        }
    }

    private func color(_ status: ServerLink.Status) -> Color {
        switch status {
        case .connected: Theme.added
        case .starting, .disabled: Theme.warning
        case .unavailable: Theme.removed
        }
    }

    private func summary(_ link: ServerLink) -> String {
        switch link.status {
        case .connected: "\(link.displayName): connected"
        case .starting, .disabled: "\(link.displayName): connecting…"
        case .unavailable(let why): "\(link.displayName): not connected (\(why))"
        }
    }
}

/// Marks a workspace that runs on a remote server.
struct ServerGlyph: View {
    let name: String
    var body: some View {
        Image(systemName: "server.rack")
            .font(.system(size: 10))
            .foregroundStyle(Theme.text3)
            .help("Runs on \(name)")
    }
}

/// Bottom-left pill shown when a newer build is out: icon + the newest release's title (its changelog headline).
/// Clicking opens the list of what's new and the restart button.
private struct UpdateButton: View {
    let updater: Updater
    @State private var showDetails = false
    @State private var hovering = false

    var body: some View {
        if let newest = updater.newest {
            Button { showDetails.toggle() } label: {
                HStack(spacing: 6) {
                    UpdateStatusIcon(phase: updater.phase)
                    Text(newest.title)
                        .font(Theme.smallMedium)
                        .foregroundStyle(Theme.text)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .padding(.leading, 6)
                .padding(.trailing, 9)
                .frame(height: 24)
                .background(Capsule().fill(hovering || showDetails ? Theme.selected : Theme.hover))
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .onHover { hovering = $0 }
            .help(help(newest))
            .popover(isPresented: $showDetails, arrowEdge: .top) { UpdateDetails(updater: updater) }
            .transition(.opacity.combined(with: .scale(scale: 0.9, anchor: .leading)))
        }
    }

    private func help(_ newest: AppRelease) -> String {
        switch updater.phase {
        case .ready: "Build \(newest.build) is ready to install"
        case .failed: "Update failed. Click for details"
        default: "Build \(newest.build) is available"
        }
    }
}

/// Bottom-left pill shown when This Mac's Claude Code is older than the newest release (new models
/// only appear once the CLI knows them). Clicking opens the versions and the Update button.
private struct ClaudeCLIButton: View {
    let updater: ClaudeCLIUpdater
    @State private var showDetails = false
    @State private var hovering = false

    var body: some View {
        if updater.isOffered {
            Button { showDetails.toggle() } label: {
                HStack(spacing: 6) {
                    icon
                    Text(label)
                        .font(Theme.smallMedium)
                        .foregroundStyle(Theme.text)
                        .lineLimit(1)
                }
                .padding(.leading, 6)
                .padding(.trailing, 9)
                .frame(height: 24)
                .background(Capsule().fill(hovering || showDetails ? Theme.selected : Theme.hover))
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .onHover { hovering = $0 }
            .help(help)
            .popover(isPresented: $showDetails, arrowEdge: .top) { ClaudeCLIDetails(updater: updater) }
            .transition(.opacity.combined(with: .scale(scale: 0.9, anchor: .leading)))
        }
    }

    @ViewBuilder private var icon: some View {
        switch updater.phase {
        case .updating:
            Spinner(size: 11)
        case .failed:
            Image(systemName: "exclamationmark.circle.fill").font(.system(size: 12)).foregroundStyle(Theme.warning)
        case .updated:
            Image(systemName: "checkmark.circle.fill").font(.system(size: 12)).foregroundStyle(Theme.running)
        case .idle:
            ProviderIcon(provider: .claude, size: 12)
        }
    }

    private var label: String {
        switch updater.phase {
        case .updating: "Updating Claude Code…"
        case .updated(let v): v.isEmpty ? "Claude Code updated" : "Claude Code \(v)"
        case .failed: "Claude Code update failed"
        case .idle: "Update Claude Code"
        }
    }

    private var help: String {
        switch updater.phase {
        case .updating: "Running claude update"
        case .updated: "Claude chats restart on the new version as they go idle"
        case .failed: "Click for details"
        case .idle: "Claude Code \(updater.latestVersion ?? "") is available"
        }
    }
}

private struct ClaudeCLIDetails: View {
    let updater: ClaudeCLIUpdater

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Claude Code update").font(Theme.uiMedium).foregroundStyle(Theme.text)
                Text(verbatim: versions).font(Theme.small).foregroundStyle(Theme.text3)
            }
            Text("New models only appear once Claude Code knows about them. Updating restarts idle Claude chats on the new version straight away, and busy ones when they finish. Conversations carry on where they left off.")
                .font(Theme.small).foregroundStyle(Theme.text2)
                .fixedSize(horizontal: false, vertical: true)
            if case .failed(let message) = updater.phase {
                Text(message).font(Theme.small).foregroundStyle(Theme.warning)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            Hairline()
            HStack(spacing: 8) {
                Spacer()
                switch updater.phase {
                case .updating:
                    HStack(spacing: 6) {
                        Spinner(size: 11)
                        Text("Updating…").font(Theme.small).foregroundStyle(Theme.text2)
                    }
                    .frame(height: 28)
                case .updated:
                    Text("Updated").font(Theme.small).foregroundStyle(Theme.text2).frame(height: 28)
                case .failed:
                    Button("Dismiss") { updater.dismissError() }.buttonStyle(.softCompact)
                    Button("Try Again") { updater.update() }.buttonStyle(.soft)
                case .idle:
                    Button("Update") { updater.update() }.buttonStyle(.softProminent)
                }
            }
        }
        .padding(14)
        .frame(width: 320)
    }

    private var versions: String {
        let installed = updater.installedVersion ?? "unknown"
        if case .updated(let v) = updater.phase { return "Now on \(v.isEmpty ? installed : v)" }
        guard let latest = updater.latestVersion else { return "You have \(installed)" }
        return "\(latest) · you have \(installed)"
    }
}

private struct UpdateStatusIcon: View {
    let phase: Updater.Phase

    var body: some View {
        switch phase {
        case .checking, .downloading, .installing:
            Spinner(size: 11)
        case .failed:
            Image(systemName: "exclamationmark.circle.fill").font(.system(size: 12)).foregroundStyle(Theme.warning)
        default:
            Image(systemName: "arrow.down.circle.fill").font(.system(size: 12)).foregroundStyle(Theme.running)
        }
    }
}

private struct UpdateDetails: View {
    let updater: Updater

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Update available").font(Theme.uiMedium).foregroundStyle(Theme.text)
                if let newest = updater.newest {
                    Text(verbatim: "Build \(newest.build) · you have build \(updater.currentBuild)")
                        .font(Theme.small).foregroundStyle(Theme.text3)
                }
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(updater.available) { release in
                        VStack(alignment: .leading, spacing: 1) {
                            Text(release.title).font(Theme.ui).foregroundStyle(Theme.text)
                                .fixedSize(horizontal: false, vertical: true)
                            Text(subtitle(release)).font(Theme.tiny).foregroundStyle(Theme.text3)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 220)
            .fixedSize(horizontal: false, vertical: true)

            Hairline()
            footer
        }
        .padding(14)
        .frame(width: 320)
    }

    @ViewBuilder private var footer: some View {
        if case .failed(let message) = updater.phase {
            Text(message).font(Theme.small).foregroundStyle(Theme.warning).fixedSize(horizontal: false, vertical: true)
        }
        HStack(spacing: 8) {
            if let url = updater.newest?.htmlURL {
                Button("Release notes") { NSWorkspace.shared.open(url) }.buttonStyle(.softCompact)
            }
            Spacer()
            switch updater.phase {
            case .ready:
                Button("Restart to Update") { updater.installAndRelaunch() }.buttonStyle(.softProminent)
            case .checking, .downloading:
                progress("Downloading…")
            case .installing:
                progress("Restarting…")
            case .failed, .idle:
                Button("Try Again") { updater.downloadNewest() }.buttonStyle(.soft)
            }
        }
        if case .ready = updater.phase {
            Text("Restarting stops running agents and tasks.").font(Theme.tiny).foregroundStyle(Theme.text3)
        }
    }

    private func progress(_ label: String) -> some View {
        HStack(spacing: 6) {
            Spinner(size: 11)
            Text(label).font(Theme.small).foregroundStyle(Theme.text2)
        }
        .frame(height: 28)
    }

    private func subtitle(_ release: AppRelease) -> String {
        guard let date = release.publishedAt else { return "Build \(release.build)" }
        return "Build \(release.build) · \(date.formatted(.relative(presentation: .named)))"
    }
}

/// Codex-style usage ring for the most-used window. Hover (or click to pin) for every window's details.
struct UsageRing: View {
    let provider: ProviderKind
    let usage: UsageInfo

    @State private var hovering = false
    @State private var showDetails = false
    @State private var pinned = false
    @State private var hoverTask: Task<Void, Never>?

    var body: some View {
        Button {
            pinned.toggle()
            showDetails = pinned
        } label: {
            ZStack {
                Circle().stroke(Theme.hairline, lineWidth: 2.5)
                Circle()
                    .trim(from: 0, to: max(0.02, 1 - usage.usedFraction))
                    .stroke(
                        UsageDetails.tint(usage.usedFraction),
                        style: StrokeStyle(lineWidth: 2.5, lineCap: .round)
                    )
                    .rotationEffect(.degrees(-90))
                ProviderIcon(provider: provider, size: 7)
            }
            .frame(width: 18, height: 18)
            .frame(width: 26, height: 26)
            .background(RoundedRectangle(cornerRadius: 6).fill(hovering || showDetails ? Theme.hover : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { inside in
            hovering = inside
            hoverTask?.cancel()
            guard !pinned else { return }
            hoverTask = Task {
                try? await Task.sleep(for: .milliseconds(inside ? 250 : 150))
                guard !Task.isCancelled else { return }
                showDetails = inside
            }
        }
        .popover(isPresented: $showDetails, arrowEdge: .top) {
            UsageDetails(provider: provider, usage: usage)
        }
        .onChange(of: showDetails) { _, open in if !open { pinned = false } }
        .accessibilityLabel(
            "\(provider.displayName) usage, \(Int(((1 - usage.usedFraction) * 100).rounded())) percent left")
    }
}

/// Per-window breakdown: session, weekly, weekly per-model, with reset times.
private struct UsageDetails: View {
    let provider: ProviderKind
    let usage: UsageInfo

    static func tint(_ used: Double) -> Color {
        used >= 0.9 ? Theme.removed : used > 0.75 ? Theme.warning : Theme.text2
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 7) {
                    ProviderIcon(provider: provider, size: 12)
                    Text("\(provider.displayName) usage").font(Theme.uiMedium).foregroundStyle(Theme.text)
                    Spacer(minLength: 8)
                    if let plan = usage.plan {
                        Text(plan.capitalized).font(Theme.tiny).foregroundStyle(Theme.text3)
                    }
                }

                VStack(alignment: .leading, spacing: 12) {
                    ForEach(usage.windows) { w in row(w, now: context.date) }
                }

                if let note = overageNote {
                    Text(note).font(Theme.tiny).foregroundStyle(usage.usingOverage ? Theme.warning : Theme.text3)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Hairline()
                Text(footer(now: context.date)).font(Theme.tiny).foregroundStyle(Theme.text3)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .frame(width: 280)
    }

    private func row(_ w: RateLimitWindow, now: Date) -> some View {
        let used = UsageInfo.used(w, now: now)
        let pct = Int((used * 100).rounded())
        return VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline) {
                Text(w.label).font(Theme.smallMedium).foregroundStyle(Theme.text)
                if let d = w.duration {
                    Text(d).font(Theme.tiny).foregroundStyle(Theme.text3)
                }
                Spacer(minLength: 8)
                Text("\(pct)% used").font(Theme.monoDigits).foregroundStyle(Self.tint(used))
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Theme.hairline)
                    Capsule().fill(Self.tint(used))
                        .frame(width: max(used > 0 ? 4 : 0, geo.size.width * min(1, used)))
                }
            }
            .frame(height: 5)
            if let reset = resetText(w, now: now) {
                Text(reset).font(Theme.tiny).foregroundStyle(Theme.text3)
            }
        }
    }

    private func resetText(_ w: RateLimitWindow, now: Date) -> String? {
        if w.status == "rejected", let r = w.resetsAt, r > now {
            return "Limit reached · resets \(Self.when(r, now: now))"
        }
        guard let r = w.resetsAt else { return nil }
        if r <= now { return "Reset \(r.formatted(.relative(presentation: .named, unitsStyle: .wide)))" }
        return "Resets \(Self.when(r, now: now))"
    }

    /// "in 3h 12m" for soon, "Fri 09:00" for later in the week.
    static func when(_ date: Date, now: Date) -> String {
        let secs = date.timeIntervalSince(now)
        if secs < 24 * 3600 {
            let mins = max(1, Int(secs / 60))
            let h = mins / 60, m = mins % 60
            return h > 0 ? "in \(h)h \(m)m" : "in \(m)m"
        }
        return date.formatted(.dateTime.weekday(.abbreviated).hour().minute())
            + " (in \(Int((secs / 86400).rounded())) days)"
    }

    private var overageNote: String? {
        if usage.usingOverage { return "Using extra usage — limits reached, now drawing on overage." }
        guard provider == .claude, let status = usage.overageStatus else { return nil }
        if status == "rejected" || status == "disabled" {
            switch usage.overageDisabledReason {
            case "out_of_credits": return "Extra usage unavailable: out of credits."
            case let reason?: return "Extra usage unavailable (\(reason.replacingOccurrences(of: "_", with: " ")))."
            case nil: return "Extra usage unavailable."
            }
        }
        return "Extra usage available once limits are reached."
    }

    private func footer(now: Date) -> String {
        let ago =
            now.timeIntervalSince(usage.updatedAt) < 60
            ? "just now" : usage.updatedAt.formatted(.relative(presentation: .named))
        let partial = provider == .claude ? " Windows appear as \(provider.displayName) reports them." : ""
        return "Updated \(ago), from the last \(provider.displayName) turn.\(partial)"
    }
}

struct WorkspaceContextMenu: View {
    @Environment(AppModel.self) private var app
    let workspace: Workspace

    var body: some View {
        let model = app.model(for: workspace.id)
        Button("New chat tab") { model.newTab() }
        Button("Rename…") { app.renamingWorkspaceID = workspace.id }
        if workspace.serverID != nil {
            // Code lives on the server: nothing to open on this Mac.
        } else if workspace.isSandbox {
            if !workspace.isArchived {
                Button("Open desktop") { app.cloud.openDesktop(workspace) }
                if app.cloud.phase(for: workspace) == .stopped {
                    Button("Start sandbox") { app.cloud.resume(workspace) }
                } else if app.cloud.phase(for: workspace) == .running {
                    Button("Stop sandbox") { app.cloud.stop(workspace) }
                }
            }
            Button("Copy SSH command") { app.cloud.copySSHCommand(workspace) }
        } else {
            Button("Open in editor") { model.openInEditor() }
            Button("Reveal in Finder") { model.revealInFinder() }
        }
        Button("Copy branch name") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(workspace.branch, forType: .string)
        }
        Divider()
        Picker("Ship mode", selection: Binding(
            get: { workspace.shipModeOverride ?? app.repo(workspace.repoID)?.shipMode ?? .pullRequest },
            set: { mode in app.updateWorkspace(workspace.id) { $0.shipModeOverride = mode } }
        )) {
            ForEach(ShipMode.allCases) { Text($0.displayName).tag($0) }
        }
        Divider()
        if workspace.isArchived {
            Button("Restore") { Task { await app.restore(workspace) } }
                .disabled(app.restoring.contains(workspace.id))
            Button("Delete permanently", role: .destructive) { Task { await app.deleteArchived(workspace) } }
                .disabled(app.restoring.contains(workspace.id))
        } else {
            Button("Archive") { Task { await app.archive(workspace) } }
                .disabled(app.archiving.contains(workspace.id))
        }
    }
}

struct ProviderIcon: View {
    let provider: ProviderKind
    var size: CGFloat = 11

    var body: some View {
        Image(systemName: provider == .claude ? "asterisk" : "circle.hexagongrid.fill")
            .font(.system(size: size, weight: .semibold))
            .foregroundStyle(provider == .claude ? Theme.claude : Theme.codex)
    }
}
