import SwiftUI

/// Glass surface from the boards: a 24 pt blur over a translucent
/// rgba(38,40,46,.72) fill. Works for capsules, circles and rounded cards.
struct VesperGlassBackground<S: Shape>: View {
    let shape: S

    var body: some View {
        ZStack {
            shape.fill(.ultraThinMaterial)
            shape.fill(VesperTheme.glassFill)
        }
    }
}

extension View {
    /// Places the Vesper glass surface behind this view in the given shape.
    func vesperGlass<S: Shape>(in shape: S) -> some View {
        background { VesperGlassBackground(shape: shape) }
    }
}

#Preview("Glass capsule") {
    ZStack {
        LinearGradient(
            colors: [VesperTheme.surfaceElevated, .black, VesperTheme.accent.opacity(0.25)],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
        Text("Glass capsule")
            .font(VesperFont.navLabel)
            .foregroundStyle(.white)
            .padding(.horizontal, 20)
            .frame(height: 44)
            .vesperGlass(in: Capsule(style: .continuous))
    }
    .frame(width: 320, height: 140)
}
