import CoreGraphics

/// The open panel's height and its list's scroll offset, from the rows it shows. The size a
/// person drags to is the most the panel takes; with fewer rows it is only as tall as they are.
public enum PanelFit {
    /// The height for `content` points of rows and `chrome` points around them, up to `limit`.
    public static func height(content: CGFloat, chrome: CGFloat, limit: CGFloat) -> CGFloat {
        min(limit, content + chrome)
    }

    /// The limit after dragging the bottom edge to `dragged`. Past the rows' own height
    /// (`natural`) the panel can't grow, so the drag only ever raises the limit there.
    public static func limit(dragged: CGFloat, from limit: CGFloat, natural: CGFloat) -> CGFloat {
        dragged >= natural ? max(limit, dragged) : dragged
    }

    /// The scroll offset that shows the rows from `top` to the end of the content: all of them
    /// when they fit in `viewport`, else as many as fit with `top` at the top edge.
    public static func offset(revealing top: CGFloat, content: CGFloat, viewport: CGFloat) -> CGFloat {
        max(0, min(top, content - viewport))
    }
}
