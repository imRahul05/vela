import SwiftUI

private struct CapsuleChip: ViewModifier {
    let fill: Color
    let h: CGFloat
    let v: CGFloat

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, h)
            .padding(.vertical, v)
            .background(fill, in: Capsule())
            .contentShape(Capsule())
    }
}

extension View {
    /// Padded capsule fill that is also the hit-test shape (shared by pill-style buttons).
    func capsuleChip(_ fill: Color, h: CGFloat, v: CGFloat) -> some View {
        modifier(CapsuleChip(fill: fill, h: h, v: v))
    }
}

private struct ShapeChip<S: Shape>: ViewModifier {
    let fill: Color
    let shape: S
    let h: CGFloat
    let v: CGFloat

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, h)
            .padding(.vertical, v)
            .background(fill, in: shape)
    }
}

extension View {
    /// Padded capsule fill (no custom hit shape).
    func capsuleFill(_ fill: Color, h: CGFloat, v: CGFloat) -> some View {
        modifier(ShapeChip(fill: fill, shape: Capsule(), h: h, v: v))
    }

    /// Padded continuous rounded-rectangle fill.
    func roundedFill(_ fill: Color, radius: CGFloat, h: CGFloat, v: CGFloat) -> some View {
        modifier(ShapeChip(fill: fill, shape: RoundedRectangle(cornerRadius: radius, style: .continuous), h: h, v: v))
    }
}
