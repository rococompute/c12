import AppKit
import SwiftUI
import Bonsplit

/// Rendering depends only on immutable values. Callbacks must resolve the current
/// group by ID when invoked; they must not capture member arrays or old pin state.
struct WorkspaceGroupHeaderView: View, Equatable {
    let group: WorkspaceGroup
    let summary: WorkspaceGroupHeaderSummary
    let isActive: Bool
    var scale: CGFloat = 1
    var horizontalPadding: CGFloat = 8
    var colorScheme: ColorScheme = .light
    var palette: [WorkspaceColorEntry] = WorkspaceColorSettings.defaultPalette
    let onToggleCollapse: (UUID) -> Void
    let onFocus: (UUID) -> Void
    let onRename: (UUID, String) throws -> Void
    let onSetColor: (UUID, String?) throws -> Void
    let onSetIcon: (UUID, String?) throws -> Void
    let onTogglePin: (UUID) -> Void
    let onUngroup: (UUID) -> Void
    let onDelete: (UUID) -> Void

    @State private var editor: Editor?
    @State private var editorFocusTarget: WorkspaceGroupEditorFocusTarget?
    @State private var actionError: String?

    private enum Editor: String, Identifiable {
        case name, icon, error
        var id: String { rawValue }
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.group == rhs.group && lhs.summary == rhs.summary
            && lhs.isActive == rhs.isActive && lhs.scale == rhs.scale
            && lhs.horizontalPadding == rhs.horizontalPadding
            && lhs.colorScheme == rhs.colorScheme && lhs.palette == rhs.palette
    }

    static func height(scale: CGFloat = 1) -> CGFloat { 32 * scale }

    /// Panels asking for something: flagged plus waiting (c12's title badge).
    private var attentionCount: Int { summary.flaggedCount + summary.waitingCount }

    private var summaryLabel: String {
        String(localized: "workspaceGroup.accessibility.summary",
               defaultValue: "\(group.name): \(summary.memberCount) workspaces, \(summary.flaggedCount) flagged panels, \(summary.waitingCount) waiting panels, \(summary.unreadCount) unread notifications")
    }

    private var collapseLabel: String {
        group.isCollapsed
            ? String(localized: "workspaceGroup.expand", defaultValue: "Expand group")
            : String(localized: "workspaceGroup.collapse", defaultValue: "Collapse group")
    }

    private var deletionHelp: String {
        String(localized: "workspaceGroup.deleteHelp", defaultValue: "Remove the group and keep all member workspaces running, ungrouped.")
    }

    var body: some View {
        // c12: one row; the attention counts live in the title badge.
        VStack(spacing: 0) {
            HStack(spacing: 5 * scale) {
                Button { onToggleCollapse(group.id) } label: {
                    Image(c12Symbol: group.isCollapsed ? "chevron.right" : "chevron.down")
                        .font(.c12(size: 10 * scale, weight: .semibold))
                        .frame(width: 20 * scale, height: 24 * scale)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(collapseLabel))
                .accessibilityValue(Text(verbatim: group.name))
                .help(collapseLabel)

                // c12: the group icon in outline (folder by default), uncoloured.
                Image(c12Symbol: workspaceGroupOutlinedSymbolName(group.icon))
                    .font(.c12(size: 13 * scale))
                    .foregroundColor(.secondary)
                    .frame(width: 18 * scale, height: 24 * scale)
                    .accessibilityHidden(true)

                Button { onFocus(group.id) } label: {
                    // c12: "name [K]", K a blue badge of panels asking for
                    // something (flagged plus waiting), hidden at zero. The
                    // name truncates first.
                    HStack(spacing: 5 * scale) {
                        Text(verbatim: group.name)
                            .font(.c12(size: 13 * scale, weight: isActive ? .semibold : .medium))
                            .lineLimit(1)
                            .truncationMode(.tail)
                        C12AttentionBadge(count: attentionCount, fontSize: 10 * scale, height: 16 * scale)
                        Spacer(minLength: 0)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .frame(height: 24 * scale)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(summaryLabel))
                .accessibilityHint(Text(summary.memberCount == 0
                    ? String(localized: "workspaceGroup.accessibility.empty", defaultValue: "Empty group. Add a workspace to focus it.")
                    : String(localized: "workspaceGroup.accessibility.focus", defaultValue: "Focus a workspace in this group.")))
                .help(group.name)

                Image(c12Symbol: "pin.fill")
                    .font(.c12(size: 9 * scale))
                    .foregroundColor(.secondary)
                    .opacity(group.isPinned ? 1 : 0)
                    .frame(width: 12 * scale, height: 24 * scale)
                    .accessibilityHidden(!group.isPinned)
                    .accessibilityLabel(Text(String(localized: "workspaceGroup.pinned", defaultValue: "Pinned group")))

                Menu { menuContent } label: {
                    Image(c12Symbol: "ellipsis")
                        .frame(width: 22 * scale, height: 24 * scale)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .accessibilityLabel(Text(String(localized: "workspaceGroup.actions", defaultValue: "Group actions")))
                .accessibilityValue(Text(verbatim: group.name))
                .help(String(localized: "workspaceGroup.actions", defaultValue: "Group actions"))
            }
        }
        // Narrow single-column sidebars must keep the header's outer gutter;
        // the title row must not widen the entire workspace stack.
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        .clipped()
        .padding(.horizontal, horizontalPadding)
        .padding(.vertical, 4 * scale)
        .frame(height: Self.height(scale: scale))
        .background(RoundedRectangle(cornerRadius: SidebarCornerRadius.value * scale)
            .fill(isActive ? Color.accentColor.opacity(colorScheme == .dark ? 0.20 : 0.12) : Color.clear))
        // Semantic text needs an opaque matching surface even when the sidebar
        // material or terminal theme behind it remains dark in Light appearance.
        .background(Color(nsColor: .controlBackgroundColor),
                    in: RoundedRectangle(cornerRadius: SidebarCornerRadius.value * scale))
        .contentShape(Rectangle())
        .contextMenu { menuContent }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("workspace-group-header-\(group.id.uuidString)")
        .popover(item: $editor, arrowEdge: .trailing) { editor in
            switch editor {
            case .name:
                WorkspaceGroupNameEditor(
                    initialName: group.name,
                    title: String(localized: "workspaceGroup.rename", defaultValue: "Rename Group"),
                    submitTitle: String(localized: "workspaceGroup.save", defaultValue: "Save"),
                    focusTarget: editorFocusTarget,
                    onSubmit: { try onRename(group.id, $0) },
                    onDismiss: { self.editor = nil }
                )
            case .icon:
                WorkspaceGroupIconEditor(initialIcon: group.icon, focusTarget: editorFocusTarget,
                                         onSubmit: { try onSetIcon(group.id, $0) },
                                         onDismiss: { self.editor = nil })
            case .error:
                VStack(alignment: .leading, spacing: 12) {
                    Text(verbatim: actionError ?? "")
                        .fixedSize(horizontal: false, vertical: true)
                    Button(String(localized: "workspaceGroup.dismiss", defaultValue: "Dismiss")) { self.editor = nil }
                        .keyboardShortcut(.cancelAction)
                }
                .padding(16)
                .frame(width: 280)
                .onExitCommand { self.editor = nil }
                .onDisappear { editorFocusTarget?.restore() }
            }
        }
    }

    @ViewBuilder
    private var menuContent: some View {
        Button(String(localized: "workspaceGroup.rename", defaultValue: "Rename Group")) { beginEditing(.name) }
        Menu(String(localized: "workspaceGroup.color", defaultValue: "Color")) {
            Button(String(localized: "workspaceGroup.clearColor", defaultValue: "Clear Color")) {
                applyColor(nil)
            }
            Divider()
            ForEach(palette) { entry in
                Button { applyColor(entry.hex) } label: {
                    Label {
                        Text(verbatim: WorkspaceColorSettings.localizedColorName(entry.name))
                    } icon: {
                        Image(nsImage: colorSwatch(entry.hex))
                    }
                }
            }
        }
        Button(String(localized: "workspaceGroup.icon", defaultValue: "Icon…")) { beginEditing(.icon) }
        Button(group.isPinned
               ? String(localized: "workspaceGroup.unpin", defaultValue: "Unpin Group")
               : String(localized: "workspaceGroup.pin", defaultValue: "Pin Group")) { onTogglePin(group.id) }
        Divider()
        Button(String(localized: "workspaceGroup.ungroup", defaultValue: "Ungroup")) { onUngroup(group.id) }
            .help(deletionHelp)
            .accessibilityHint(Text(deletionHelp))
        Button(String(localized: "workspaceGroup.delete", defaultValue: "Delete Group")) { onDelete(group.id) }
            .help(deletionHelp)
            .accessibilityHint(Text(deletionHelp))
    }

    private func beginEditing(_ target: Editor) {
        editorFocusTarget = WorkspaceGroupEditorFocusTarget.capture()
        editor = target
    }

    private func applyColor(_ value: String?) {
        do { try onSetColor(group.id, value) }
        catch {
            actionError = error.localizedDescription
            beginEditing(.error)
        }
    }

    private func colorSwatch(_ hex: String) -> NSImage {
        let color = NSColor(hex: hex) ?? .gray
        return NSImage(size: NSSize(width: 12, height: 12), flipped: false) { rect in
            color.setFill()
            NSBezierPath(ovalIn: rect.insetBy(dx: 1, dy: 1)).fill()
            return true
        }
    }
}

/// Weak native focus bookmark, local to an editor. Restoring never activates a
/// window, and a responder removed while editing is never reattached.
final class WorkspaceGroupEditorFocusTarget {
    private weak var window: NSWindow?
    private weak var responder: NSResponder?

    private init(window: NSWindow, responder: NSResponder?) {
        self.window = window
        self.responder = responder
    }

    static func capture() -> WorkspaceGroupEditorFocusTarget? {
        guard let window = NSApp.keyWindow else { return nil }
        return WorkspaceGroupEditorFocusTarget(window: window, responder: window.firstResponder)
    }

    func restore() {
        // Wait for the popover's window to relinquish key status. This never
        // raises a window that the operator switched away from while editing.
        DispatchQueue.main.async { [weak window = self.window, weak responder = self.responder] in
            guard let window, window.isKeyWindow, let responder else { return }
            if let view = responder as? NSView, view.window !== window { return }
            window.makeFirstResponder(responder)
        }
    }
}

/// Parent presents this in a popover for New Group or the header uses it to rename.
/// Capture focusTarget in the opening button callback when possible. onSubmit
/// throws to keep errors in the editor, and onDismiss only closes the popover.
struct WorkspaceGroupNameEditor: View {
    let initialName: String
    let title: String
    let submitTitle: String
    var focusTarget: WorkspaceGroupEditorFocusTarget? = nil
    let onSubmit: (String) throws -> Void
    let onDismiss: () -> Void

    @State private var draft = ""
    @State private var errorMessage: String?
    @State private var capturedFocus: WorkspaceGroupEditorFocusTarget?
    @FocusState private var fieldFocused: Bool

    private var trimmed: String { draft.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(verbatim: title).font(.c12(.headline))
            TextField(String(localized: "workspaceGroup.name", defaultValue: "Group name"), text: $draft)
                .textFieldStyle(.roundedBorder)
                .focused($fieldFocused)
                .onSubmit { submit() }
            Text(verbatim: errorMessage ?? " ")
                .foregroundColor(.red)
                .font(.c12(.caption))
                .frame(height: 36, alignment: .topLeading)
                .accessibilityHidden(errorMessage == nil)
            HStack {
                Button(String(localized: "workspaceGroup.cancel", defaultValue: "Cancel"), action: onDismiss)
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button(submitTitle) { submit() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(trimmed.isEmpty)
            }
        }
        .padding(16)
        .frame(width: 290)
        .onAppear {
            capturedFocus = focusTarget ?? WorkspaceGroupEditorFocusTarget.capture()
            draft = initialName
            fieldFocused = false
        }
        .task {
            // Menu-driven popovers can appear before their field is attached.
            // Request focus after the presentation transaction, and abandon the
            // request if the operator dismisses the editor first.
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                DispatchQueue.main.async { continuation.resume() }
            }
            guard !Task.isCancelled else { return }
            fieldFocused = true
        }
        .onExitCommand(perform: onDismiss)
        .onDisappear {
            // SwiftUI may reuse the popover state on the next presentation.
            // Reset so onAppear requests a fresh field-focus transition.
            fieldFocused = false
            capturedFocus?.restore()
        }
    }

    private func submit() {
        guard !trimmed.isEmpty else { return }
        do {
            try onSubmit(trimmed)
            onDismiss()
        } catch { errorMessage = error.localizedDescription }
    }
}

private struct WorkspaceGroupIconEditor: View {
    let initialIcon: String?
    let focusTarget: WorkspaceGroupEditorFocusTarget?
    let onSubmit: (String?) throws -> Void
    let onDismiss: () -> Void

    @State private var draft = ""
    @State private var errorMessage: String?
    @FocusState private var fieldFocused: Bool

    private var trimmed: String { draft.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var valid: Bool {
        trimmed.isEmpty || NSImage(systemSymbolName: trimmed, accessibilityDescription: nil) != nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(String(localized: "workspaceGroup.iconTitle", defaultValue: "Group Icon")).font(.c12(.headline))
            HStack {
                Image(c12Symbol: workspaceGroupSymbolName(trimmed)).frame(width: 24, height: 24)
                    .accessibilityHidden(true)
                TextField(String(localized: "workspaceGroup.iconName", defaultValue: "SF Symbol name"), text: $draft)
                    .textFieldStyle(.roundedBorder)
                    .focused($fieldFocused)
                    .onSubmit { submit() }
            }
            Text(verbatim: errorMessage ?? (valid ? " " : String(localized: "workspaceGroup.invalidIcon", defaultValue: "Enter a valid SF Symbol name.")))
                .foregroundColor(.red)
                .font(.c12(.caption))
                .frame(height: 36, alignment: .topLeading)
                .accessibilityHidden(errorMessage == nil && valid)
            HStack {
                Button(String(localized: "workspaceGroup.cancel", defaultValue: "Cancel"), action: onDismiss)
                    .keyboardShortcut(.cancelAction)
                Button(String(localized: "workspaceGroup.clearIcon", defaultValue: "Clear Icon")) {
                    draft = ""
                    submit()
                }
                Spacer()
                Button(String(localized: "workspaceGroup.save", defaultValue: "Save")) { submit() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!valid)
            }
        }
        .padding(16)
        .frame(width: 320)
        .onAppear { draft = initialIcon ?? ""; fieldFocused = false }
        .task {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                DispatchQueue.main.async { continuation.resume() }
            }
            guard !Task.isCancelled else { return }
            fieldFocused = true
        }
        .onExitCommand(perform: onDismiss)
        .onDisappear {
            fieldFocused = false
            focusTarget?.restore()
        }
    }

    private func submit() {
        guard valid else { return }
        do {
            try onSubmit(trimmed.isEmpty ? nil : trimmed)
            onDismiss()
        } catch { errorMessage = error.localizedDescription }
    }
}

private func workspaceGroupSymbolName(_ raw: String?) -> String {
    guard let raw, !raw.isEmpty,
          NSImage(systemSymbolName: raw, accessibilityDescription: nil) != nil else { return "folder.fill" }
    return raw
}

/// c12: the outline variant of a group's symbol, `folder` for the default
/// `folder.fill`; a symbol with no outline variant is drawn as it is.
private func workspaceGroupOutlinedSymbolName(_ raw: String?) -> String {
    let name = workspaceGroupSymbolName(raw)
    guard name.hasSuffix(".fill") else { return name }
    let outlined = String(name.dropLast(".fill".count))
    return NSImage(systemSymbolName: outlined, accessibilityDescription: nil) != nil ? outlined : name
}

/// c12: the blue pill after a workspace group's or a workspace card's title,
/// counting panels asking for something (flagged plus waiting). Draws nothing
/// at zero; above 99 reads "99+". Decorative: the counts are in the owner's
/// accessibility summary.
struct C12AttentionBadge: View {
    let count: Int
    let fontSize: CGFloat
    let height: CGFloat

    var body: some View {
        if count > 0 {
            Text(verbatim: count > 99
                 ? String(localized: "workspaceGroup.countOverflow", defaultValue: "99+")
                 : String(count))
                .font(.c12(size: fontSize, weight: .semibold))
                .monospacedDigit()
                .foregroundColor(.white)
                .padding(.horizontal, height * 0.3)
                .frame(minWidth: height, minHeight: height)
                .background(Capsule().fill(BrandColors.accentSwiftUI))
                .fixedSize()
                .accessibilityHidden(true)
        }
    }
}
