import SwiftUI

/// One logical-point value for the workspace's outer inset and split gutters.
enum WorkspacePaneSpacing {
    static let gap: CGFloat = 6
}

/// Inset the complete pane layout, including its tabs and focus borders.
struct WorkspacePaneInsets: ViewModifier {
    var background: Color = .clear

    func body(content: Content) -> some View {
        content
            .padding(WorkspacePaneSpacing.gap)
            .background {
                // Paint only the gap, so translucent pane backgrounds do not
                // acquire a second layer beneath their existing content.
                GeometryReader { geometry in
                    let bounds = CGRect(origin: .zero, size: geometry.size)
                    Path { path in
                        path.addRect(bounds)
                        path.addRect(bounds.insetBy(
                            dx: WorkspacePaneSpacing.gap,
                            dy: WorkspacePaneSpacing.gap
                        ))
                    }
                    .fill(background, style: FillStyle(eoFill: true))
                }
                .allowsHitTesting(false)
            }
            .ignoresSafeArea(.container, edges: .top)
    }
}
