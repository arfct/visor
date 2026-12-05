import AppKit

/// An invisible strip on one edge of the open panel that resizes it by dragging. It reports the
/// drag from where it started, in screen points with y up; the panel decides what that does.
final class ResizeEdge: NSView {
    enum Edge: CaseIterable { case left, right, bottom, bottomLeft, bottomRight }

    let edge: Edge
    /// Called with the size when the drag started and the drag so far.
    var onDrag: ((NSSize, CGFloat, CGFloat) -> Void)?
    /// The panel's size when a drag starts.
    var start: (() -> NSSize)?
    /// A double click: back to the default size.
    var onReset: (() -> Void)?
    private var origin: NSPoint = .zero
    private var startSize: NSSize = .zero

    init(edge: Edge) {
        self.edge = edge
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError() }

    private var cursor: NSCursor {
        switch edge {
        case .left, .right: return .resizeLeftRight
        case .bottom: return .resizeUpDown
        case .bottomLeft, .bottomRight:
            if #available(macOS 15.0, *) {
                return .frameResize(position: edge == .bottomLeft ? .bottomLeft : .bottomRight, directions: .all)
            }
            return .crosshair
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.cursorUpdate, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }

    override func cursorUpdate(with event: NSEvent) { cursor.set() }
    override func mouseEntered(with event: NSEvent) { cursor.set() }
    override func mouseExited(with event: NSEvent) { NSCursor.arrow.set() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { onReset?(); return }
        origin = NSEvent.mouseLocation
        startSize = start?() ?? .zero
    }

    override func mouseDragged(with event: NSEvent) {
        let p = NSEvent.mouseLocation
        onDrag?(startSize, p.x - origin.x, p.y - origin.y)
        cursor.set()
    }
}
