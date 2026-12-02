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
