import AppKit

/// Keep graph zoom independent of WKWebView/outer NSScrollView wheel routing.
/// This is a local monitor: it observes only this application's events, and
/// consumes a wheel event only inside the visible graph's own window/rectangle.
@MainActor
final class SidebarGraphWheelMonitor {
    private weak var view: NSView?
    private var monitor: Any?
    var onZoom: ((_ point: NSPoint, _ deltaPixels: Double) -> Bool)?

    func attach(to view: NSView) {
        self.view = view
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self else { return event }
            return self.handle(event)
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        view = nil
        onZoom = nil
    }

    func handle(_ event: NSEvent) -> NSEvent? {
        guard let view, !view.isHiddenOrHasHiddenAncestor,
              let window = view.window, window.isVisible, !window.isMiniaturized,
              window.attachedSheet == nil else { return event }
        let inWindow: NSPoint
        if let eventWindow = event.window {
            guard eventWindow === window else { return event }
            inWindow = event.locationInWindow
        } else {
            // PID-targeted synthetic wheel events have screen coordinates and
            // no window. Refuse them unless this exact window is topmost there.
            let screenPoint = event.locationInWindow
            guard window.frame.contains(screenPoint),
                  NSWindow.windowNumber(at: screenPoint, belowWindowWithWindowNumber: 0) == window.windowNumber
            else { return event }
            inWindow = window.convertPoint(fromScreen: screenPoint)
        }
        let point = view.convert(inWindow, from: nil)
        guard view.visibleRect.contains(point) else { return event }
        // AppKit is positive-up; DOM wheel deltas are positive-down. Precise
        // trackpad deltas are points, while a mouse wheel reports lines.
        let pixels = -Double(event.scrollingDeltaY) * (event.hasPreciseScrollingDeltas ? 1 : 16)
        guard pixels.isFinite else { return event }
        let domPoint = NSPoint(x: point.x - view.bounds.minX,
                               y: view.isFlipped ? point.y - view.bounds.minY : view.bounds.maxY - point.y)
        // Consume once: letting the same event reach WebKit can zoom twice.
        return onZoom?(domPoint, pixels) == true ? nil : event
    }
}
