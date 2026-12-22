import SwiftUI

/// Linear's logomark (the striped disc), as a vector shape so it scales and takes any colour: grey in
/// chrome, white on a brand-coloured tile. Shown wherever something is, or goes to, Linear.
struct LinearMark: Shape {
    /// Linear's brand indigo.
    static let brand = Color(red: 0x5E / 255, green: 0x6A / 255, blue: 0xD2 / 255)

    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: p(rect, 0.12025, 0.17417))
        path.addCurve(to: p(rect, 0.49958, 0.00000), control1: p(rect, 0.21519, 0.06350), control2: p(rect, 0.35377, -0.00012))
        path.addCurve(to: p(rect, 1.00000, 0.50038), control1: p(rect, 0.77600, 0.00000), control2: p(rect, 1.00000, 0.22400))
        path.addCurve(to: p(rect, 0.82583, 0.87975), control1: p(rect, 1.00000, 0.65204), control2: p(rect, 0.93250, 0.78800))
        path.addLine(to: p(rect, 0.12029, 0.17417))
        path.closeSubpath()
        path.move(to: p(rect, 0.07571, 0.23442))
        path.addLine(to: p(rect, 0.76554, 0.92425))
        path.addCurve(to: p(rect, 0.69679, 0.96033), control1: p(rect, 0.74371, 0.93800), control2: p(rect, 0.72075, 0.95008))
        path.addLine(to: p(rect, 0.03963, 0.30321))
        path.addCurve(to: p(rect, 0.07571, 0.23446), control1: p(rect, 0.04992, 0.27925), control2: p(rect, 0.06200, 0.25629))
        path.closeSubpath()
        path.move(to: p(rect, 0.01342, 0.38179))
        path.addLine(to: p(rect, 0.61821, 0.98658))
        path.addCurve(to: p(rect, 0.52675, 1.00000), control1: p(rect, 0.58862, 0.99375), control2: p(rect, 0.55808, 0.99833))
        path.addLine(to: p(rect, 0.00000, 0.47325))
        path.addCurve(to: p(rect, 0.01342, 0.38179), control1: p(rect, 0.00164, 0.44242), control2: p(rect, 0.00613, 0.41180))
        path.closeSubpath()
        path.move(to: p(rect, 0.00633, 0.58437))
        path.addLine(to: p(rect, 0.41562, 0.99371))
        path.addCurve(to: p(rect, 0.00629, 0.58438), control1: p(rect, 0.20616, 0.95792), control2: p(rect, 0.04208, 0.79384))
        path.closeSubpath()
        return path
    }

    /// A point in the artwork's unit square, fitted to the centre of `rect`.
    private func p(_ rect: CGRect, _ x: CGFloat, _ y: CGFloat) -> CGPoint {
        let side = min(rect.width, rect.height)
        return CGPoint(x: rect.midX + (x - 0.5) * side, y: rect.midY + (y - 0.5) * side)
    }
}

/// The mark at icon size, in the text colour around it unless told otherwise.
struct LinearIcon: View {
    var size: CGFloat = 13
    var color: Color = Theme.text2

    var body: some View {
        LinearMark().fill(color).frame(width: size, height: size).accessibilityHidden(true)
    }
}

/// The mark in white on Linear's indigo, for Settings lists and account rows.
struct LinearTile: View {
    var size: CGFloat = 18

    var body: some View {
        LinearMark()
            .fill(.white)
            .padding(size * 0.2)
            .frame(width: size, height: size)
            .background(LinearMark.brand.gradient, in: RoundedRectangle(cornerRadius: size * 0.27, style: .continuous))
            .accessibilityHidden(true)
    }
}
