import CoreGraphics

/// Where a dragged sidebar tab can land, worked out like Rex's `SidebarView+TabDrag`: the
/// list's layout is measured once when the drag starts, the dragged row is taken out, and
/// every place it could go in (in front of a tab, or at the end of a session) becomes a
/// slot at the height its top would have there. The lifted row follows the pointer; the
/// slot nearest to it is where the gap opens.
enum SidebarDragLayout {
    /// One sidebar item as laid out when the drag started. `tab` is nil for a session header.
    struct Item: Equatable {
        var session: String
        var tab: [String]?
        var minY: CGFloat
        var height: CGFloat
    }

    /// In session `session`, in front of tab `before` (nil = the end), with the gap's top at `y`.
    struct Slot: Equatable {
        var session: String
        var before: [String]?
        var y: CGFloat
    }

    static func slots(_ items: [Item], dragged: [String]) -> [Slot] {
        guard var y = items.first?.minY else { return [] }
        var out: [Slot] = []
        var current: String?
        for it in items where it.tab != dragged {
            if it.tab == nil {
                if let c = current { out.append(Slot(session: c, before: nil, y: y)) }
                current = it.session
            } else {
                out.append(Slot(session: it.session, before: it.tab, y: y))
            }
            y += it.height
        }
        if let c = current { out.append(Slot(session: c, before: nil, y: y)) }
        return out
    }

    /// The slot for a lifted row whose top is at `top`.
    static func nearest(_ slots: [Slot], top: CGFloat) -> Slot? {
        slots.min { abs($0.y - top) < abs($1.y - top) }
    }
}
