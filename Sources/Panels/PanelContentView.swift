import SwiftUI
import Foundation
import Bonsplit

/// View that renders the appropriate panel view based on panel type
struct PanelContentView: View {
    @ObservedObject var workspace: Workspace
    @Environment(\.bonsplitPaneTopCorners) private var paneTopCorners
    let panel: any Panel
    let paneId: PaneID
    let isFocused: Bool
    let isSelectedInPane: Bool
    let isVisibleInUI: Bool
    let portalPriority: Int
    let isSplit: Bool
    let appearance: PanelAppearance
    let hasUnreadNotification: Bool
    let onFocus: () -> Void
    let onRequestPanelFocus: () -> Void
    let onTriggerFlash: () -> Void

    var body: some View {
        // No surface title bar: the tab carries the title, and the mailbox
        // envelope lives among the pane's tab controls. Its drawer hangs from
        // here, under the tab bar.
        VStack(spacing: 0) {
            MailboxDrawerAnchor(panelId: panel.id, isVisibleInUI: isVisibleInUI)
            contentView
        }
    }

    @ViewBuilder
    private var contentView: some View {
        switch panel.panelType {
        case .terminal:
            if let terminalPanel = panel as? TerminalPanel {
                GremlinPaneHost(panel: terminalPanel, visible: isVisibleInUI, focused: isFocused,
                                actionBorderColor: Color(nsColor: PanelFocusBorder.color(workspace: workspace, focused: false)),
                                requestFocus: onRequestPanelFocus) { terminalVisible in
                    TerminalPanelView(
                        panel: terminalPanel,
                        paneInteractionRuntime: workspace.paneInteractionRuntime,
                        areaId: paneId.id,
                        drawsPortalTopFrameEdge: true,
                        isFocused: isFocused && terminalVisible,
                        isVisibleInUI: terminalVisible,
                        portalPriority: portalPriority,
                        isSplit: isSplit,
                        appearance: appearance,
                        hasUnreadNotification: hasUnreadNotification,
                        onFocus: onFocus,
                        onTriggerFlash: onTriggerFlash
                    )
                }
            }
        case .browser:
            if let browserPanel = panel as? BrowserPanel {
                BrowserPanelView(
                    panel: browserPanel,
                    paneInteractionRuntime: workspace.paneInteractionRuntime,
                    paneId: paneId,
                    isFocused: isFocused,
                    isVisibleInUI: isVisibleInUI,
                    portalPriority: portalPriority,
                    onRequestPanelFocus: onRequestPanelFocus
                )
            }
        case .gizmo:
            if let chat = panel as? GizmoChatPanel {
                GizmoChatView(panel: chat, focused: isFocused,
                              actionBorderColor: Color(nsColor: PanelFocusBorder.color(workspace: workspace, focused: false)),
                              requestFocus: onRequestPanelFocus)
                    // The same rounded border as a terminal pane.
                    .clipShape(paneShape)
                    .overlay {
                        if !WorkspaceFrame.isDrawn {
                            GizmoChatFocusBorder(panel: chat, workspace: workspace, areaId: paneId.id)
                        }
                    }
            }
        case .markdown:
            if let markdownPanel = panel as? MarkdownPanel {
                MarkdownPanelView(
                    panel: markdownPanel,
                    isFocused: isFocused,
                    isVisibleInUI: isVisibleInUI,
                    portalPriority: portalPriority,
                    onRequestPanelFocus: onRequestPanelFocus,
                    paneInteractionRuntime: workspace.paneInteractionRuntime
                )
                // Content stays inside the border's rounded corners.
                .clipShape(paneShape)
                .overlay {
                    if !WorkspaceFrame.isDrawn {
                        MarkdownPanelFocusBorder(panel: markdownPanel, workspace: workspace, areaId: paneId.id)
                    }
                }
            }
        }
    }

    /// The pane's rounded outline, inside which SwiftUI panels clip their content.
    private var paneShape: UnevenRoundedRectangle {
        UnevenRoundedRectangle(
            topLeadingRadius: paneTopCorners.leading ? WorkspacePaneSpacing.cornerRadius : 0,
            bottomLeadingRadius: WorkspacePaneSpacing.cornerRadius,
            bottomTrailingRadius: WorkspacePaneSpacing.cornerRadius,
            topTrailingRadius: paneTopCorners.trailing ? WorkspacePaneSpacing.cornerRadius : 0,
            style: .circular
        )
    }
}

/// The Gizmo chat panel's border, flashing with the panel.
private struct GizmoChatFocusBorder: View {
    @ObservedObject var panel: GizmoChatPanel
    let workspace: Workspace
    let areaId: UUID

    var body: some View {
        PanelFocusBorderOverlay(workspace: workspace, areaId: areaId, flashToken: panel.focusFlashToken)
    }
}
