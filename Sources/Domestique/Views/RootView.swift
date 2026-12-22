import DQCore
import SwiftUI

/// Three columns, Codex/Conductor style: sidebar | conversation | right panel.
/// Custom HStack + drag handles instead of NavigationSplitView/inspector: full control over chrome,
/// and no NSSplitView constraint negotiation.
struct RootView: View {
    @Environment(AppModel.self) private var app
    @AppStorage("dq.sidebarWidth") private var sidebarWidth: Double = 260
    @AppStorage("dq.rightWidth") private var rightWidth: Double = 540

    var body: some View {
        @Bindable var app = app
        let model = app.selectedWorkspaceModel
        GeometryReader { geo in
            HStack(spacing: 0) {
                if app.sidebarVisible {
                    SidebarView()
                        .frame(width: sidebarWidth)
                        .transition(.move(edge: .leading))
                    ResizeHandle(axis: .horizontal) { dx in
                        sidebarWidth = min(420, max(200, sidebarWidth + dx))
                    }
                }
                Group {
                    if let route = app.settingsRoute {
                        SettingsPage(route: route)
                    } else if app.showingBoard {
                        IssueBoardView()
                    } else if let model {
                        WorkspaceDetailView(model: model)
                            .id(model.id)
                    } else if let repo = app.selectedRepo {
                        ProjectHomeView(repo: repo)
                            .id(repo.id)
                    } else {
                        WelcomeView()
                    }
                }
                .frame(minWidth: 380, maxWidth: .infinity, maxHeight: .infinity)
                .background(Theme.canvas)

                if app.rightPanelVisible, app.settingsRoute == nil, !app.showingBoard, let model {
                    ResizeHandle(axis: .horizontal) { dx in
                        let maxW = max(360, geo.size.width - (app.sidebarVisible ? sidebarWidth : 0) - 420)
                        rightWidth = min(maxW, max(340, rightWidth - dx))
                    }
                    RightPanelView(model: model)
                        .id(model.id)
                        .frame(width: clampedRight(total: geo.size.width))
                        .transition(.move(edge: .trailing))
                }
            }
        }
        .background(Theme.canvas)
        .background(WindowChrome())
        .ignoresSafeArea()
        .animation(.snappy(duration: 0.22), value: app.sidebarVisible)
        .animation(.snappy(duration: 0.22), value: app.rightPanelVisible)
        .animation(.snappy(duration: 0.18), value: app.settingsRoute)
        .animation(.snappy(duration: 0.18), value: app.showingBoard)
        .sheet(isPresented: $app.showGitHubPicker) { GitHubRepoPicker() }
        .sheet(item: $app.pullRequestPickerRepo) { repo in PullRequestPicker(repo: repo) }
        .sheet(item: Binding(
            get: { app.renamingWorkspaceID.flatMap { app.workspace($0) } },
            set: { app.renamingWorkspaceID = $0?.id }
        )) { ws in RenameWorkspaceSheet(workspace: ws) }
        .overlay(alignment: .bottom) {
            if let toast = app.toast {
                ToastView(text: toast)
                    .padding(.bottom, 18)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.snappy(duration: 0.2), value: app.toast)
        .overlay {
            if app.showQuickOpen {
                ZStack(alignment: .top) {
                    // Dims the whole window, title bar included, so the palette is the only thing in focus.
                    Color.black.opacity(0.14)
                        .ignoresSafeArea()
                        .contentShape(Rectangle())
                        .onTapGesture { app.showQuickOpen = false }
                    QuickOpenView()
                        .padding(.top, 96)
                        .transition(.scale(scale: 0.98, anchor: .top).combined(with: .opacity))
                }
                .ignoresSafeArea()
                .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.12), value: app.showQuickOpen)
        .alert(item: $app.alert) { alert in
            Alert(title: Text(alert.title), message: Text(alert.message))
        }
    }

    private func clampedRight(total: CGFloat) -> CGFloat {
        let available = total - (app.sidebarVisible ? sidebarWidth : 0) - 380
        return max(300, min(rightWidth, available))
    }
}

enum DebugFlags {
    static let flags = Set((ProcessInfo.processInfo.environment["DQ_DEBUG"] ?? "").split(separator: ",").map(String.init))
    static func has(_ f: String) -> Bool { flags.contains(f) }
}
