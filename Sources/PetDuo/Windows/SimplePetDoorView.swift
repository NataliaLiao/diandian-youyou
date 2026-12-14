import SwiftUI

/// Minimal arched wooden door that appears beside the pet ONLY during visit/return crossing.
/// Strictly NO glow, NO sparkles, NO flash.
public struct SimplePetDoorView: View {
    @ObservedObject public var coordinator: PetCoordinator

    public init(coordinator: PetCoordinator) {
        self.coordinator = coordinator
    }

    private var leafAngle: Double {
        -Double(coordinator.doorOpenProgress) * 76.0
    }

    public var body: some View {
        ZStack(alignment: .bottom) {
            // Subtle floor contact shadow
            Ellipse()
                .fill(Color.black.opacity(0.16))
                .frame(width: 52, height: 8)
                .offset(y: 2)

            // Outer warm timber frame
            ArchDoorShape()
                .fill(
                    LinearGradient(
                        colors: [
                            Color(red: 0.57, green: 0.39, blue: 0.25),
                            Color(red: 0.45, green: 0.29, blue: 0.18)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .frame(width: 52, height: 64)
                .overlay(
                    ArchDoorShape()
                        .stroke(Color(red: 0.34, green: 0.21, blue: 0.13), lineWidth: 1.5)
                )

            // Dark cozy interior doorway recess
            ArchDoorShape()
                .fill(Color(red: 0.19, green: 0.13, blue: 0.10))
                .frame(width: 42, height: 57)

            // Hinged wooden door leaf
            ArchDoorShape()
                .fill(
                    LinearGradient(
                        colors: [
                            Color(red: 0.72, green: 0.52, blue: 0.34),
                            Color(red: 0.59, green: 0.40, blue: 0.25)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .overlay(
                    VStack(spacing: 5) {
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .stroke(Color(red: 0.48, green: 0.31, blue: 0.19).opacity(0.55), lineWidth: 1)
                            .frame(width: 24, height: 18)
                        RoundedRectangle(cornerRadius: 2, style: .continuous)
                            .stroke(Color(red: 0.48, green: 0.31, blue: 0.19).opacity(0.55), lineWidth: 1)
                            .frame(width: 24, height: 18)
                    }
                    .padding(.top, 8)
                )
                .overlay(alignment: .trailing) {
                    // Small brass door knob
                    Circle()
                        .fill(Color(red: 0.90, green: 0.76, blue: 0.44))
                        .frame(width: 5, height: 5)
                        .padding(.trailing, 5)
                        .offset(y: 4)
                }
                .frame(width: 42, height: 57)
                .rotation3DEffect(
                    .degrees(leafAngle),
                    axis: (x: 0, y: 1, z: 0),
                    anchor: .leading,
                    perspective: 0.45
                )
                .animation(.easeInOut(duration: 0.26), value: coordinator.doorOpenProgress)

            // Minimal wooden sill
            RoundedRectangle(cornerRadius: 2, style: .continuous)
                .fill(Color(red: 0.42, green: 0.27, blue: 0.17))
                .frame(width: 58, height: 5)
        }
        .frame(width: 68, height: 78)
        .background(Color.clear)
    }
}

private struct ArchDoorShape: Shape {
    func path(in rect: CGRect) -> Path {
        let radius = rect.width / 2
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + radius))
        path.addArc(
            center: CGPoint(x: rect.midX, y: rect.minY + radius),
            radius: radius,
            startAngle: .degrees(180),
            endAngle: .degrees(0),
            clockwise: false
        )
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        path.closeSubpath()
        return path
    }
}
