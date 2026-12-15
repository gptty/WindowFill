import CoreGraphics

@main
enum GeometryTests {
    static func main() {
        testDefaultOverhangPreservesMenuBarAndDockSpace()
        testOffsetsAreIndependentAndAllowZero()
        testVerticalAndNegativeDisplayCoordinatesUsePrimaryScreenTop()
        testDisplayWithGreatestOverlapWinsEvenWhenOriginIsOnAnotherDisplay()
        testInvalidGeometryIsRejected()
        testReadbackDetectsClampedEdgesAndOversizedWindows()
        testOnlySmallBottomClearanceIsAccepted()
        testResizeOriginMakesRoomForRightOverhangOnTheFirstResize()
        testFillDetectionIgnoresOtherTileSizes()
        testReducedOffsetsStillRequestHorizontalPlacement()
        testWakeRestorationDetectsAClampedOverhang()
        testEdgeShift()
        print("Passed 12 geometry tests.")
    }

    private static func equal<T: Equatable>(_ actual: T, _ expected: T, line: UInt = #line) {
        precondition(actual == expected, "Expected \(expected), got \(actual) at line \(line)")
    }

    private static func testDefaultOverhangPreservesMenuBarAndDockSpace() {
        let visible = CGRect(x: 0, y: 72, width: 1440, height: 802)
        let usableAX = Geometry.flip(visible, primaryTop: 900)
        let target = Geometry.filledFrame(in: usableAX, left: 3, right: 3)!

        equal(target, CGRect(x: -3, y: 26, width: 1446, height: 802))
        equal(target.minY, 26)
        equal(target.maxY, 900 - 72)
    }

    private static func testOffsetsAreIndependentAndAllowZero() {
        let usable = CGRect(x: -1280, y: 47, width: 1280, height: 750)
        equal(Geometry.filledFrame(in: usable, left: 0, right: 8.5),
              CGRect(x: -1280, y: 47, width: 1288.5, height: 750))
        equal(Geometry.filledFrame(in: usable, left: 5, right: 0)?.maxX, usable.maxX)
        equal(Geometry.filledFrame(in: usable, left: 0, right: 0), usable)
    }

    private static func testVerticalAndNegativeDisplayCoordinatesUsePrimaryScreenTop() {
        let aboveLeft = CGRect(x: -1280, y: 900, width: 1280, height: 800)
        let below = CGRect(x: 300, y: -768, width: 1024, height: 768)
        equal(Geometry.flip(aboveLeft, primaryTop: 900),
              CGRect(x: -1280, y: -800, width: 1280, height: 800))
        equal(Geometry.flip(below, primaryTop: 900),
              CGRect(x: 300, y: 900, width: 1024, height: 768))
    }

    private static func testDisplayWithGreatestOverlapWinsEvenWhenOriginIsOnAnotherDisplay() {
        let displays = [
            CGRect(x: 0, y: 0, width: 1440, height: 900),
            CGRect(x: 1440, y: -400, width: 1920, height: 1080)
        ]
        equal(Geometry.displayIndex(for: CGRect(x: 1300, y: 20, width: 800, height: 500),
                                    in: displays), 1)
        equal(Geometry.displayIndex(for: CGRect(x: 1340, y: 20, width: 200, height: 500),
                                    in: displays), 0)
        equal(Geometry.displayIndex(for: CGRect(x: 3500, y: 20, width: 400, height: 500),
                                    in: displays), 1)
        equal(Geometry.displayIndex(for: displays[0], in: []), nil)
    }

    private static func testInvalidGeometryIsRejected() {
        let usable = CGRect(x: 0, y: 26, width: 1440, height: 802)
        equal(Geometry.filledFrame(in: usable, left: -3, right: 3), nil)
        equal(Geometry.filledFrame(in: usable, left: 3, right: .infinity), nil)
        equal(Geometry.filledFrame(in: usable, left: .greatestFiniteMagnitude,
                                     right: .greatestFiniteMagnitude), nil)
        equal(Geometry.filledFrame(in: .zero, left: 3, right: 3), nil)
    }

    private static func testReadbackDetectsClampedEdgesAndOversizedWindows() {
        let usable = CGRect(x: 0, y: 26, width: 1440, height: 802)
        let target = Geometry.filledFrame(in: usable, left: 3, right: 3)!
        precondition(Geometry.matches(target.offsetBy(dx: 0.5, dy: 0), target))
        precondition(!Geometry.matches(usable, target))
        precondition(!Geometry.matches(CGRect(x: -3, y: 26, width: 1446, height: 820), target))
    }

    private static func testOnlySmallBottomClearanceIsAccepted() {
        let target = CGRect(x: -3, y: 30, width: 1414, height: 791)
        equal(Geometry.matches(CGRect(x: -3, y: 30, width: 1414, height: 790), target), true)
        equal(Geometry.mismatchedEdges(of: CGRect(x: -3, y: 30, width: 1414, height: 789),
                                       against: target).map(\.edge), ["bottom"])
        equal(Geometry.mismatchedEdges(of: CGRect(x: -3, y: 31, width: 1413, height: 791),
                                       against: target).map(\.edge), ["right", "top", "bottom"])
    }

    private static func testResizeOriginMakesRoomForRightOverhangOnTheFirstResize() {
        let target = CGRect(x: -2, y: 26, width: 1447, height: 802)
        equal(Geometry.resizeOrigin(for: target, usableRight: 1440), CGPoint(x: -8, y: 26))

        let rightOnly = CGRect(x: 0, y: 26, width: 1445, height: 802)
        let origin = Geometry.resizeOrigin(for: rightOnly, usableRight: 1440)
        equal(origin, CGPoint(x: -6, y: 26))
        equal(origin.x + rightOnly.width, 1439)

        let leftOnly = CGRect(x: -5, y: 26, width: 1445, height: 802)
        equal(Geometry.resizeOrigin(for: leftOnly, usableRight: 1440), leftOnly.origin)
    }

    private static func testFillDetectionIgnoresOtherTileSizes() {
        let usable = CGRect(x: -1280, y: -750, width: 1280, height: 720)
        equal(Geometry.looksFilled(usable, in: usable), true)
        equal(Geometry.looksFilled(usable.insetBy(dx: 8, dy: 8), in: usable), true)
        equal(Geometry.looksFilled(CGRect(x: -1280, y: -750, width: 1280, height: 719), in: usable), true)
        equal(Geometry.looksFilled(CGRect(x: -1280, y: -750, width: 640, height: 720), in: usable), false)
        equal(Geometry.looksFilled(CGRect(x: -1280, y: -750, width: 1283, height: 720), in: usable), false)
    }

    private static func testReducedOffsetsStillRequestHorizontalPlacement() {
        let usable = CGRect(x: 0, y: 30, width: 1408, height: 791)
        let target = Geometry.filledFrame(in: usable, left: 0, right: 2)!
        let larger = Geometry.filledFrame(in: usable, left: 5, right: 10)!
        let fractional = Geometry.filledFrame(in: usable, left: 0.5, right: 2)!

        equal(Geometry.needsPlacement(larger, target), true)
        equal(Geometry.matches(fractional, target), true)
        equal(Geometry.needsPlacement(fractional, target), true)
        equal(Geometry.needsPlacement(target, target), false)
    }

    private static func testWakeRestorationDetectsAClampedOverhang() {
        let usable = CGRect(x: 0, y: 30, width: 1408, height: 791)
        let extended = CGRect(x: -3, y: 30, width: 1416, height: 790)
        let rightClamped = CGRect(x: -3, y: 30, width: 1411, height: 790)
        let widthCapped = CGRect(x: -3, y: 30, width: 1408, height: 790)
        let constrained = CGRect(x: 0, y: 45, width: 1413, height: 765)
        let constrainedClamped = CGRect(x: 0, y: 45, width: 1408, height: 765)
        let halfTile = CGRect(x: 0, y: 30, width: 704, height: 791)
        let newDisplay = CGRect(x: -1280, y: -750, width: 1280, height: 720)

        equal(Geometry.hasOverhang(extended, in: usable), true)
        equal(Geometry.hasOverhang(usable, in: usable), false)
        equal(Geometry.lostOverhang(usable, in: usable, before: extended, usableBefore: usable), true)
        equal(Geometry.lostOverhang(rightClamped, in: usable, before: extended, usableBefore: usable), true)
        equal(Geometry.lostOverhang(widthCapped, in: usable, before: extended, usableBefore: usable), true)
        equal(Geometry.lostOverhang(constrainedClamped, in: usable, before: constrained, usableBefore: usable), true)
        equal(Geometry.lostOverhang(constrainedClamped.offsetBy(dx: 0, dy: 30), in: usable,
                                   before: constrained, usableBefore: usable), false)
        equal(Geometry.lostOverhang(newDisplay, in: newDisplay, before: extended, usableBefore: usable), true)
        equal(Geometry.lostOverhang(extended, in: usable, before: extended, usableBefore: usable), false)
        equal(Geometry.lostOverhang(halfTile, in: usable, before: extended, usableBefore: usable), false)
    }

    private static func testEdgeShift() {
        let screen = CGRect(x: -1440, y: 30, width: 1440, height: 800)
        let right = Geometry.filledFrame(in: screen, left: 0, right: 3)!
        let left = right.offsetBy(dx: -3, dy: 0)
        equal(Geometry.lostOverhang(left, in: screen, before: right, usableBefore: screen), true)
        equal(Geometry.shiftedToEdge(right, in: screen, before: left, usableBefore: screen), true)
        for other in [right, screen, left.offsetBy(dx: -2, dy: 0), left.offsetBy(dx: 0, dy: 4),
                      left.insetBy(dx: 0, dy: 10)] {
            equal(Geometry.shiftedToEdge(other, in: screen, before: right, usableBefore: screen), false)
        }
    }
}
