import DQCore
import LinearKit
import SwiftUI

/// Settings → Linear: the connection, and what happens in Linear when work starts.
struct LinearSettingsView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        @Bindable var app = app
        let linear = app.linear!
        VStack(alignment: .leading, spacing: 0) {
            PageTitle(
                title: "Linear",
                subtitle: "See your team's issues as a board, move them along, and start a workspace from any of them."
            ) {
                if linear.isConnected {
                    Button { app.showBoard() } label: { Label("Open board", systemImage: "rectangle.split.3x1") }
                        .buttonStyle(.soft)
                        .labelStyle(.titleAndIcon)
                }
            }
            switch linear.connection {
            case .connected(let account):
                ConnectedAccount(linear: linear, account: account)
            case .failed(let why):
                SettingsSection(title: "Account") {
                    SettingsRow(title: "Not connected", subtitle: why) {
                        HStack(spacing: 8) {
                            Button("Try again") { linear.reconnect() }.buttonStyle(.softCompact)
                            Button("Disconnect") { linear.disconnect() }.buttonStyle(.softDestructive)
                        }
                    }
                }
            case .connecting:
                SettingsSection(title: "Account") {
                    SettingsRow(title: "Connecting to Linear…") { Spinner(size: 12) }
                }
            case .disconnected:
                ConnectLinear(linear: linear)
            }
            SettingsSection(
                title: "When a workspace starts from an issue",
                footer: "The workspace's branch is the one Linear suggests for the issue, so Linear's GitHub integration links the pull request and moves the issue on as it's reviewed and merged."
            ) {
                SettingsRow(title: "Move the issue to In Progress", subtitle: "The team's first started state, if it isn't started already") {
                    toggle($app.settings.linear.moveOnStart)
                }
                SettingsRow(title: "Assign it to me", subtitle: "Only when nobody is assigned") {
                    toggle($app.settings.linear.assignOnStart)
                }
                SettingsRow(
                    title: "Send the issue to the agent straight away",
                    subtitle: "Off: the issue waits in the composer for you to read, add to and send"
                ) {
                    toggle($app.settings.linear.sendBriefOnStart)
                }
            }
            if linear.isConnected, !linear.teams.isEmpty, !app.repositories.isEmpty {
                SettingsSection(
                    title: "Repositories",
                    footer: "Where a team's issues start when you press Start. You can always pick another from the button's menu."
                ) {
                    ForEach(linear.teams) { team in
                        SettingsRow(title: team.name, subtitle: team.key) {
                            Picker("", selection: Binding(
                                get: { app.settings.linear.repositoryByTeam[team.id].flatMap { app.repo($0)?.id } },
                                set: { app.settings.linear.repositoryByTeam[team.id] = $0 }
                            )) {
                                Text("Last used").tag(UUID?.none)
                                Divider()
                                ForEach(app.repositories) { Text($0.title).tag(Optional($0.id)) }
                            }
                            .labelsHidden().fixedSize()
                        }
                    }
                }
            }
        }
    }

    private func toggle(_ value: Binding<Bool>) -> some View {
        Toggle("", isOn: value).labelsHidden().toggleStyle(.switch).controlSize(.small)
    }
}

/// Signed in: who, where, and the way out.
private struct ConnectedAccount: View {
    let linear: LinearModel
    let account: LinearAccount

    var body: some View {
        SettingsSection(title: "Account") {
            HStack(spacing: 12) {
                PersonAvatar(user: account.user, size: 32)
                    .overlay(alignment: .bottomTrailing) { LinearTile(size: 14).offset(x: 3, y: 3) }
                VStack(alignment: .leading, spacing: 2) {
                    Text(account.user.name).font(Theme.uiMedium).foregroundStyle(Theme.text)
                    Text(detail).font(Theme.small).foregroundStyle(Theme.text3)
                }
                Spacer(minLength: 12)
                HStack(spacing: 5) {
                    Circle().fill(Theme.added).frame(width: 6, height: 6)
                    Text("Connected").font(Theme.small).foregroundStyle(Theme.text2)
                }
                Button("Disconnect") { linear.disconnect() }.buttonStyle(.softDestructive)
                    .disabled(linear.isDemo)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
        }
    }

    private var detail: String {
        if linear.isDemo { return "\(account.organization.name) · demo data" }
        return "\(account.organization.name) · \(linear.usesOAuth ? "signed in with Linear" : "API key")"
    }
}

/// Not connected. The way in is a personal API key, made as painless as it can be: one button opens
/// Linear's key page, and the key is picked up from the clipboard when you come back.
private struct ConnectLinear: View {
    @Environment(AppModel.self) private var app
    let linear: LinearModel
    @State private var apiKey = ""
    /// Linear's key page is open: watching for a key to be copied.
    @State private var waitingForKey = false
    @State private var connecting = false
    @State private var error: String?

    var body: some View {
        SettingsSection(
            title: "Connect",
            footer: "The key is kept in this Mac's Keychain and only ever sent to Linear. Domestique reads your teams and issues, and writes only to move and assign issues."
        ) {
            HStack(spacing: 14) {
                LinearTile(size: 36)
                VStack(alignment: .leading, spacing: 3) {
                    Text(headline).font(Theme.uiMedium).foregroundStyle(Theme.text)
                    Text(detail)
                        .font(Theme.small)
                        .foregroundStyle(error == nil || waitingForKey || connecting ? Theme.text3 : Theme.removed)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 12)
                if connecting {
                    Spinner(size: 12)
                } else if waitingForKey {
                    HStack(spacing: 8) {
                        Spinner(size: 11)
                        Button("Cancel") { waitingForKey = false }.buttonStyle(.softCompact)
                    }
                } else {
                    Button("Connect Linear…", action: getKey).buttonStyle(.softProminent)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 14)
            SettingsRow(title: "Already have a key?", subtitle: "Paste a personal API key") {
                HStack(spacing: 8) {
                    SecureField("lin_api_…", text: $apiKey)
                        .modifier(FieldStyle())
                        .onSubmit { connect(with: apiKey) }
                    Button("Connect") { connect(with: apiKey) }
                        .buttonStyle(.soft)
                        .disabled(connecting || apiKey.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            if linear.clientID != nil {
                SettingsRow(
                    title: "Sign in with Linear",
                    subtitle: linear.isSigningIn ? "Waiting for you to approve access in the browser…" : "Approve access in your browser instead of using a key"
                ) {
                    if linear.isSigningIn {
                        HStack(spacing: 8) {
                            Spinner(size: 11)
                            Button("Cancel") { linear.cancelSignIn() }.buttonStyle(.softCompact)
                        }
                    } else {
                        Button("Sign in…") { linear.signIn() }.buttonStyle(.soft)
                    }
                }
            }
        }
        // Back from the browser with a key copied: that's the whole hand-over.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            pickUpKey()
        }
        .task(id: waitingForKey) {
            // Also while Domestique stays in front (Linear open beside it).
            while waitingForKey, !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                pickUpKey()
            }
        }
    }

    private var headline: String {
        if connecting { return "Connecting…" }
        return waitingForKey ? "Create a key in Linear, then copy it" : "Connect with a Linear API key"
    }

    private var detail: String {
        if connecting { return "Checking the key with Linear" }
        if waitingForKey {
            return "In the page that just opened, choose New API key, name it Domestique, and copy it. Domestique connects as soon as the key is on the clipboard."
        }
        return error ?? "Opens Linear's API key page. Create a key and copy it: Domestique picks it up from the clipboard, so there's nothing to paste or set up."
    }

    private func getKey() {
        error = nil
        // A key copied before pressing the button counts too.
        if let key = LinearModel.apiKeyOnClipboard() { return connect(with: key) }
        waitingForKey = true
        NSWorkspace.shared.open(LinearModel.apiKeysURL)
    }

    private func pickUpKey() {
        guard waitingForKey, !connecting, let key = LinearModel.apiKeyOnClipboard() else { return }
        NSApp.activate()
        connect(with: key)
    }

    private func connect(with key: String) {
        guard !connecting, !key.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        connecting = true
        waitingForKey = false
        error = nil
        Task {
            do {
                try await linear.connect(apiKey: key)
                apiKey = ""
            } catch {
                self.error = error.localizedDescription
            }
            connecting = false
        }
    }
}
