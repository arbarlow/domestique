import DQCore
import Foundation
import Observation
import ServerKit

/// Watches the Claude Code CLI on This Mac's server and offers to update it when a newer release is
/// out. New models only show up once the CLI knows them, so an outdated `claude` is why a just-released
/// model is missing from the picker.
///
/// Updating runs `claude update` on the server. The server then restarts its Claude agents on the new
/// version: idle chats right away, busy ones when their turn finishes. Transcripts are kept, and the
/// next message resumes the same conversation.
@MainActor
@Observable
final class ClaudeCLIUpdater {
    enum Phase: Equatable {
        case idle
        case updating
        /// Just updated to this version; shown briefly before the prompt goes away.
        case updated(String)
        case failed(String)
    }

    private static let checkInterval: Duration = .seconds(4 * 60 * 60)
    /// Coming back to the app re-checks at most this often.
    private static let staleAfter: TimeInterval = 60 * 60

    private(set) var phase: Phase = .idle
    private(set) var cli: Proto_AgentCli?
    private(set) var lastChecked: Date?

    @ObservationIgnored private unowned let app: AppModel
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var checking = false

    init(app: AppModel) { self.app = app }

    /// Whether to show the prompt: a newer release, or an update in flight or just finished.
    var isOffered: Bool {
        switch phase {
        case .updating, .updated, .failed: true
        case .idle: cli?.updateAvailable == true
        }
    }

    var installedVersion: String? { cli.flatMap { $0.installedVersion.isEmpty ? nil : $0.installedVersion } }
    var latestVersion: String? { cli.flatMap { $0.latestVersion.isEmpty ? nil : $0.latestVersion } }

    func start() {
        guard loop == nil else { return }
        loop = Task { [weak self] in
            try? await Task.sleep(for: .seconds(15))  // don't compete with launch work
            while !Task.isCancelled {
                await self?.check()
                try? await Task.sleep(for: Self.checkInterval)
            }
        }
    }

    /// On returning to the app: check again if the last answer is old.
    func checkIfStale() {
        guard let lastChecked, Date().timeIntervalSince(lastChecked) > Self.staleAfter else { return }
        Task { await check() }
    }

    func check(refresh: Bool = false) async {
        guard !checking, phase != .updating, let link = app.server, link.isEnabled else { return }
        checking = true
        defer { checking = false }
        do {
            let clis = try await link.ready().agentCLIs(refresh: refresh)
            lastChecked = Date()
            cli = clis.first { $0.provider == .claude }
            if let cli {
                Trace.log("claude cli: installed \(cli.installedVersion), latest \(cli.latestVersion) \(cli.error)")
            }
        } catch {
            // Offline, or an older server without the command: no prompt, nothing to nag about.
            Trace.log("claude cli: check failed: \(error)")
        }
    }

    func update() {
        guard phase != .updating, let link = app.server else { return }
        phase = .updating
        Task {
            do {
                let clis = try await link.ready().updateAgentCLI(.claude)
                cli = clis.first { $0.provider == .claude }
                lastChecked = Date()
                let version = cli?.installedVersion ?? ""
                phase = .updated(version)
                // The new CLI may offer models the old one didn't (that's usually why you update).
                app.reloadModels(for: .claude)
                try? await Task.sleep(for: .seconds(6))
                if case .updated = phase { phase = .idle }
            } catch {
                phase = .failed(error.localizedDescription)
            }
        }
    }

    func dismissError() {
        if case .failed = phase { phase = .idle }
    }
}
