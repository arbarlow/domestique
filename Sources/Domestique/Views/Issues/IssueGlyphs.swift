import LinearKit
import SwiftUI

/// A workflow state drawn the way Linear draws it: dashed ring for backlog, open ring for to-do, a
/// ring filling up while work is in progress, a filled tick when it's done. This is the one place
/// the board uses colour, because it is the status.
struct IssueStateIcon: View {
    let kind: LinearWorkflowState.Kind
    var colorHex: String = ""
    /// How far through the team's started states (0…1).
    var progress: Double = 0.5
    var size: CGFloat = 14

    init(state: LinearWorkflowState, team: LinearTeam? = nil, size: CGFloat = 14) {
        kind = state.kind
        colorHex = state.colorHex
        progress = team?.progress(of: state) ?? 0.5
        self.size = size
    }

    var body: some View {
        let line = max(1.25, size / 9)
        ZStack {
            switch kind {
            case .triage:
                Circle().strokeBorder(tint, style: StrokeStyle(lineWidth: line, dash: [1.5, 2.5]))
                Circle().fill(tint).frame(width: size * 0.3, height: size * 0.3)
            case .backlog:
                Circle().strokeBorder(tint, style: StrokeStyle(lineWidth: line, lineCap: .round, dash: [2, 2.6]))
            case .unstarted:
                Circle().strokeBorder(tint, lineWidth: line)
            case .started:
                Circle().strokeBorder(tint, lineWidth: line)
                Pie(fraction: progress).fill(tint).padding(line + 1.5)
            case .completed:
                Circle().fill(tint)
                Image(systemName: "checkmark")
                    .font(.system(size: size * 0.5, weight: .bold))
                    .foregroundStyle(.white)
            case .canceled:
                Circle().fill(tint)
                Image(systemName: "xmark")
                    .font(.system(size: size * 0.46, weight: .bold))
                    .foregroundStyle(.white)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    private var tint: Color {
        switch kind {
        // Linear's own greys for these are too faint on a white canvas.
        case .backlog: Theme.text3
        case .unstarted: Theme.text2
        case .canceled: Theme.text3
        case .triage: Theme.warning
        case .started, .completed: Color(hex: colorHex) ?? Theme.running
        }
    }

    private struct Pie: Shape {
        let fraction: Double

        func path(in rect: CGRect) -> Path {
            var path = Path()
            let center = CGPoint(x: rect.midX, y: rect.midY)
            path.move(to: center)
            path.addArc(
                center: center, radius: min(rect.width, rect.height) / 2, startAngle: .degrees(-90),
                endAngle: .degrees(-90 + 360 * min(1, max(0.08, fraction))), clockwise: false)
            path.closeSubpath()
            return path
        }
    }
}

/// Linear's priority marks: an alert square for urgent, three bars for high / medium / low, a dash for none.
struct PriorityIcon: View {
    let priority: Int
    var size: CGFloat = 14

    var body: some View {
        Group {
            switch priority {
            case 1:
                RoundedRectangle(cornerRadius: size * 0.22)
                    .fill(Theme.warning)
                    .overlay {
                        Image(systemName: "exclamationmark")
                            .font(.system(size: size * 0.6, weight: .bold))
                            .foregroundStyle(.white)
                    }
            case 2, 3, 4:
                HStack(alignment: .bottom, spacing: size * 0.11) {
                    ForEach(0..<3, id: \.self) { bar in
                        RoundedRectangle(cornerRadius: 0.75)
                            .fill(bar < 5 - priority ? Theme.text2 : Theme.text3.opacity(0.45))
                            .frame(width: size * 0.2, height: size * (0.36 + 0.24 * Double(bar)))
                    }
                }
            default:
                HStack(spacing: size * 0.11) {
                    ForEach(0..<3, id: \.self) { _ in
                        RoundedRectangle(cornerRadius: 0.75).fill(Theme.text3.opacity(0.7))
                            .frame(width: size * 0.2, height: 1.5)
                    }
                }
            }
        }
        .frame(width: size, height: size)
        .help(label)
        .accessibilityLabel(label)
    }

    private var label: String {
        switch priority {
        case 1: "Urgent"
        case 2: "High priority"
        case 3: "Medium priority"
        case 4: "Low priority"
        default: "No priority"
        }
    }
}

/// A person's picture, or their initials on a quiet disc. `nil` draws the "nobody yet" ring.
struct PersonAvatar: View {
    let user: LinearUser?
    var size: CGFloat = 18

    var body: some View {
        Group {
            if let user {
                AsyncImage(url: user.avatarURL.flatMap(URL.init(string:))) { phase in
                    if let image = phase.image {
                        image.resizable().interpolation(.high).scaledToFill()
                    } else {
                        Text(user.initials)
                            .font(.system(size: size * 0.42, weight: .semibold))
                            .foregroundStyle(Theme.text2)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(Theme.selected)
                    }
                }
                .clipShape(Circle())
                .help(user.name)
            } else {
                Circle()
                    .strokeBorder(Theme.text3, style: StrokeStyle(lineWidth: 1, dash: [2, 2]))
                    .overlay {
                        Image(systemName: "person.fill").font(.system(size: size * 0.45)).foregroundStyle(Theme.text3)
                    }
                    .help("Unassigned")
            }
        }
        .frame(width: size, height: size)
        .accessibilityLabel(user?.name ?? "Unassigned")
    }
}

/// A label as Linear shows it: its colour as a dot, its name in grey.
struct IssueLabelChip: View {
    let label: LinearLabel

    var body: some View {
        HStack(spacing: 4) {
            Circle().fill(Color(hex: label.colorHex) ?? Theme.text3).frame(width: 6, height: 6)
            Text(label.name).lineLimit(1)
        }
        .font(Theme.tiny)
        .foregroundStyle(Theme.text2)
        .padding(.horizontal, 6)
        .frame(height: 18)
        .overlay(Capsule().strokeBorder(Theme.hairline, lineWidth: 1))
    }
}

/// A small ring showing how many sub-issues are finished.
struct SubIssueProgress: View {
    let done: Int
    let total: Int
    var size: CGFloat = 12

    var body: some View {
        ZStack {
            Circle().stroke(Theme.hairline, lineWidth: 2)
            Circle()
                .trim(from: 0, to: total == 0 ? 0 : Double(done) / Double(total))
                .stroke(done == total ? Theme.added : Theme.text2, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .frame(width: size, height: size)
        .accessibilityLabel("\(done) of \(total) sub-issues done")
    }
}
