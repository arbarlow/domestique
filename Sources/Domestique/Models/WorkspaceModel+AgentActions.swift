import DQCore
import Foundation
import GitHubKit
import GitKit
import ProcessKit
import ServerKit

/// ClientActions: what an agent asks of this workspace through its Domestique tools (server
/// `internal/tools`) that only the app can do. The run dock and pull request state live here, not
/// on the server, so the server relays these and shows our answer to the agent as the tool result.
extension WorkspaceModel {
    struct ActionResult {
        var text: String
        var isError = false
        static func error(_ text: String) -> ActionResult { ActionResult(text: text, isError: true) }
    }

    func perform(_ action: Proto_ClientAction) async -> ActionResult {
        let args = (try? JSONSerialization.jsonObject(with: Data(action.argumentsJson.utf8))) as? [String: Any] ?? [:]
        let str = { (key: String) -> String? in
            (args[key] as? String).flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
        }
        switch action.kind {
        case "run.status": return await runStatus()
        case "run.start": return await runStart(str("task"))
        case "run.stop": return await runStop(str("task"))
        case "run.restart": return await runRestart(str("task"))
        case "run.logs": return runLogs(str("task") ?? "", lines: (args["lines"] as? Int) ?? 200)
        case "git.status": return await gitStatusReport()
        case "ship.instructions": return shipInstructions(str("kind") ?? "")
        case "ship.link_pr": return linkPullRequest(str("url") ?? "")
        case "ship.merge": return await mergeForAgent(method: str("method"), whenReady: args["when_ready"] as? Bool ?? false)
        case "ship.ci_failures": return await ciFailures()
        case "notify":
            guard let message = str("message") else { return .error("message is required") }
            if app.selectedWorkspaceID != id { app.updateWorkspace(id) { $0.hasUnread = true } }
            let title = str("title") ?? workspace.map { app.repo($0.repoID)?.title ?? $0.name } ?? "Domestique"
            Notifier.post(title: title, body: message)
            return ActionResult(text: "Notification sent.")
        default:
            return .error("This version of Domestique doesn't know how to do \(action.kind). The app may need updating.")
        }
    }

    // MARK: run dock

    /// The supervisor, once the config has loaded (cloud workspaces read it over SSH).
    private func readySupervisor() async -> TaskSupervisor? {
        if supervisor == nil { await loadConfigAsync() }
        return supervisor
    }

    private var noTasks: ActionResult {
        .error(
            "This workspace has no run tasks: there's no domestique.toml with [[task]] entries. You can add one at the repository root (tasks with a name, command and kind = \"service\" or \"oneshot\"; services should listen on $DOMESTIQUE_PORT).")
    }

    /// A task by id, or by name for agents that use what the dock shows.
    private func findTask(_ key: String, in sup: TaskSupervisor) -> TaskRun? {
        if let run = sup.task(key) { return run }
        return sup.runs.first { $0.name.caseInsensitiveCompare(key) == .orderedSame }
    }

    private func unknownTask(_ key: String, _ sup: TaskSupervisor) -> ActionResult {
        .error("There's no task \"\(key)\". Tasks: \(sup.runs.map(\.id).joined(separator: ", ")).")
    }

    private func describe(_ run: TaskRun) -> String {
        var line = "- \(run.id)"
        if run.name != run.id { line += " (\(run.name))" }
        line += " [\(run.kind.rawValue)] \(run.state.label)"
        if let code = run.exitCode, !run.state.isActive { line += ", exit \(code)" }
        if !run.ports.isEmpty {
            let urls = run.ports.map { port in "http://\(portHost):\(localPort(for: port) ?? port)" }
            line += ", listening on \(urls.joined(separator: ", "))"
        }
        if let err = run.spawnError { line += ", couldn't start: \(err)" }
        line += "\n  command: \(run.command)"
        return line
    }

    private func runStatus() async -> ActionResult {
        guard let sup = await readySupervisor(), !sup.runs.isEmpty else { return noTasks }
        var out: [String] = []
        if let ws = workspace {
            out.append("This workspace's ports: \(ws.portBase)-\(ws.portBase + 9) ($DOMESTIQUE_PORT=\(ws.portBase)).")
        }
        if let stack = config?.stacks.first {
            let state = sup.isStackRunning(stack.id) ? "running" : "stopped"
            out.append("Default stack \"\(stack.name)\": \(stack.tasks.joined(separator: ", ")) (\(state)).")
        }
        out.append("Tasks:")
        out += sup.runs.map(describe)
        if let setup = sup.setupRun { out.append("Setup script: \(setup.state.label)") }
        return ActionResult(text: out.joined(separator: "\n"))
    }

    private func showRunDock() {
        dockTab = .run
        dockExpanded = true
    }

    /// Lets a service get going, then reports it: state, ports and the last lines it printed.
    private func settle(_ runs: [TaskRun], verb: String) async -> ActionResult {
        let services = runs.filter { $0.kind == .service }
        let oneshots = runs.filter { $0.kind == .oneshot }
        var out: [String] = []
        // A one-shot (tests, a build) is worth waiting for; its result is the answer.
        for run in oneshots {
            let ok = await run.waitUntilFinished()
            out.append("\(run.id) \(ok ? "passed" : "failed")\(run.exitCode.map { " (exit \($0))" } ?? ""). Last lines:\n\(run.tail(60))")
        }
        if !services.isEmpty {
            for _ in 0..<20 {
                try? await Task.sleep(for: .milliseconds(250))
                if services.allSatisfy({ $0.state == .ready || !$0.ports.isEmpty || !$0.state.isActive }) { break }
            }
            for run in services {
                out.append("\(verb) \(describe(run).dropFirst(2))\nLast lines:\n\(run.tail(20))")
            }
        }
        let failed = runs.contains { !$0.state.isActive && ($0.exitCode ?? 0) != 0 } || runs.contains { $0.spawnError != nil }
        return ActionResult(text: out.joined(separator: "\n\n"), isError: failed)
    }

    private func defaultRuns(_ sup: TaskSupervisor) -> [TaskRun] {
        if let stack = config?.stacks.first { return stack.tasks.compactMap { sup.task($0) } }
        return sup.runs.first { $0.kind == .service }.map { [$0] } ?? []
    }

    private func runStart(_ key: String?) async -> ActionResult {
        guard let sup = await readySupervisor(), !sup.runs.isEmpty else { return noTasks }
        showRunDock()
        if let key {
            guard let run = findTask(key, in: sup) else { return unknownTask(key, sup) }
            if run.state.isActive, run.kind == .service {
                return ActionResult(text: "\(run.id) is already running. Use run_restart to restart it.\n\(describe(run))")
            }
            run.start()
            return await settle([run], verb: "Started")
        }
        let runs = defaultRuns(sup)
        guard !runs.isEmpty else { return .error("There's no default stack or service task to start; name a task.") }
        if let stack = config?.stacks.first {
            if !sup.isStackRunning(stack.id) { sup.startStack(stack.id) }
        } else {
            for run in runs where !run.state.isActive { run.start() }
        }
        return await settle(runs, verb: "Started")
    }

    private func runStop(_ key: String?) async -> ActionResult {
        guard let sup = await readySupervisor(), !sup.runs.isEmpty else { return noTasks }
        if let key {
            guard let run = findTask(key, in: sup) else { return unknownTask(key, sup) }
            run.stop()
            _ = await run.waitUntilFinished()
            return ActionResult(text: "Stopped \(run.id).")
        }
        let active = sup.runs.filter(\.state.isActive)
        sup.stopAll()
        for run in active { _ = await run.waitUntilFinished() }
        return ActionResult(text: active.isEmpty ? "Nothing was running." : "Stopped \(active.map(\.id).joined(separator: ", ")).")
    }

    private func runRestart(_ key: String?) async -> ActionResult {
        guard let sup = await readySupervisor(), !sup.runs.isEmpty else { return noTasks }
        showRunDock()
        if let key {
            guard let run = findTask(key, in: sup) else { return unknownTask(key, sup) }
            await restart([run])
            return await settle([run], verb: "Restarted")
        }
        let active = sup.runs.filter { $0.state.isActive && $0.kind == .service }
        if active.isEmpty { return await runStart(nil) }
        await restart(active)
        return await settle(active, verb: "Restarted")
    }

    /// TaskRun.restart stops, waits for the exit, then starts: wait for the new process so the report
    /// isn't about the old one.
    private func restart(_ runs: [TaskRun]) async {
        let before = runs.map(\.startedAt)
        for run in runs { run.restart() }
        for _ in 0..<40 {
            if zip(runs, before).allSatisfy({ $0.startedAt != $1 }) { return }
            try? await Task.sleep(for: .milliseconds(150))
        }
    }

    private func runLogs(_ key: String, lines: Int) -> ActionResult {
        guard let sup = supervisor else { return noTasks }
        let n = min(max(lines, 1), 2000)
        let run: TaskRun? = key.lowercased() == "setup" ? sup.setupRun : findTask(key, in: sup)
        guard let run else { return unknownTask(key, sup) }
        let tail = run.tail(n)
        return ActionResult(text: "\(run.id): \(run.state.label)\n\n\(tail.isEmpty ? "(no output yet)" : tail)")
    }

    // MARK: git and shipping

    private func gitStatusReport() async -> ActionResult {
        guard let ws = workspace else { return .error("This workspace isn't open in Domestique.") }
        let base = "origin/\(ws.baseBranch)"
        var out: [String] = []
        let mode = shipMode == .trunk ? "push straight to \(self.base) (no pull request)" : "open a pull request against \(self.base)"
        out.append("Branch \(ws.branch), based on \(base). This workspace ships by: \(mode).")
        if let ab = try? await Git.aheadBehind(path: ws.path, base: base, host: host) {
            out.append("\(ab.ahead) commit\(ab.ahead == 1 ? "" : "s") ahead of \(base), \(ab.behind) behind.")
        }
        if let status = try? await Git.status(path: ws.path, host: host) {
            if status.isEmpty {
                out.append("Working tree clean.")
            } else {
                let files = status.prefix(30).map { "  \(statusLetter($0.kind)) \($0.path)" }
                out.append("Uncommitted changes in \(status.count) file\(status.count == 1 ? "" : "s"):\n" + files.joined(separator: "\n"))
            }
        }
        if let r = try? await host.run("git", ["rev-list", "--count", "@{upstream}..HEAD"], cwd: ws.path, check: false), r.succeeded {
            out.append("Unpushed commits: \(r.stdout.trimmingCharacters(in: .whitespacesAndNewlines)).")
        } else {
            out.append("The branch hasn't been pushed yet.")
        }
        if shipMode == .pullRequest {
            if slug == nil {
                out.append("The repository has no GitHub remote, so there's no pull request.")
            } else if let s = await refreshPRNow() {
                out.append(pullRequestSummary(s))
            } else if let err = prError {
                out.append("Couldn't read the pull request: \(err)")
            } else {
                out.append("No pull request for this branch yet.")
            }
        } else if isPushedToTrunk {
            out.append("This work has already been pushed to \(self.base).")
        }
        refreshGitState()
        out.append("Domestique's next step for the user: \(nextStepLabel).")
        return ActionResult(text: out.joined(separator: "\n"))
    }

    private func pullRequestSummary(_ s: PullRequestStatus) -> String {
        var lines = ["Pull request #\(s.pr.number) (\(s.pr.state.rawValue)\(s.pr.isDraft ? ", draft" : "")): \(s.pr.url)"]
        let failing = s.failingChecks.map(\.name)
        let pending = s.checks.filter(\.isPending).count
        switch s.overall {
        case .none: lines.append("Checks: none reported.")
        case .passing: lines.append("Checks: all \(s.checks.count) passing.")
        case .pending: lines.append("Checks: \(pending) of \(s.checks.count) still running.")
        case .failing: lines.append("Checks failing: \(failing.joined(separator: ", ")). Call ci_failures for their logs.")
        }
        if let review = s.reviewDecision { lines.append("Review: \(review.lowercased().replacingOccurrences(of: "_", with: " ")).") }
        lines.append("Merge state: \(s.mergeStateStatus.lowercased())\(s.mergeable == .conflicting ? " (conflicts with \(base))" : "").")
        if s.autoMergeEnabled || mergeWhenReady != nil { lines.append("It will merge automatically when ready.") }
        return lines.joined(separator: "\n")
    }

    private var nextStepLabel: String {
        switch primaryShipAction {
        case .createPR: "create a pull request"
        case .commitAndPush: "commit and push"
        case .merge: "merge"
        case .mergeWhenReady: "merge when ready"
        case .waitingToMerge: "waiting to merge"
        case .fixCI: "fix CI"
        case .updateBranch: "update the branch"
        case .resolveConflicts: "resolve conflicts"
        case .needsReview: "get a review"
        case .pushToTrunk: "push to \(base)"
        case .archive: "archive the workspace (nothing left to ship)"
        case .none: "nothing"
        }
    }

    private func shipInstructions(_ raw: String) -> ActionResult {
        guard let ws = workspace else { return .error("This workspace isn't open in Domestique.") }
        let kind: ShipPromptKind
        switch raw {
        case "create_pr": kind = .createPR
        case "push": kind = .push
        case "trunk": kind = .trunk
        default: return .error("kind must be create_pr, push or trunk")
        }
        if kind == .trunk, shipMode == .pullRequest {
            return .error("This workspace ships with pull requests, not straight to \(base). Use kind create_pr (or push if the PR exists).")
        }
        if kind != .trunk, shipMode == .trunk {
            return .error("This workspace ships straight to \(base), without a pull request. Use kind trunk.")
        }
        // The panel shows the agent at work, and links the result when the turn ends.
        shipMessage = nil
        switch kind {
        case .createPR:
            agentShip = .createPR
            recordGhMergeBase()
            watchForPullRequest()
        case .push: agentShip = .updatePR
        case .trunk: agentShip = .trunk
        }
        let checks = (config?.trunkGate ?? []).compactMap { config?.task($0)?.command }
        let ctx = ShipPromptContext(base: base, branch: ws.branch, prNumber: prStatus?.pr.number, checks: checks)
        var text = app.settings.shipPrompt(kind, ctx)
        if kind == .createPR { text += "\n\nWhen the pull request is open, call link_pull_request with its URL." }
        return ActionResult(text: text)
    }

    private func linkPullRequest(_ url: String) -> ActionResult {
        guard let slug else { return .error("This repository has no GitHub remote.") }
        let pattern = "https://github\\.com/\(NSRegularExpression.escapedPattern(for: slug))/pull/(\\d+)"
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
            let m = re.firstMatch(in: url, range: NSRange(url.startIndex..., in: url)),
            let numRange = Range(m.range(at: 1), in: url), let number = Int(url[numRange])
        else { return .error("That isn't a pull request URL for \(slug) (expected https://github.com/\(slug)/pull/N).") }
        app.updateWorkspace(id) {
            $0.prNumber = number
            $0.prURL = "https://github.com/\(slug)/pull/\(number)"
        }
        refreshPR()
        return ActionResult(text: "Linked pull request #\(number). Domestique will track its checks.")
    }

    private func mergeForAgent(method raw: String?, whenReady: Bool) async -> ActionResult {
        guard shipMode == .pullRequest else { return .error("This workspace ships straight to \(base); there's no pull request to merge.") }
        guard let status = await refreshPRNow() else { return .error("There's no pull request for this branch.") }
        guard status.pr.state == .open else { return .error("Pull request #\(status.pr.number) is already \(status.pr.state.rawValue).") }
        let method = raw.flatMap(MergeMethod.init(rawValue:)) ?? .squash
        if whenReady {
            await requestMergeWhenReady(method: method)
            return ActionResult(text: shipMessage ?? "Pull request #\(status.pr.number) will merge when it's ready.")
        }
        await merge(method: method)
        if let msg = shipMessage { return .error(msg) }
        return ActionResult(text: "Merged pull request #\(status.pr.number) (\(method.rawValue)).")
    }

    private func ciFailures() async -> ActionResult {
        guard let slug else { return .error("This repository has no GitHub remote.") }
        guard let status = await refreshPRNow() else { return .error("There's no pull request for this branch, so no checks.") }
        guard !status.failingChecks.isEmpty else {
            return ActionResult(text: "No failing checks on #\(status.pr.number) (\(status.overall.rawValue)).")
        }
        do {
            return ActionResult(text: try await GitHubClient.shared.failedCheckLogs(slug: slug, status: status))
        } catch {
            return .error("Couldn't fetch the failing logs: \(error.localizedDescription)")
        }
    }
}
