import CoreGraphics

enum Geometry {
    // AX is top-left based. The flip is relative to the primary display,
    // even when the target display is left of, above, or below it.
    static func flip(_ rect: CGRect, primaryTop: CGFloat) -> CGRect {
        CGRect(x: rect.minX, y: primaryTop - rect.maxY, width: rect.width, height: rect.height)
    }

    static func displayIndex(for window: CGRect, in displays: [CGRect]) -> Int? {
        func score(_ display: CGRect) -> (CGFloat, CGFloat) {
            let overlap = window.intersection(display)
            let area = overlap.isNull ? 0 : overlap.width * overlap.height
            let dx = max(0, display.minX - window.midX, window.midX - display.maxX)
            let dy = max(0, display.minY - window.midY, window.midY - display.maxY)
            return (area, -(dx * dx + dy * dy))
        }

        // The first display wins ties when both scores are equal.
        return displays.indices.max { score(displays[$0]) < score(displays[$1]) }
    }

    static func filledFrame(in usable: CGRect, left: CGFloat, right: CGFloat) -> CGRect? {
        let minX = usable.minX - left
        let maxX = usable.maxX + right
        let width = maxX - minX
        guard left.isFinite, left >= 0, right.isFinite, right >= 0,
              usable.width > 0, usable.height > 0,
              minX.isFinite, maxX.isFinite, width.isFinite,
              usable.minY.isFinite, usable.maxY.isFinite else { return nil }
        return CGRect(x: minX, y: usable.minY, width: width, height: usable.height)
    }

    static func matches(_ actual: CGRect, _ target: CGRect) -> Bool {
        mismatchedEdges(of: actual, against: target).isEmpty
    }

    static func needsPlacement(_ actual: CGRect, _ target: CGRect) -> Bool {
        // Reporting tolerates half-point rounding. Still attempt to move a
        // horizontal edge when an offset changes by half a point or less.
        actual.minX != target.minX || actual.maxX != target.maxX || !matches(actual, target)
    }

    static func looksFilled(_ frame: CGRect, in usable: CGRect) -> Bool {
        if matches(frame, usable) { return true }
        // macOS's standard tiled-window margin on each side.
        guard usable.width > 16, usable.height > 16 else { return false }
        return matches(frame, usable.insetBy(dx: 8, dy: 8))
    }

    static func hasOverhang(_ frame: CGRect, in usable: CGRect) -> Bool {
        frame.minX < usable.minX - 0.5 || frame.maxX > usable.maxX + 0.5
    }

    static func isMissingOverhang(_ frame: CGRect, in usable: CGRect,
                                  before: CGRect, usableBefore: CGRect) -> Bool {
        let oldLeft = max(0, usableBefore.minX - before.minX)
        let oldRight = max(0, before.maxX - usableBefore.maxX)
        let left = usable.minX - frame.minX
        let right = frame.maxX - usable.maxX
        return oldLeft - left > 0.5 || oldRight - right > 0.5
    }

    // A wider-than-screen window can slide until one edge is flush.
    // Compare relative to each display so a changed origin is harmless.
    static func shiftedToEdge(_ frame: CGRect, in usable: CGRect,
                              before: CGRect, usableBefore: CGRect) -> Bool {
        let left = usableBefore.minX - before.minX
        let right = before.maxX - usableBefore.maxX
        guard left >= -0.5, right >= -0.5, before.width > usableBefore.width + 0.5,
              abs(frame.width - before.width) <= 0.5,
              abs(usable.width - usableBefore.width) <= 0.5,
              abs((frame.minY - usable.minY) - (before.minY - usableBefore.minY)) <= 0.5,
              abs((frame.maxY - usable.maxY) - (before.maxY - usableBefore.maxY)) <= 1 else { return false }
        return (right > 0.5 && abs(frame.maxX - usable.maxX) <= 0.5 && frame.minX < usable.minX - 0.5)
            || (left > 0.5 && abs(frame.minX - usable.minX) <= 0.5 && frame.maxX > usable.maxX + 0.5)
    }

    static func lostOverhang(_ frame: CGRect, in usable: CGRect,
                             before: CGRect, usableBefore: CGRect) -> Bool {
        guard isMissingOverhang(frame, in: usable, before: before, usableBefore: usableBefore) else { return false }
        if looksFilled(frame, in: usable) || shiftedToEdge(frame, in: usable, before: before, usableBefore: usableBefore) {
            return true
        }

        let oldLeft = max(0, usableBefore.minX - before.minX)
        let oldRight = max(0, before.maxX - usableBefore.maxX)
        let left = usable.minX - frame.minX
        let right = frame.maxX - usable.maxX
        let anchoredLeft = abs(left) <= 0.5 || abs(left - oldLeft) <= 0.5
        let anchoredRight = abs(right) <= 0.5 || abs(right - oldRight) <= 0.5
        // macOS can cap the width while leaving one edge at its former offset.
        let widthCapped = abs(frame.width - usable.width) <= 0.5
        guard (anchoredLeft && anchoredRight) || (widthCapped && (anchoredLeft || anchoredRight)) else { return false }
        let verticalFrame = CGRect(x: usable.minX, y: frame.minY, width: usable.width, height: frame.height)
        if matches(verticalFrame, usable) { return true }

        // Some apps already had a constrained height before the width changed.
        let previousPlacement = CGRect(x: usable.minX, y: usable.minY + (before.minY - usableBefore.minY),
                                       width: usable.width, height: usable.height + (before.height - usableBefore.height))
        return matches(verticalFrame, previousPlacement)
    }

    static func mismatchedEdges(of actual: CGRect, against target: CGRect) -> [(edge: String, delta: CGFloat)] {
        let bottomDelta = actual.maxY - target.maxY
        var edges: [(edge: String, delta: CGFloat)] = [
            ("left", actual.minX - target.minX),
            ("right", actual.maxX - target.maxX),
            ("top", actual.minY - target.minY)
        ].filter { abs($0.1) > 0.5 }

        // AX can leave a one-point strip above the Dock even at maximum height.
        if bottomDelta < -1 || bottomDelta > 0.5 {
            edges.append(("bottom", bottomDelta))
        }
        return edges
    }

    static func resizeOrigin(for target: CGRect, usableRight: CGFloat) -> CGPoint {
        // Resize while the requested width can fit to the left of the usable
        // right edge. Leave a point of clearance for app or system rounding.
        guard target.maxX > usableRight else { return target.origin }
        let x = usableRight - target.width - 1
        guard x.isFinite else { return target.origin }
        return CGPoint(x: x, y: target.minY)
    }
}
