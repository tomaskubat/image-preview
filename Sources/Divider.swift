import AppKit
import SwiftUI

struct PaneDivider: NSViewRepresentable {
    let vertical: Bool
    let size: CGFloat
    let resetSize: CGFloat
    let resize: (CGFloat) -> Void

    func makeNSView(context: Context) -> DividerView {
        let view = DividerView()
        updateNSView(view, context: context)
        return view
    }

    func updateNSView(_ view: DividerView, context: Context) {
        view.vertical = vertical
        view.size = size
        view.resetSize = resetSize
        view.resize = resize
        view.setAccessibilityElement(true)
        view.setAccessibilityRole(.splitter)
        view.setAccessibilityLabel(vertical ? "Sidebar width" : "Preview height")
        view.setAccessibilityValue(Int(size))
    }
}

final class DividerView: NSView {
    var vertical = true
    var size: CGFloat = 0
    var resetSize: CGFloat = 0
    var resize: (CGFloat) -> Void = { _ in }
    private var start: (point: NSPoint, size: CGFloat)?

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: vertical ? .resizeLeftRight : .resizeUpDown)
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.labelColor.withAlphaComponent(0.24).setFill()
        let line = vertical
            ? NSRect(x: bounds.midX - 0.5, y: 0, width: 1, height: bounds.height)
            : NSRect(x: 0, y: bounds.midY - 0.5, width: bounds.width, height: 1)
        line.fill()
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            start = nil
            resize(resetSize)
        } else {
            start = (event.locationInWindow, size)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start else { return }
        let point = event.locationInWindow
        let delta = vertical ? point.x - start.point.x : point.y - start.point.y
        resize(start.size + delta)
    }

    override func mouseUp(with event: NSEvent) { start = nil }

    override func accessibilityPerformIncrement() -> Bool { resize(size + 10); return true }
    override func accessibilityPerformDecrement() -> Bool { resize(size - 10); return true }
}
