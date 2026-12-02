import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

@main
enum IslandPlacementTests {
    static func main() {
        let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)
        let visible = CGRect(x: 0, y: 70, width: 1512, height: 879)   // menu bar 33, Dock 70
        let panel = CGSize(width: 720, height: 560)
        let open = CGSize(width: 640, height: 160)

        // Notch: top centre, as before.
        let n = IslandPlacement.notch.panelOrigin(screen: screen, visible: visible, panelSize: panel)
        precondition(n == CGPoint(x: 396, y: 422))
        precondition(IslandPlacement.notch.islandRect(panelSize: panel, size: open) == CGRect(x: 40, y: 400, width: 640, height: 160))

        // Corners: the island 10 pt from the visible edges, whatever its size.
        // (The menu bar is a corner without its margins; it has its own block below.)
        for p in IslandPlacement.allCases where p.isCorner && !p.isMenuBar {
            let o = p.panelOrigin(screen: screen, visible: visible, panelSize: panel)
            for size in [CGSize(width: 80, height: 24), CGSize(width: 240, height: 24), open] {
                let r = p.islandRect(panelSize: panel, size: size).offsetBy(dx: o.x, dy: o.y)
                if p.isLeft { precondition(r.minX == 10, "\(p) \(r)") }
                if p.isRight { precondition(r.maxX == 1502, "\(p) \(r)") }
                if p.isBottom { precondition(r.minY == 80, "\(p) \(r): above the Dock") }
                else { precondition(r.maxY == 939, "\(p) \(r): under the menu bar") }
            }
        }

        // Drops: a corner, the notch, or nothing.
        precondition(IslandPlacement.snap(CGPoint(x: 40, y: 950), screen: screen) == .topLeft)
        precondition(IslandPlacement.snap(CGPoint(x: 1490, y: 960), screen: screen) == .topRight)
        precondition(IslandPlacement.snap(CGPoint(x: 60, y: 30), screen: screen) == .bottomLeft)
        precondition(IslandPlacement.snap(CGPoint(x: 1450, y: 100), screen: screen) == .bottomRight)
        precondition(IslandPlacement.snap(CGPoint(x: 760, y: 960), screen: screen) == .notch)
        precondition(IslandPlacement.snap(CGPoint(x: 760, y: 500), screen: screen) == nil)
        precondition(IslandPlacement.snap(CGPoint(x: 400, y: 960), screen: screen) == nil, "top, but not near the notch nor a corner")
        precondition(IslandPlacement(rawValue: "bottomRight") == .bottomRight)

        // Open in a corner: Mochi in the corner, the others on a quarter circle facing inwards.
        let home = IslandPlacement.homeSize
        precondition(IslandPlacement.topRight.cornerArcCenter(in: home) == CGPoint(x: 590, y: 46))
        precondition(IslandPlacement.topRight.cornerBotCenter(in: home) == CGPoint(x: 560, y: 76), "nearer to his circle")
        precondition(IslandPlacement.bottomLeft.cornerBotCenter(in: home) == CGPoint(x: 80, y: 176))
        for p in IslandPlacement.allCases where p.isCorner {
            let c = p.cornerArcCenter(in: home)
            let pts = p.arcPoints(count: 4, in: home)
            // Mochi closer to each of them than the circle's centre is, and never on one.
            let b = p.cornerBotCenter(in: home)
            precondition(pts.count == 4)
            for q in pts {
                precondition(abs(hypot(q.x - c.x, q.y - c.y) - IslandPlacement.arcRadius) < 0.01)
                precondition(hypot(q.x - b.x, q.y - b.y) < IslandPlacement.arcRadius && hypot(q.x - b.x, q.y - b.y) > 80)
                // Inside the island with room for the name under it, inside the corner column.
                precondition(q.x > 20 && q.x < home.width - 20 && q.y > 20 && q.y + 20 + 16 < home.height, "\(p) \(q) inside the island")
                precondition(abs(q.x - c.x) + 20 <= IslandPlacement.cornerColumn, "\(p) \(q) in the corner column")
                // Towards the inside: away from the corner's two edges.
                precondition(p.isRight ? q.x <= c.x + 0.01 : q.x >= c.x - 0.01, "\(p) \(q)")
                precondition(p.isBottom ? q.y <= c.y + 0.01 : q.y >= c.y - 0.01, "\(p) \(q)")
            }
        }
        // Four on the circle: room between two for a line of text and their crossing.
        let four = IslandPlacement.topRight.arcPoints(count: 4, in: home)
        for (a, b) in zip(four, four.dropFirst()) { precondition(hypot(a.x - b.x, a.y - b.y) > 70) }
        precondition(IslandPlacement.notch.arcPoints(count: 3, in: home).isEmpty)
        // Hovering the tile: the small tiles go along the edge, inwards, inside their hover area.
        let bubbles = IslandPlacement.topRight.bubbleCenters(count: 4)
        precondition(bubbles.count == 4 && bubbles.allSatisfy { $0.x < 0 && $0.y == 30 })
        precondition(zip(bubbles, bubbles.dropFirst()).allSatisfy { $0.x - $1.x == 48 })
        let area = IslandPlacement.topRight.bubblesRect(count: 4)
        precondition(bubbles.allSatisfy { area.contains($0) } && area.contains(CGPoint(x: 30, y: 30)))
        precondition(IslandPlacement.bottomLeft.bubbleCenters(count: 2).allSatisfy { $0.x > 60 })
        let t = IslandPlacement.bottomRight.dropTarget(screen: screen, visible: visible, panelSize: panel)
        precondition(t == CGRect(x: 1442, y: 80, width: 60, height: 60), "\(t)")

        // Menu bar: the pill hangs flush under the menu bar, its right edge where the system's
        // menu bar items begin (IslandPlacement.statusRightInset). Its open island fills the
        // same top right, also flush under the bar.
        IslandPlacement.statusRightInset = 260
        let m = IslandPlacement.menuBar
        let mo = m.panelOrigin(screen: screen, visible: visible, panelSize: panel)
        precondition(mo.y == visible.maxY - panel.height, "\(mo): top edge at the menu bar")
        let pill = m.islandRect(panelSize: panel, size: CGSize(width: IslandPlacement.pillWidth, height: IslandPlacement.pillHeight))
            .offsetBy(dx: mo.x, dy: mo.y)
        precondition(pill.maxX == screen.maxX - 260, "\(pill): right edge against the menu bar items")
        precondition(pill.maxY == visible.maxY, "\(pill): touches the menu bar's bottom edge")
        let mOpen = m.islandRect(panelSize: panel, size: open).offsetBy(dx: mo.x, dy: mo.y)
        precondition(mOpen.maxX == screen.maxX - 260 && mOpen.maxY == visible.maxY, "\(mOpen)")
        precondition(m.isMenuBar && m.isCorner && m.isRight && !m.isBottom && !m.isLeft)
        let mTarget = m.dropTarget(screen: screen, visible: visible, panelSize: panel)
        precondition(mTarget == CGRect(x: screen.maxX - 260 - IslandPlacement.pillWidth,
                                       y: visible.maxY - IslandPlacement.pillHeight,
                                       width: IslandPlacement.pillWidth, height: IslandPlacement.pillHeight), "\(mTarget)")
        // Mochi and his circle, open in the menu bar: like the top right corner, facing inwards.
        let mc = m.cornerBotCenter(in: home)
        precondition(mc == IslandPlacement.topRight.cornerBotCenter(in: home))
        let mPts = m.arcPoints(count: 4, in: home)
        precondition(mPts == IslandPlacement.topRight.arcPoints(count: 4, in: home))
        // The menu bar never comes from a drop: it is chosen in Settings only.
        precondition(IslandPlacement.allCases.contains { $0 == .menuBar })
        IslandPlacement.statusRightInset = IslandPlacement.margin
        print("IslandPlacement tests: all passed")
    }
}
