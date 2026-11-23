import SwiftUI

/// One logical-point value for every layout gap: the workspace's outer inset
/// and split gutters, and the sidebar's card insets, card spacing and group
/// indent.
enum WorkspacePaneSpacing {
    static let gap: CGFloat = 8
    /// Corner radius of each pane's outline (Bonsplit's `paneCornerRadius`),
    /// and of the terminal, browser and markdown content inside it.
    static let cornerRadius: CGFloat = 8
}

/// Inset the complete pane layout, including its tabs and focus borders.
/// `leading` is zero beside the sidebar, whose cards already stop one gap
/// short of its edge.
struct WorkspacePaneInsets: ViewModifier {
    var background: Color = .clear
    var leading: CGFloat = WorkspacePaneSpacing.gap

    func body(content: Content) -> some View {
        let gap = WorkspacePaneSpacing.gap
        content
            .padding(EdgeInsets(top: gap, leading: leading, bottom: gap, trailing: gap))
            .background {
                // Paint only the gap, so translucent pane backgrounds do not
                // acquire a second layer beneath their existing content.
                GeometryReader { geometry in
                    let bounds = CGRect(origin: .zero, size: geometry.size)
                    Path { path in
                        path.addRect(bounds)
                        path.addRect(CGRect(
                            x: leading,
                            y: gap,
                            width: max(0, bounds.width - leading - gap),
                            height: max(0, bounds.height - 2 * gap)
                        ))
                    }
                    .fill(background, style: FillStyle(eoFill: true))
                }
                .allowsHitTesting(false)
            }
            .ignoresSafeArea(.container, edges: .top)
    }
}

/// One corner radius for the sidebar and its controls: cards, buttons, group
/// headers, drop highlights and the footer. Capsule badges stay capsules.
enum SidebarCornerRadius {
    static let value: CGFloat = 8
}
