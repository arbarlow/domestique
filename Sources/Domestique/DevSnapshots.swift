import AppKit
import SwiftUI

/// Dev tool: `DOMESTIQUE_SNAPSHOT_DIR=/tmp/shots swift run DomestiqueDev` opens each settings page in
/// the real window, saves light and dark PNGs of it, and quits. Renders AppKit-backed controls
/// (pickers, fields, switches) faithfully, unlike ImageRenderer, and needs no screen-recording access.
/// DOMESTIQUE_SNAPSHOT_SCENE=agent-panel shows the right panel's To-dos and Artifacts tabs instead;
/// DOMESTIQUE_SNAPSHOT_SCENE=board (with DOMESTIQUE_LINEAR_DEMO=1) the Linear board and its settings.
@MainActor
enum DevSnapshots {
    static var directory: URL? {
        ProcessInfo.processInfo.environment["DOMESTIQUE_SNAPSHOT_DIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }
    }

    static func run(app: AppModel) {
        guard let dir = directory else { return }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        Task {
            try? await Task.sleep(for: .seconds(2))
            guard let window = NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil }) else { exit(1) }
            window.setContentSize(NSSize(width: 1240, height: 860))
            if ProcessInfo.processInfo.environment["DOMESTIQUE_SNAPSHOT_SCENE"] == "board" {
                await board(app: app, window: window, dir: dir)
                exit(0)
            }
            if ProcessInfo.processInfo.environment["DOMESTIQUE_SNAPSHOT_SCENE"] == "agent-panel" {
                await agentPanel(app: app, window: window, dir: dir)
                exit(0)
            }
            var routes: [(String, SettingsRoute)] = [
                ("general", .general), ("agents", .agents), ("servers", .servers),
            ]
            if let repo = app.repositories.first { routes.append(("repo", .repo(repo.id))) }
            for (appearanceName, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
                NSApp.appearance = NSAppearance(named: appearance)
                for (name, route) in routes {
                    app.settingsRoute = route
                    try? await Task.sleep(for: .seconds(1.2))
                    save(window, to: dir.appending(path: "\(name)-\(appearanceName).png"))
                }
            }
            exit(0)
        }
    }

    /// The Linear board (plain, then with a larger issue open) and Settings → Linear.
    private static func board(app: AppModel, window: NSWindow, dir: URL) async {
        window.setContentSize(NSSize(width: 1480, height: 900))
        for (appearanceName, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            NSApp.appearance = NSAppearance(named: appearance)
            app.linear.selectedIssueID = nil
            app.showBoard()
            try? await Task.sleep(for: .seconds(1.2))
            save(window, to: dir.appending(path: "board-\(appearanceName).png"))
            app.linear.selectedIssueID = app.linear.issues.first { $0.hasChildren }?.id
            try? await Task.sleep(for: .seconds(1.2))
            save(window, to: dir.appending(path: "board-issue-\(appearanceName).png"))
            app.settingsRoute = .linear
            try? await Task.sleep(for: .seconds(1.2))
            save(window, to: dir.appending(path: "linear-settings-\(appearanceName).png"))
        }
    }

    /// The first workspace with a to-do list or artifacts, on each of the right panel's agent tabs.
    private static func agentPanel(app: AppModel, window: NSWindow, dir: URL) async {
        // The server's snapshot arrives after launch.
        for _ in 0..<20 where !app.state.workspaces.contains(where: { !(app.existingModel(for: $0.id)?.todos.isEmpty ?? true) }) {
            try? await Task.sleep(for: .milliseconds(500))
        }
        guard let ws = app.state.workspaces.first(where: { !(app.existingModel(for: $0.id)?.todos.isEmpty ?? true) }) else { exit(2) }
        app.selectedWorkspaceID = ws.id
        let model = app.model(for: ws.id)
        // A chat waiting on a question, if there is one, so its card is on screen too.
        if let link = app.link(for: model.workspace),
            let tab = model.workspace?.tabs.first(where: { link.isSessionAwaiting($0.id) })
        {
            model.selectTab(tab.id)
        }
        for (appearanceName, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            NSApp.appearance = NSAppearance(named: appearance)
            for tab in [PanelTab.todos, .artifacts] {
                model.panelTab = tab
                model.openedFile = nil
                for a in tab == .artifacts ? model.artifacts : [] {
                    model.selectedArtifactID = a.id
                    try? await Task.sleep(for: .seconds(1.5))
                    save(window, to: dir.appending(path: "artifact-\(a.id)-\(appearanceName).png"))
                }
                if tab == .todos {
                    try? await Task.sleep(for: .seconds(1.2))
                    save(window, to: dir.appending(path: "todos-\(appearanceName).png"))
                }
            }
        }
    }

    private static func save(_ window: NSWindow, to url: URL) {
        guard let view = window.contentView?.superview ?? window.contentView,
            let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)
        else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
    }
}
