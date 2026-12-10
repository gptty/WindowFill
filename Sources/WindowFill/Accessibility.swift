import AppKit
import ApplicationServices

struct FillError: LocalizedError {
    let message: String
    var errorDescription: String? { message }

    init(_ message: String) {
        self.message = message
    }
}

struct FocusedWindow {
    let appName: String
    let bundleIdentifier: String?
    let application: NSRunningApplication
    let element: AXUIElement

    init() throws {
        guard let app = NSWorkspace.shared.frontmostApplication else {
            throw FillError("No frontmost app in this desktop session.")
        }
        appName = app.localizedName ?? "PID \(app.processIdentifier)"
        bundleIdentifier = app.bundleIdentifier
        application = app
        let application = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(application, 2)
        let value: CFTypeRef
        do {
            value = try Self.read(kAXFocusedWindowAttribute, from: application)
        } catch {
            throw FillError("\(appName) has no available focused window. \(error.localizedDescription)")
        }
        guard CFGetTypeID(value) == AXUIElementGetTypeID() else {
            throw FillError("\(appName) did not return a valid focused window.")
        }
        element = value as! AXUIElement
        AXUIElementSetMessagingTimeout(element, 2)

        if let fullScreen = try? Self.read("AXFullScreen", from: element),
           (fullScreen as? NSNumber)?.boolValue == true {
            throw FillError("Exit full screen in \(appName) before filling its window.")
        }
    }

    func frame() throws -> CGRect {
        var position = CGPoint.zero
        var size = CGSize.zero
        let positionValue = try geometryValue(kAXPositionAttribute)
        let sizeValue = try geometryValue(kAXSizeAttribute)
        guard AXValueGetValue(positionValue, .cgPoint, &position),
              AXValueGetValue(sizeValue, .cgSize, &size),
              position.x.isFinite, position.y.isFinite,
              size.width.isFinite, size.height.isFinite,
              size.width > 0, size.height > 0,
              (position.x + size.width).isFinite, (position.y + size.height).isFinite else {
            throw FillError("\(appName) reported an invalid window frame.")
        }
        return CGRect(origin: position, size: size)
    }

    var canRestoreOverhang: Bool {
        [kAXMinimizedAttribute, "AXFullScreen"].allSatisfy { attribute in
            let value = (try? Self.read(attribute, from: element)) as? NSNumber
            return value?.boolValue != true
        }
    }

    func apply(_ target: CGRect, from original: CGRect,
               usableRight: CGFloat) throws -> (frame: CGRect, writeErrors: [String]) {
        var current = original
        var writeErrors = [String]()

        func move(to position: CGPoint) throws {
            guard current.origin != position else { return }
            var origin = position
            write(kAXPositionAttribute, AXValueCreate(.cgPoint, &origin), recordingIn: &writeErrors)
            current = try frame()
        }

        let resizeOrigin = Geometry.resizeOrigin(for: target, usableRight: usableRight)

        // Establish the requested width before placing the right border.
        // A second pass covers constraints that change after the window moves.
        for _ in 0..<2 {
            if !Geometry.needsPlacement(current, target) { break }

            let previous = current
            if current.size != target.size {
                try move(to: resizeOrigin)
                if current.size != target.size {
                    var size = target.size
                    write(kAXSizeAttribute, AXValueCreate(.cgSize, &size), recordingIn: &writeErrors)
                    current = try frame()
                }
            }
            try move(to: target.origin)
            if current == previous { break }
        }
        return (current, writeErrors)
    }

    func checkSettable(from original: CGRect, to target: CGRect) throws {
        // Check both needed operations before making any change.
        if original.origin != target.origin { try requireSettable(kAXPositionAttribute) }
        if original.size != target.size { try requireSettable(kAXSizeAttribute) }
    }

    private static func read(_ attribute: String, from element: AXUIElement) throws -> CFTypeRef {
        var value: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        guard result == .success, let value else {
            throw FillError("Reading \(attribute) failed (\(result.explanation)).")
        }
        return value
    }

    private func geometryValue(_ attribute: String) throws -> AXValue {
        let value = try Self.read(attribute, from: element)
        guard CFGetTypeID(value) == AXValueGetTypeID() else {
            throw FillError("\(appName) returned an invalid \(attribute) value.")
        }
        return value as! AXValue
    }

    private func requireSettable(_ attribute: String) throws {
        var settable = DarwinBoolean(false)
        let result = AXUIElementIsAttributeSettable(element, attribute as CFString, &settable)
        guard result == .success else {
            throw FillError("Checking \(attribute) for \(appName) failed (\(result.explanation)).")
        }
        guard settable.boolValue else {
            throw FillError("\(appName) does not allow changing this window's \(attribute).")
        }
    }

    private func write(_ attribute: String, _ value: AXValue?, recordingIn errors: inout [String]) {
        guard let value else {
            errors.append("Could not encode \(attribute).")
            return
        }
        let result = AXUIElementSetAttributeValue(element, attribute as CFString, value)
        if result != .success {
            errors.append("Writing \(attribute) failed (\(result.explanation)).")
        }
    }
}

private extension AXError {
    var explanation: String {
        switch self {
        case .apiDisabled: return "Accessibility access is disabled"
        case .attributeUnsupported: return "attribute unsupported"
        case .cannotComplete: return "app could not complete the request or timed out"
        case .invalidUIElement: return "window or app is no longer available"
        case .noValue: return "no value"
        case .success: return "no value returned"
        default: return "Accessibility error \(rawValue)"
        }
    }
}
