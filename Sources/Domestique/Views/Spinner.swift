import SwiftUI

/// Pure SwiftUI activity indicator. NSProgressIndicator-backed ProgressViews inside lists/split views
/// can send AppKit into constraint-update loops; this one has no AppKit view at all.
///
/// The angle comes from the clock, not a `repeatForever` animation: that would also capture any layout change
/// landing in the same update (a tool line pushing the row down), leaving the ring sweeping between its old and
/// new positions forever.
struct Spinner: View {
    var size: CGFloat = 12
    var lineWidth: CGFloat? = nil
    @State private var start = Date()

    private static let period: TimeInterval = 0.9

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 60)) { ctx in
            Circle()
                .trim(from: 0.12, to: 0.88)
                .stroke(.secondary, style: StrokeStyle(lineWidth: lineWidth ?? max(1.5, size / 7), lineCap: .round))
                // Not wrapped at 360°, so an animated parent update never spins it backwards.
                .rotationEffect(.degrees(ctx.date.timeIntervalSince(start) / Self.period * 360))
        }
        .frame(width: size, height: size)
    }
}
