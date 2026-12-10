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
    private let onFill: (WindowSnapshot) -> WindowSnapshot?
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
    private var createdWindows: [AXUIElement] = []
    private var activationObserver: NSObjectProtocol?
    private var activationCheck: Timer?
    private var startedAt: Date?
    private var sleepObservers: [NSObjectProtocol] = []
    private var extendedWindows: [WindowSnapshot] = []
    private var sleepingWindows: [WindowSnapshot]?
    private var wakeCheck: DispatchWorkItem?

    init(onFill: @escaping (WindowSnapshot) -> WindowSnapshot?) {
        self.onFill = onFill
    }

    func start() {
        guard activationObserver == nil else { return }
        startedAt = Date()
        let center = NSWorkspace.shared.notificationCenter
        activationObserver = center.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] _ in
            self?.observeFrontmostApp()
        }
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification] {
            sleepObservers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.rememberBeforeSleep()
            })
        }
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification] {
            sleepObservers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.scheduleWakeCheck(after: 0.9, retry: true)
            })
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
        sleepObservers.forEach(NSWorkspace.shared.notificationCenter.removeObserver)
        sleepObservers.removeAll()
        wakeCheck?.cancel()
        wakeCheck = nil
        sleepingWindows = nil
        extendedWindows.removeAll()
        stopObserving()
        observedPID = nil
        previous = nil
        lastExternalWindow = nil
        startedAt = nil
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
        let result = AXObserverCreate(app.processIdentifier, { _, element, notification, context in
            guard let context else { return }
            Unmanaged<FillFollower>.fromOpaque(context).takeUnretainedValue()
                .receive(notification as String, element: element)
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

        // A relaunched app can restore its first window before AX observation
        // attaches. Only treat that first snapshot as new for a recent launch.
        if let startedAt, let launchDate = app.launchDate, launchDate >= startedAt,
           Date().timeIntervalSince(launchDate) < 3,
           let previous {
            createdWindows.append(previous.window.element)
            queueSettledCheck()
        }
    }

    private func stopObserving() {
        pending?.cancel()
        pending = nil
        createdWindows.removeAll()
        if let observer {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
        }
        observer = nil
    }

    private func receive(_ notification: String, element: AXUIElement) {
        if notification == kAXWindowCreatedNotification {
            createdWindows.append(element)
        } else if notification == kAXFocusedWindowChangedNotification {
            let current = try? WindowSnapshot()
            if let current, let previous, CFEqual(current.window.element, previous.window.element) {
                return
            }
            previous = current
        }
        queueSettledCheck()
    }

    private func queueSettledCheck() {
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
        let created = createdWindows
        createdWindows.removeAll()
        guard let current, current.window.application.processIdentifier == observedPID,
              Geometry.looksFilled(current.frame, in: current.usable) else { return }
        let isNewWindow = created.contains { CFEqual($0, current.window.element) }
        let becameFilled = old.map {
            CFEqual($0.window.element, current.window.element) && !Geometry.looksFilled($0.frame, in: $0.usable)
        } ?? false
        guard isNewWindow || becameFilled else { return }

        let applied = applyFill(current)
        // Record the applied frame so our own AX events do not trigger another fill.
        previous = applied ?? current
    }

    @discardableResult
    func applyFill(_ snapshot: WindowSnapshot) -> WindowSnapshot? {
        let applied = onFill(snapshot)
        extendedWindows.removeAll {
            $0.window.application.isTerminated || CFEqual($0.window.element, snapshot.window.element)
        }
        if let applied, Geometry.hasOverhang(applied.frame, in: applied.usable) {
            extendedWindows.append(applied)
        }
        return applied
    }

    private func rememberBeforeSleep() {
        guard sleepingWindows == nil else { return }
        extendedWindows = extendedWindows.filter { saved in
            guard !saved.window.application.isTerminated,
                  let current = try? WindowSnapshot(window: saved.window) else { return false }
            return (current.usable == saved.usable && Geometry.matches(current.frame, saved.frame))
                || Geometry.lostOverhang(current.frame, in: current.usable,
                                         before: saved.frame, usableBefore: saved.usable)
        }
        sleepingWindows = extendedWindows
    }

    private func scheduleWakeCheck(after delay: TimeInterval, retry: Bool) {
        guard let sleepingWindows, !sleepingWindows.isEmpty else {
            self.sleepingWindows = nil
            return
        }
        wakeCheck?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.wakeCheck = nil
            for saved in sleepingWindows {
                guard !saved.window.application.isTerminated, !saved.window.application.isHidden,
                      saved.window.canRestoreOverhang,
                      let current = try? WindowSnapshot(window: saved.window),
                      Geometry.lostOverhang(current.frame, in: current.usable,
                                            before: saved.frame, usableBefore: saved.usable) else { continue }
                self.applyFill(current)
            }
            if retry {
                // The display layout can be reconfigured again after waking.
                self.scheduleWakeCheck(after: 1.6, retry: false)
            } else {
                self.sleepingWindows = nil
            }
        }
        wakeCheck = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }
}
