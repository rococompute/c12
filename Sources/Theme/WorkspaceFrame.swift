import AppKit
import Bonsplit
import Foundation
import SwiftUI

public struct PanelId: Hashable, Sendable {
    public let rawValue: UUID

    public init(_ rawValue: UUID) {
        self.rawValue = rawValue
    }
}

public struct WindowId: Hashable, Sendable {
    public let rawValue: UUID

    public init(_ rawValue: UUID) {
        self.rawValue = rawValue
    }
}

public enum WorkspaceFrameUrgency: String, Sendable, Equatable {
    case low
    case medium
    case high
}

/// Structural state primitive for the outer workspace frame. v1 ships `.idle`
/// only; the remaining cases reserve API surface for M5+ source-attributed
/// expression (drop targets, ambient pulses, cross-window echo) per §7.3 of
/// the theming plan. The view animates all `state` transitions with SwiftUI
/// implicit animation so M5 can light up motion without re-plumbing callers.
public enum WorkspaceFrameState: Sendable, Equatable {
    case idle
    case dropTarget(source: PanelId? = nil)
    case notifying(WorkspaceFrameUrgency, source: PanelId? = nil)
    case mirroring(peer: WindowId? = nil)
}

/// Outer content-area frame. Renders a hairline stroke coloured from
/// `theme.chrome.windowFrame.color` with opacity modulated by
/// workspace/window focus state. A corner is rounded only where it sits on
/// one of the window's own rounded corners; every other corner (beside the
/// sidebar, under the titlebar) is square, so it agrees with the square tab
/// strip and panel edges it frames. Same policy as the portal's copy of the
/// frame (`PortalWorkspaceFrameOverlay`). Attaches as a SwiftUI `.overlay` and is
/// always `allowsHitTesting(false)` — terminal typing-latency paths don't see
/// it, portal-hosted terminals stay above it in z-order, and divider drags
/// route through untouched.
///
/// Read-only dependency on `ThemeManager.shared.version` so theme swaps and
/// workspace-color edits re-resolve without explicit view invalidation.
struct WorkspaceFrame: View {
    /// c12 draws no workspace frame: the selected pane's tab-bar line is the
    /// focus cue. This turns off the overlay and the terminal and browser
    /// portals' copies of it, whatever the theme or the frame setting says.
    static let isDrawn = false

    @ObservedObject var workspace: Workspace
    @ObservedObject var themeManager: ThemeManager
    let isWorkspaceActive: Bool
    let isWindowFocused: Bool
    var state: WorkspaceFrameState = .idle

    /// Kill switch per plan §8.1 — when the operator flips
    /// `theme.workspaceFrame.enabled` off, the overlay collapses to EmptyView
    /// without touching downstream layout.
    @AppStorage(ThemeAppStorage.Keys.workspaceFrameEnabled, store: ThemeAppStorage.defaults)
    private var workspaceFrameEnabled: Bool = true

    @Environment(\.colorScheme) private var colorScheme

    /// Which corners meet the hosting window's rounded corners, measured in
    /// AppKit by `WorkspaceFrameCornerProbe`. Square until the first report.
    @State private var corners: WorkspaceFrameCorners = .square

    var body: some View {
        if Self.isDrawn && workspaceFrameEnabled && themeManager.isEnabled {
            idleFrame
                .allowsHitTesting(false)
                // Read `themeManager.version` so the overlay invalidates on any
                // ThemeManager refresh (theme swap, runtime disable toggle,
                // Ghostty background change). Narrow per-section subscriptions
                // land in M5 per §6.4 if profiling shows over-invalidation.
                .id(themeManager.version)
        } else {
            EmptyView()
        }
    }

    // MARK: - Rendering

    @ViewBuilder
    private var idleFrame: some View {
        let context = themeManager.makeContext(
            workspaceColor: workspace.customColor,
            colorScheme: colorScheme,
            isWindowFocused: isWindowFocused
        )

        let strokeColor = resolveStrokeColor(context: context)
        let thickness = resolveThickness(context: context)
        let opacity = resolveOpacity(context: context)
        let corners = self.corners

        // Circular, like the window's own corner mask: a continuous curve of
        // the same radius bulges past the mask at the diagonal.
        UnevenRoundedRectangle(
            topLeadingRadius: corners.topLeadingRadius,
            bottomLeadingRadius: corners.bottomLeadingRadius,
            bottomTrailingRadius: corners.bottomTrailingRadius,
            topTrailingRadius: corners.topTrailingRadius,
            style: .circular
        )
            .strokeBorder(Color(nsColor: strokeColor), lineWidth: thickness)
            .opacity(opacity)
            .background(
                WorkspaceFrameCornerProbe { reported in
                    if self.corners != reported { self.corners = reported }
                }
            )
            // v1 ships the decorative baseline with no motion on `state`; M5
            // flips animation on per-case to drive pulse / drop-zone brightening.
            .animation(nil, value: state)
    }

    private func resolveStrokeColor(context: ThemeContext) -> NSColor {
        themeManager.resolve(.windowFrame_color, context: context) ?? NSColor.secondaryLabelColor
    }

    private func resolveThickness(context: ThemeContext) -> CGFloat {
        (themeManager.resolve(.windowFrame_thicknessPt, context: context) as CGFloat?) ?? 1.5
    }

    private func resolveOpacity(context: ThemeContext) -> Double {
        let inactiveOpacity: Double = themeManager.resolve(.windowFrame_inactiveOpacity, context: context) ?? 0.25
        let unfocusedOpacity: Double = themeManager.resolve(.windowFrame_unfocusedOpacity, context: context) ?? 0.6

        if !isWorkspaceActive {
            return inactiveOpacity
        }
        if !isWindowFocused {
            return unfocusedOpacity
        }
        return 1.0
    }

}

/// The corners of the workspace frame that follow the window's rounded
/// corner mask. A corner is rounded, with the window's radius, only when it
/// coincides with a window corner; elsewhere a curve would cut across the
/// square tab strip and leave a wedge of tab fill outside it (C11-578).
struct WorkspaceFrameCorners: Equatable {
    var radius: CGFloat
    var topLeading: Bool
    var topTrailing: Bool
    var bottomLeading: Bool
    var bottomTrailing: Bool

    static let square = WorkspaceFrameCorners(
        radius: 0,
        topLeading: false,
        topTrailing: false,
        bottomLeading: false,
        bottomTrailing: false
    )

    var topLeadingRadius: CGFloat { topLeading ? radius : 0 }
    var topTrailingRadius: CGFloat { topTrailing ? radius : 0 }
    var bottomLeadingRadius: CGFloat { bottomLeading ? radius : 0 }
    var bottomTrailingRadius: CGFloat { bottomTrailing ? radius : 0 }

    /// `frame` and `windowBounds` are in window coordinates (AppKit, y up).
    static func resolve(
        frame: NSRect,
        windowBounds: NSRect,
        windowRadius: CGFloat
    ) -> WorkspaceFrameCorners {
        let radius = min(windowRadius, frame.width / 2, frame.height / 2)
        guard radius > 0 else { return .square }
        func onWindowCorner(_ corner: PortalWorkspaceFrameOverlay.Corner) -> Bool {
            PortalWorkspaceFrameOverlay.cornerMatchesWindow(
                corner,
                frame: frame,
                windowBounds: windowBounds
            )
        }
        let resolved = WorkspaceFrameCorners(
            radius: radius,
            topLeading: onWindowCorner(.minXMaxY),
            topTrailing: onWindowCorner(.maxXMaxY),
            bottomLeading: onWindowCorner(.minXMinY),
            bottomTrailing: onWindowCorner(.maxXMinY)
        )
        guard resolved.topLeading || resolved.topTrailing
            || resolved.bottomLeading || resolved.bottomTrailing else {
            return .square
        }
        return resolved
    }
}

/// Invisible AppKit view behind the workspace frame that measures the frame
/// against its own window (not `NSApp.mainWindow`) and reports which corners
/// sit on the window's rounded corners. Reports only on change, after the
/// current SwiftUI update, so it never mutates state mid-render.
private struct WorkspaceFrameCornerProbe: NSViewRepresentable {
    let onChange: (WorkspaceFrameCorners) -> Void

    func makeNSView(context: Context) -> ProbeView {
        let view = ProbeView()
        view.onChange = onChange
        return view
    }

    func updateNSView(_ nsView: ProbeView, context: Context) {
        nsView.onChange = onChange
        nsView.report()
    }

    final class ProbeView: NSView {
        var onChange: ((WorkspaceFrameCorners) -> Void)?
        private var lastReported: WorkspaceFrameCorners?
        private var windowObservers: [NSObjectProtocol] = []

        override var isOpaque: Bool { false }
        override var acceptsFirstResponder: Bool { false }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override var frame: NSRect {
            didSet { report() }
        }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            super.viewWillMove(toWindow: newWindow)
            removeWindowObservers()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            lastReported = nil
            if let window {
                let center = NotificationCenter.default
                windowObservers = [
                    NSWindow.didResizeNotification,
                    NSWindow.didEnterFullScreenNotification,
                    NSWindow.didExitFullScreenNotification,
                ].map { name in
                    center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                        self?.report()
                    }
                }
            }
            report()
        }

        override func viewDidEndLiveResize() {
            super.viewDidEndLiveResize()
            report()
        }

        deinit {
            removeWindowObservers()
        }

        private func removeWindowObservers() {
            windowObservers.forEach(NotificationCenter.default.removeObserver)
            windowObservers.removeAll()
        }

        func report() {
            guard let window, let contentView = window.contentView else { return }
            let corners = WorkspaceFrameCorners.resolve(
                frame: convert(bounds, to: nil),
                windowBounds: contentView.convert(contentView.bounds, to: nil),
                windowRadius: WindowCornerRadius.resolve(for: window)
            )
            guard corners != lastReported else { return }
            lastReported = corners
            guard let onChange else { return }
            DispatchQueue.main.async { onChange(corners) }
        }
    }
}

/// The radius AppKit rounds a window's corners with. It varies by OS release
/// and window style (16pt for a titled window on macOS 26, 26pt with a
/// unified toolbar, 10pt before macOS 26) and is not on any public API or
/// layer, so it is read from the window when AppKit answers and estimated
/// otherwise. Full-screen windows have square corners.
enum WindowCornerRadius {
    private static let selector = NSSelectorFromString("_cornerRadius")

    static func resolve(for window: NSWindow?) -> CGFloat {
        if let window {
            if window.styleMask.contains(.fullScreen) { return 0 }
            // Zero outside full screen means AppKit has not laid the window
            // out yet, not that it has square corners.
            if window.responds(to: selector),
               let value = window.value(forKey: "_cornerRadius") as? NSNumber,
               CGFloat(truncating: value) > 0 {
                return CGFloat(truncating: value)
            }
        }
        if #available(macOS 26.0, *) { return 16 }
        return 10
    }
}

/// c12's panel border, in place of the workspace frame: each panel is wrapped
/// (sides and bottom; its tab bar's bottom line is the top) in the colour of
/// the selected tab's top indicator. While the panel's area is focused that is
/// the indicator colour; otherwise it is a quiet grey (`unfocusedDarkHex`), or on
/// a light background that colour drained to grey. Bonsplit's
/// `TabBarColors.paneBorder` draws the rest of the outline the same way. The
/// split dividers are drawn invisible (`Workspace.resolvedDividerPresentation`)
/// so the two borders beside a divider are the only lines there.
@MainActor
enum PanelFocusBorder {
    static let focusedThicknessPt: CGFloat = 2
    static let unfocusedThicknessPt: CGFloat = 1

    /// The divider colour that hides the dividers: fully transparent.
    static let dividerHex = "#00000000"

    /// A focus flash on the border: how far toward the flash colour it is
    /// `progress` (0...1) of the way through, following `FocusFlashPattern`'s
    /// keyframes (linearly between them).
    static func flashIntensity(progress: Double) -> Double {
        let values = FocusFlashPattern.values
        let times = FocusFlashPattern.keyTimes
        guard progress > 0, let last = times.last, progress < last else { return 0 }
        for index in 1..<min(values.count, times.count) where progress <= times[index] {
            let span = times[index] - times[index - 1]
            let fraction = span > 0 ? (progress - times[index - 1]) / span : 1
            return values[index - 1] + (values[index] - values[index - 1]) * fraction
        }
        return 0
    }

    static func isFocused(workspace: Workspace?, areaId: UUID) -> Bool {
        workspace?.bonsplitController.focusedPaneId?.id == areaId
    }

    /// Everforest Dark Soft bg4: the indicator's own luminance would be near
    /// white, since the highlight is a pastel.
    static let unfocusedDarkHex = "#555F66"

    /// The tab indicator's colour, or a quiet grey when unfocused.
    static func color(workspace: Workspace?, focused: Bool) -> NSColor {
        let colors = workspace?.bonsplitController.configuration.appearance.chromeColors
        let indicator = colors?.activeIndicatorHex.flatMap { NSColor(hex: $0) } ?? .controlAccentColor
        guard !focused else { return indicator }
        if colors?.backgroundHex.flatMap({ NSColor(hex: $0) })?.isLightColor != true,
           let quiet = NSColor(hex: unfocusedDarkHex) { return quiet }
        let rgb = indicator.usingColorSpace(.sRGB) ?? indicator
        let luminance = 0.2126 * rgb.redComponent + 0.7152 * rgb.greenComponent + 0.0722 * rgb.blueComponent
        return NSColor(srgbRed: luminance, green: luminance, blue: luminance, alpha: rgb.alphaComponent)
    }

    /// `highlight` (an unread notification's accent) replaces the focus colour
    /// at the focused thickness: the border is the one highlight, with no
    /// ring drawn inside it. Corners are rounded to the pane radius: the
    /// bottom ones whenever the bottom edge is drawn, the top ones where
    /// Bonsplit's pane rule reaches the side (`topCorners`).
    static func style(
        workspace: Workspace?,
        areaId: UUID,
        edges: PortalWorkspaceFrameEdges,
        highlight: NSColor? = nil,
        topCorners: PaneTopCorners = .square
    ) -> PortalWorkspaceFrameStyle {
        let focused = isFocused(workspace: workspace, areaId: areaId)
        let color = highlight ?? color(workspace: workspace, focused: focused)
        var style = PortalWorkspaceFrameStyle(
            colorHex: color.hexString(includeAlpha: color.alphaComponent < 0.999),
            thicknessPt: focused || highlight != nil ? focusedThicknessPt : unfocusedThicknessPt,
            opacity: 1,
            edges: edges,
            drawsDividerEdges: true
        )
        style.cornerRadius = WorkspacePaneSpacing.cornerRadius
        style.roundsTopLeading = topCorners.leading
        style.roundsTopTrailing = topCorners.trailing
        // An unseen update pulses the whole outline, Bonsplit's tab and rule
        // included (`PaneUnreadPulse`).
        style.pulses = highlight != nil
        return style
    }

    /// The corners a panel's content is clipped to, matching its border:
    /// layer `maskedCorners` in AppKit's unflipped coordinates (MinY is the
    /// bottom).
    static func maskedCorners(for style: PortalWorkspaceFrameStyle?, includesTop: Bool = true) -> CACornerMask {
        guard let style, style.cornerRadius > 0 else { return [] }
        var corners: CACornerMask = []
        if style.edges.bottom {
            corners.insert(.layerMinXMinYCorner)
            corners.insert(.layerMaxXMinYCorner)
        }
        if includesTop, style.roundsTopLeading { corners.insert(.layerMinXMaxYCorner) }
        if includesTop, style.roundsTopTrailing { corners.insert(.layerMaxXMaxYCorner) }
        return corners
    }

    /// Clips a portal-hosted panel view (which already masks to its bounds)
    /// to its border's rounded corners, so content never shows outside the
    /// curve. `includesTop` is false when other chrome (the browser's address
    /// bar) sits between the view and the pane rule.
    static func applyCornerMask(to view: NSView?, style: PortalWorkspaceFrameStyle?, includesTop: Bool = true) {
        guard let view else { return }
        view.wantsLayer = true
        guard let layer = view.layer else { return }
        let corners = maskedCorners(for: style, includesTop: includesTop)
        let radius = corners.isEmpty ? 0 : style?.cornerRadius ?? 0
        if layer.maskedCorners != corners { layer.maskedCorners = corners }
        if layer.cornerRadius != radius { layer.cornerRadius = radius }
    }
}

/// `PanelFocusBorder` for panels the portals don't host (Markdown): the same
/// sides and bottom, drawn in SwiftUI over the panel.
struct PanelFocusBorderOverlay: View {
    @ObservedObject var workspace: Workspace
    let areaId: UUID
    /// Bumped for each focus flash; the border plays it (`FocusFlashPattern`)
    /// instead of a ring inside the panel.
    var flashToken: Int = 0

    @State private var flashOpacity: Double = 0
    @State private var flashGeneration = 0
    @Environment(\.bonsplitPaneTopCorners) private var topCorners

    var body: some View {
        let focused = PanelFocusBorder.isFocused(workspace: workspace, areaId: areaId)
        let thickness = focused ? PanelFocusBorder.focusedThicknessPt : PanelFocusBorder.unfocusedThicknessPt
        ZStack {
            edges(Color(nsColor: PanelFocusBorder.color(workspace: workspace, focused: focused)), thickness: thickness)
            edges(Color(nsColor: FlashAppearance.current(envelope: .paneRing).color), thickness: PanelFocusBorder.focusedThicknessPt)
                .opacity(flashOpacity)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onChange(of: flashToken) { _, _ in playFlash() }
    }

    private func edges(_ color: Color, thickness: CGFloat) -> some View {
        PanelBorderPath(radius: WorkspacePaneSpacing.cornerRadius, thickness: thickness, topCorners: topCorners)
            .stroke(color, style: StrokeStyle(lineWidth: thickness, lineCap: .butt, lineJoin: .miter))
    }

    private func playFlash() {
        flashGeneration &+= 1
        let generation = flashGeneration
        flashOpacity = FocusFlashPattern.values.first ?? 0
        for segment in FocusFlashPattern.segments {
            DispatchQueue.main.asyncAfter(deadline: .now() + segment.delay) {
                guard flashGeneration == generation else { return }
                let animation: Animation = segment.curve == .easeIn
                    ? .easeIn(duration: segment.duration)
                    : .easeOut(duration: segment.duration)
                withAnimation(animation) { flashOpacity = segment.targetOpacity }
            }
        }
    }
}

/// A panel border's centre line, open at the top: down the leading side,
/// along the bottom and up the trailing side, with `radius` corners at the
/// bottom. A top corner Bonsplit's pane rule reaches (`topCorners`) curves
/// onto the rule, which sits one thickness above the panel; elsewhere the
/// side stops square at the panel's top, under the selected tab's own side.
/// Stroked at `thickness`, its outer edge has radius `radius`.
struct PanelBorderPath: Shape {
    var radius: CGFloat
    var thickness: CGFloat
    var topCorners: PaneTopCorners

    func path(in rect: CGRect) -> Path {
        let half = thickness / 2
        let left = rect.minX + half
        let right = rect.maxX - half
        let bottom = rect.maxY - half
        let ruleY = rect.minY - half
        let r = max(0, min(radius, rect.width / 2, rect.height / 2) - half)
        var path = Path()
        if topCorners.leading, r > 0 {
            path.move(to: CGPoint(x: left + r, y: ruleY))
            path.addArc(tangent1End: CGPoint(x: left, y: ruleY), tangent2End: CGPoint(x: left, y: bottom), radius: r)
        } else {
            path.move(to: CGPoint(x: left, y: rect.minY))
        }
        path.addArc(tangent1End: CGPoint(x: left, y: bottom), tangent2End: CGPoint(x: right, y: bottom), radius: r)
        path.addArc(tangent1End: CGPoint(x: right, y: bottom), tangent2End: CGPoint(x: right, y: rect.minY), radius: r)
        if topCorners.trailing, r > 0 {
            path.addArc(tangent1End: CGPoint(x: right, y: ruleY), tangent2End: CGPoint(x: right - r, y: ruleY), radius: r)
        } else {
            path.addLine(to: CGPoint(x: right, y: rect.minY))
        }
        return path
    }
}

/// A markdown panel's border, flashing with the panel.
struct MarkdownPanelFocusBorder: View {
    @ObservedObject var panel: MarkdownPanel
    let workspace: Workspace
    let areaId: UUID

    var body: some View {
        PanelFocusBorderOverlay(workspace: workspace, areaId: areaId, flashToken: panel.focusFlashToken)
    }
}

/// c12: a focus flash played on a portal-hosted panel's border
/// (`PanelFocusBorder`) instead of c11's ring inside the panel. The border
/// turns toward the flash colour and back on `FocusFlashPattern`'s keyframes;
/// the portal overlays that draw the borders redraw each frame meanwhile.
@MainActor
enum PanelBorderFlash {
    private struct Flash {
        let color: NSColor
        let start: CFTimeInterval
        let duration: CFTimeInterval
    }

    private static var flashes: [ObjectIdentifier: Flash] = [:]
    private static let overlays = NSHashTable<NSView>.weakObjects()
    private static var timer: Timer?

    /// `key` is the portal's key for the panel's hosted view; `overlay` is the
    /// view that draws its border.
    static func start(key: ObjectIdentifier, color: NSColor, redrawing overlay: NSView) {
        flashes[key] = Flash(color: color, start: CACurrentMediaTime(), duration: max(0.1, FocusFlashPattern.duration))
        overlays.add(overlay)
        overlay.needsDisplay = true
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { _ in
            MainActor.assumeIsolated { advance() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// Tints a border mid-flash: its colour moves toward the flash colour and
    /// it is drawn at least at the focused thickness.
    static func apply(key: ObjectIdentifier, now: CFTimeInterval, style: inout PortalWorkspaceFrameStyle, color: inout NSColor) {
        guard let flash = flashes[key] else { return }
        let intensity = PanelFocusBorder.flashIntensity(progress: (now - flash.start) / flash.duration)
        guard intensity > 0 else { return }
        color = color.blended(withFraction: CGFloat(intensity), of: flash.color) ?? color
        style.thicknessPt = max(style.thicknessPt, PanelFocusBorder.focusedThicknessPt)
    }

    private static func advance() {
        let now = CACurrentMediaTime()
        flashes = flashes.filter { now - $0.value.start < $0.value.duration }
        for overlay in overlays.allObjects { overlay.needsDisplay = true }
        if flashes.isEmpty {
            overlays.removeAllObjects()
            timer?.invalidate()
            timer = nil
        }
    }
}
