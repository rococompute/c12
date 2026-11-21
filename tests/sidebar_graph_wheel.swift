import AppKit
import CoreGraphics
import SwiftUI
import WebKit

/// Isolated native fixture. No HID posting, clicks, model calls or live C12.
@MainActor
final class GraphWheelFixture: NSObject, WKNavigationDelegate {
    let monitor = SidebarGraphWheelMonitor()
    let window = NSWindow(contentRect: NSRect(x: 80, y: 100, width: 320, height: 600),
                          styleMask: [.titled], backing: .buffered, defer: false)
    let web = WKWebView()
    var calls: [(NSPoint, Double)] = []
    var checks: [String] = []
    var failure: String?
    var ready = false

    func start(root: URL) {
        window.title = "C12 isolated graph wheel check"
        window.contentView = NSHostingView(rootView:
            ScrollView { GraphWheelView(web: web).frame(height: 550) }.scrollDisabled(true))
        window.orderFrontRegardless()
        web.navigationDelegate = self
        monitor.onZoom = { [weak self] point, pixels in
            guard let self, self.ready else { return false }
            self.calls.append((point, pixels))
            self.web.evaluateJavaScript("c12Graph.zoomAt(\(point.x), \(point.y), \(pixels));")
            return true
        }
        monitor.attach(to: web)
        web.loadFileURL(root.appendingPathComponent("index.html"), allowingReadAccessTo: root)
    }

    func eval(_ js: String) async throws -> Any {
        try await withCheckedThrowingContinuation { continuation in
            web.evaluateJavaScript(js) { result, error in
                if let error { continuation.resume(throwing: error) }
                else { continuation.resume(returning: result ?? NSNull()) }
            }
        }
    }

    func check(_ name: String, _ condition: Bool) throws {
        guard condition else { throw NSError(domain: name, code: 1) }
        checks.append(name)
    }

    func event(_ delta: Int32, precise: Bool, point: NSPoint? = nil) -> NSEvent {
        let local = point ?? NSPoint(x: web.bounds.midX, y: web.bounds.midY)
        let screen = window.convertPoint(toScreen: web.convert(local, to: nil))
        let cg = CGEvent(scrollWheelEvent2Source: nil, units: precise ? .pixel : .line,
                         wheelCount: 1, wheel1: delta, wheel2: 0, wheel3: 0)!
        cg.location = CGPoint(x: screen.x, y: (NSScreen.screens.first?.frame.maxY ?? 0) - screen.y)
        cg.setIntegerValueField(.scrollWheelEventIsContinuous, value: precise ? 1 : 0)
        return NSEvent(cgEvent: cg)!
    }

    func scale() async throws -> Double {
        (try await eval("d3.zoomTransform(document.querySelector('svg')).k") as! NSNumber).doubleValue
    }

    func layoutFrames() async throws {
        let _: Any = try await withCheckedThrowingContinuation { continuation in
            web.callAsyncJavaScript("return await new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(() => resolve(true))));",
                                    arguments: [:], in: nil, in: .page) { result in
                continuation.resume(with: result)
            }
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        Task { @MainActor in
            do {
                // Navigation may finish before SwiftUI gives the embedded view
                // its final frame. Drain layout/ResizeObserver fits before
                // measuring input-driven camera changes.
                try await layoutFrames()
                _ = try await eval("c12Graph.render({items:[{kind:'workspace',id:'w',panes:[{id:'p',surfaces:[{id:'s',title:'Terminal'}]}]}]});c12Graph.settle();window.domWheels=0;document.addEventListener('wheel',()=>domWheels++,{capture:true});true")
                try await layoutFrames()
                let before = try await scale()
                try check("unready renderer leaves wheel delivery unchanged", monitor.handle(event(3, precise: false)) != nil && calls.isEmpty)
                ready = true
                let anchor = try await eval("c12Graph.nodeViewportPosition('w')") as! [String: Double]
                let nativeAnchor = NSPoint(x: anchor["x"]!, y: web.isFlipped ? anchor["y"]! : web.bounds.height - anchor["y"]!)
                let line = event(3, precise: false, point: nativeAnchor)
                let handled = monitor.handle(line) == nil
                if !handled || calls.count != 1 || calls[0].1 != -48 {
                    print("wheel diagnostic: bounds=\(web.bounds) visible=\(web.visibleRect) anchor=\(anchor) native=\(nativeAnchor) calls=\(calls) eventPoint=\(line.locationInWindow) topWindow=\(NSWindow.windowNumber(at: line.locationInWindow, belowWindowWithWindowNumber: 0)) expectedWindow=\(window.windowNumber)")
                }
                try check("USB mouse lines normalize to pixels and are consumed once", handled && calls.count == 1 && calls[0].1 == -48)
                let afterLine = try await scale()
                try check("native mouse wheel zooms the actual D3 page", abs(afterLine / before - pow(2, 48 * 0.002)) < 0.00001)
                let anchorAfter = try await eval("c12Graph.nodeViewportPosition('w')") as! [String: Double]
                try check("native coordinates keep the node under the zoom pointer", abs(anchorAfter["x"]! - anchor["x"]!) < 0.01 && abs(anchorAfter["y"]! - anchor["y"]!) < 0.01)
                let trackpad = event(-40, precise: true)
                try check("precise trackpad deltas stay in points and are consumed", monitor.handle(trackpad) == nil && calls.last!.1 == 40)
                let afterTrackpad = try await scale()
                try check("trackpad can zoom back out", abs(afterTrackpad / afterLine - pow(2, -40 * 0.002)) < 0.00001)

                // Exercise the installed NSEvent monitor, not just its handler.
                let queued = event(2, precise: false)
                let previousCalls = calls.count
                NSApp.postEvent(queued, atStart: true)
                if let delivered = NSApp.nextEvent(matching: .scrollWheel, until: Date(timeIntervalSinceNow: 0.15), inMode: .default, dequeue: true) {
                    NSApp.sendEvent(delivered)
                }
                _ = try await scale() // wait for any queued JavaScript
                try check("local event monitor handles the queued wheel once", calls.count == previousCalls + 1)
                let domWheels = try await eval("domWheels") as! NSNumber
                try check("handled native wheel is not also delivered to the DOM", domWheels.intValue == 0)

                let count = calls.count
                let outside = event(3, precise: false, point: NSPoint(x: -20, y: -20))
                try check("wheel outside graph passes through", monitor.handle(outside) != nil && calls.count == count)
                web.isHidden = true
                try check("hidden graph passes through", monitor.handle(line) != nil && calls.count == count)
                web.isHidden = false
                monitor.stop()
                try check("dismantled monitor passes through", monitor.handle(line) != nil && calls.count == count)
            } catch { failure = String(describing: error) }
            finish()
        }
    }

    func finish() {
        monitor.stop()
        window.orderOut(nil)
        let result: [String: Any] = ["checks": checks, "error": failure ?? NSNull()]
        print(String(data: try! JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys]), encoding: .utf8)!)
        if failure != nil { exit(1) }
        NSApp.terminate(nil)
    }
}

private struct GraphWheelView: NSViewRepresentable {
    let web: WKWebView
    func makeNSView(context: Context) -> WKWebView { web }
    func updateNSView(_ nsView: WKWebView, context: Context) {}
}

@main struct Main {
    @MainActor static func main() {
        NSApplication.shared.setActivationPolicy(.accessory)
        let fixture = GraphWheelFixture()
        fixture.start(root: URL(fileURLWithPath: CommandLine.arguments[1]))
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) {
            fixture.failure = "native wheel fixture timed out"
            fixture.finish()
        }
        NSApp.run()
        if fixture.failure != nil { exit(1) }
    }
}
