import Foundation

/// Turning issues into work: the branch to do it on and the brief the agent starts from.
public enum LinearWork {
    /// The branch for work on `issue`: the name Linear suggests (so its GitHub integration links the
    /// pull request and moves the issue along), or `<prefix>/<identifier>-<title>` when it has none.
    public static func branchName(for issue: LinearIssue, prefix: String) -> String {
        let suggested = issue.branchName.trimmingCharacters(in: .whitespaces)
        if !suggested.isEmpty { return suggested }
        let name = [issue.identifier.lowercased(), slug(issue.title)].filter { !$0.isEmpty }.joined(separator: "-")
        let prefix = prefix.trimmingCharacters(in: .whitespaces)
        return prefix.isEmpty ? name : "\(prefix)/\(name)"
    }

    /// `name`, or `name-2`, `name-3`… when it's already in use.
    public static func uniqueBranch(_ name: String, taken: Set<String>) -> String {
        guard taken.contains(name) else { return name }
        var n = 2
        while taken.contains("\(name)-\(n)") { n += 1 }
        return "\(name)-\(n)"
    }

    /// "Fix the Login page (again)!" → "fix-the-login-page-again", capped so branch names stay readable.
    public static func slug(_ title: String, maxLength: Int = 48) -> String {
        let folded = title.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased()
        var out = ""
        for scalar in folded.unicodeScalars {
            if scalar.isASCII, CharacterSet.alphanumerics.contains(scalar) {
                out.unicodeScalars.append(scalar)
            } else if !out.hasSuffix("-") && !out.isEmpty {
                out.append("-")
            }
        }
        if out.count > maxLength {
            out = String(out.prefix(maxLength))
            // Cut at a word, not mid-way through one.
            if let dash = out.lastIndex(of: "-"), out.distance(from: out.startIndex, to: dash) > maxLength / 2 {
                out = String(out[..<dash])
            }
        }
        return out.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
    }

    /// Issue identifiers mentioned in a branch name, upper-cased: "alex/eng-123-fix-login" → ["ENG-123"].
    /// Lets a workspace made elsewhere (another Mac, Linear's "copy branch name") still find its issue.
    public static func identifiers(in branch: String) -> [String] {
        let pattern = /(?:^|[^A-Za-z0-9])([A-Za-z][A-Za-z0-9]{0,9})-([0-9]{1,7})(?![0-9])/
        var found: [String] = []
        for match in branch.matches(of: pattern) {
            let id = "\(match.1.uppercased())-\(match.2)"
            if !found.contains(id) { found.append(id) }
        }
        return found
    }

    /// The first message for a workspace started from `issue`. `subIssues` are the ones to do in the
    /// same workspace (all of them, for a grouped start), each with its own description when known.
    public static func brief(for issue: LinearIssue, subIssues: [LinearIssue] = []) -> String {
        var lines = ["Work on Linear issue \(issue.identifier): \(issue.title)"]
        if !issue.url.isEmpty { lines.append(issue.url) }
        if let parent = issue.parent {
            lines.append("It is a sub-issue of \(parent.identifier): \(parent.title)")
        }
        if let description = issue.description?.trimmingCharacters(in: .whitespacesAndNewlines), !description.isEmpty {
            lines += ["", description]
        }
        if !subIssues.isEmpty {
            lines += ["", "Do these sub-issues together in this workspace, one commit each where that makes sense:"]
            for sub in subIssues {
                lines += ["", "## \(sub.identifier): \(sub.title)"]
                if let description = sub.description?.trimmingCharacters(in: .whitespacesAndNewlines), !description.isEmpty {
                    lines.append(description)
                }
            }
        } else if issue.hasChildren {
            // Started on its own: say what else exists so the agent knows the scope.
            let open = issue.children.filter { $0.state?.kind.isOpen != false }
            if !open.isEmpty {
                lines += ["", "Its open sub-issues, for context:"]
                lines += open.map { "- \($0.identifier): \($0.title)" }
            }
        }
        return lines.joined(separator: "\n")
    }
}
