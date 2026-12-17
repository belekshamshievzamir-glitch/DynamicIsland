import SwiftUI

/// Форма выреза: плоский верх, плавные «ушки» по краям сверху и скруглённый низ.
struct NotchShape: Shape {
    var topFlare: CGFloat
    var bottomRadius: CGFloat

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(topFlare, bottomRadius) }
        set { topFlare = newValue.first; bottomRadius = newValue.second }
    }

    func path(in rect: CGRect) -> Path {
        let w = rect.width, h = rect.height
        let t = topFlare
        let r = min(bottomRadius, (w - 2 * t) / 2, h - t)
        var p = Path()
        p.move(to: CGPoint(x: 0, y: 0))
        p.addQuadCurve(to: CGPoint(x: t, y: t), control: CGPoint(x: t, y: 0))
        p.addLine(to: CGPoint(x: t, y: h - r))
        p.addQuadCurve(to: CGPoint(x: t + r, y: h), control: CGPoint(x: t, y: h))
        p.addLine(to: CGPoint(x: w - t - r, y: h))
        p.addQuadCurve(to: CGPoint(x: w - t, y: h - r), control: CGPoint(x: w - t, y: h))
        p.addLine(to: CGPoint(x: w - t, y: t))
        p.addQuadCurve(to: CGPoint(x: w, y: 0), control: CGPoint(x: w - t, y: 0))
        p.closeSubpath()
        return p
    }
}
