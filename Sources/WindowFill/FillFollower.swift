import AppKit
import ApplicationServices

struct WindowSnapshot {
    let window: FocusedWindow
    let frame: CGRect
    let usable: CGRect
    let displayNumber: Int
    let displayName: String

    init() throws {
        try self.init(window: FocusedWindow())
    }

    init(window: FocusedWindow) throws {
        self.window = window
        frame = try window.frame()
        let screens = NSScreen.screens
        guard let primary = screens.first else { throw FillError("No active displays.") }
        let primaryTop = primary.frame.maxY
        guard let index = Geometry.displayIndex(
            for: frame, in: screens.map({ Geometry.flip($0.frame, primaryTop: primaryTop) })
        ) else { throw FillError("No active displays.") }

        let screen = screens[index]
        usable = Geometry.flip(screen.visibleFrame, primaryTop: primaryTop)
        displayNumber = index + 1
        displayName = screen.localizedName
    }
}

final class FillFollower {
    private let onFill: (WindowSnapshot) -> Void
    private var observer: AXObserver?
    private var observedPID: pid_t?
    private(set) var lastExternalWindow: FocusedWindow?
    private var previous: WindowSnapshot? {
        didSet {
            if let window = previous?.window, window.application.processIdentifier != getpid() {
                lastExternalWindow = window
            }
        }
    }
    private var pending: DispatchWorkItem?
    private var activationObserver: NSObjectProtocol?
    private var activationCheck: Timer?

    init(onFill: @escaping (WindowSnapshot) -> Void) {
        self.onFill = onFill
    }

    func start() {
        guard activationObserver == nil else { return }
        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] _ in
            self?.observeFrontmostApp()
        }
        // A command-line process can miss a workspace activation notification.
        // Check the frontmost PID as a fallback, without polling window frames.
        let activationCheck = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in
            self?.observeFrontmostApp()
        }
        self.activationCheck = activationCheck
        RunLoop.main.add(activationCheck, forMode: .common)
        observeFrontmostApp()
    }

    func stop() {
        activationCheck?.invalidate()
        activationCheck = nil
        if let activationObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(activationObserver)
        }
        activationObserver = nil
        stopObserving()
        observedPID = nil
        previous = nil
        lastExternalWindow = nil
    }

    private func observeFrontmostApp() {
        let app = NSWorkspace.shared.frontmostApplication
        guard app?.processIdentifier != observedPID else { return }
        stopObserving()
        observedPID = app?.processIdentifier
        previous = nil

        // Opening our settings must not replace the last external window.
        guard let app, app.processIdentifier != getpid() else { return }
        lastExternalWindow = nil
        var newObserver: AXObserver?
        let result = AXObserverCreate(app.processIdentifier, { _, _, notification, context in
            guard let context else { return }
            Unmanaged<FillFollower>.fromOpaque(context).takeUnretainedValue()
                .receive(notification as String)
        }, &newObserver)
        guard result == .success, let newObserver else { return }

        let application = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(application, 0.25)
        let context = Unmanaged.passUnretained(self).toOpaque()
        let geometryEvents = [kAXWindowMovedNotification, kAXWindowResizedNotification,
                              kAXMovedNotification, kAXResizedNotification]
        let registrations = geometryEvents.map {
            AXObserverAddNotification(newObserver, application, $0 as CFString, context)
        }
        guard registrations.contains(.success) else {
            // Newly active apps may not have their Accessibility server ready.
            if registrations.contains(.cannotComplete) { observedPID = nil }
            return
        }
        AXObserverAddNotification(newObserver, application, kAXFocusedWindowChangedNotification as CFString, context)
        AXObserverAddNotification(newObserver, application, kAXWindowCreatedNotification as CFString, context)
        previous = try? WindowSnapshot()
        observer = newObserver
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(newObserver), .defaultMode)
    }

    private func stopObserving() {
        pending?.cancel()
        pending = nil
        if let observer {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
        }
        observer = nil
    }

    private func receive(_ notification: String) {
        if notification == kAXFocusedWindowChangedNotification || notification == kAXWindowCreatedNotification {
            let current = try? WindowSnapshot()
            if let current, let previous, CFEqual(current.window.element, previous.window.element) {
                return
            }
            pending?.cancel()
            pending = nil
            previous = current
            return
        }

        // Native Fill animates and can emit several resize events per frame.
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.checkSettledFrame() }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }

    private func checkSettledFrame() {
        pending = nil
        let old = previous
        let current = try? WindowSnapshot()
        previous = current
        guard let old, let current,
              CFEqual(old.window.element, current.window.element),
              !Geometry.looksFilled(old.frame, in: old.usable),
              Geometry.looksFilled(current.frame, in: current.usable) else { return }

        onFill(current)
        // Record the applied frame so our own AX events do not trigger another fill.
        previous = (try? WindowSnapshot()) ?? current
    }
}
