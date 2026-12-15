import AppKit
import ApplicationServices
import os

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
    private static let wakeRetryDelays: [TimeInterval] = [0.8, 1.7, 2.5, 5, 5]
    private let edgeLog = Logger(subsystem: "local.windowfill.app", category: "EdgeRecovery")
    private var lastCorrection: (element: AXUIElement, time: TimeInterval)?
    private let wakeLog = Logger(subsystem: "local.windowfill.app", category: "WakeRecovery")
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
    private var displayObserver: NSObjectProtocol?
    private var spaceObserver: NSObjectProtocol?
    private var extendedWindows: [WindowSnapshot] = []
    private var isSleeping = false
    private var wakeCheck: DispatchWorkItem?
    private var spaceCheck: DispatchWorkItem?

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
                self?.prepareForSleep()
            })
        }
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification,
                     NSWorkspace.sessionDidBecomeActiveNotification] {
            sleepObservers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.beginWakeRecovery()
            })
        }
        displayObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            guard let self, !self.isSleeping else { return }
            self.beginWakeRecovery()
        }
        spaceObserver = center.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            self?.queueSpaceRecovery()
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
        if let displayObserver { NotificationCenter.default.removeObserver(displayObserver) }
        displayObserver = nil
        if let spaceObserver { NSWorkspace.shared.notificationCenter.removeObserver(spaceObserver) }
        spaceObserver = nil
        cancelRecoveryChecks()
        isSleeping = false
        lastCorrection = nil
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

        // A background app can shift while its AX observer is detached.
        if let previous, shiftedPlacement(previous) != nil { queueSettledCheck() }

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

    private func shiftedPlacement(_ current: WindowSnapshot) -> WindowSnapshot? {
        extendedWindows.first {
            CFEqual($0.window.element, current.window.element)
                && Geometry.shiftedToEdge(current.frame, in: current.usable,
                                          before: $0.frame, usableBefore: $0.usable)
        }
    }

    private func checkSettledFrame() {
        pending = nil
        let old = previous
        let current = try? WindowSnapshot()
        previous = current
        let created = createdWindows
        createdWindows.removeAll()
        guard let current, current.window.application.processIdentifier == observedPID, !isSleeping else { return }
        if !Geometry.looksFilled(current.frame, in: current.usable) {
            if let saved = shiftedPlacement(current) {
                let now = ProcessInfo.processInfo.systemUptime
                if let lastCorrection, CFEqual(lastCorrection.element, current.window.element),
                   now - lastCorrection.time < 3 { return }
                guard current.window.canRestoreOverhang else { return }
                lastCorrection = (current.window.element, now)
                // Keep the successful placement if the app refuses the move.
                let applied = onFill(current)
                let restored = applied.map { Geometry.matches($0.frame, saved.frame) } ?? false
                if restored, let applied {
                    rememberPlacement(applied)
                    previous = applied
                }
                edgeLog.notice("Edge shift for PID \(current.window.application.processIdentifier, privacy: .public), restored: \(restored, privacy: .public)")
                return
            }
            // Forget a window that was moved out of its Fill placement during
            // normal use. Intermediate frames during wake can still settle.
            if wakeCheck == nil && spaceCheck == nil {
                extendedWindows.removeAll { saved in
                    CFEqual(saved.window.element, current.window.element)
                        && !Geometry.matches(current.frame, saved.frame)
                        && !Geometry.lostOverhang(current.frame, in: current.usable,
                                                  before: saved.frame, usableBefore: saved.usable)
                }
            }
            return
        }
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
        guard let applied = onFill(snapshot) else { return nil }
        rememberPlacement(applied)
        return applied
    }

    private func rememberPlacement(_ snapshot: WindowSnapshot) {
        extendedWindows.removeAll {
            $0.window.application.isTerminated || CFEqual($0.window.element, snapshot.window.element)
        }
        if Geometry.hasOverhang(snapshot.frame, in: snapshot.usable) {
            extendedWindows.append(snapshot)
        }
    }

    private func prepareForSleep() {
        isSleeping = true
        cancelRecoveryChecks()
        // Keep the last successful placements. AX can already be unavailable
        // when the sleep event arrives, and some wakes arrive without it.
    }

    private func beginWakeRecovery() {
        isSleeping = false
        cancelRecoveryChecks()
        extendedWindows.removeAll { $0.window.application.isTerminated }
        wakeLog.notice("Wake recovery checking \(self.extendedWindows.count, privacy: .public) tracked windows")
        guard !extendedWindows.isEmpty else { return }
        scheduleWakeCheck(Self.wakeRetryDelays[...])
    }

    private func scheduleWakeCheck(_ remaining: ArraySlice<TimeInterval>) {
        guard let delay = remaining.first else {
            wakeCheck = nil
            return
        }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.restoreClampedWindows(reason: "Wake")
            self.scheduleWakeCheck(remaining.dropFirst())
        }
        wakeCheck = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func cancelRecoveryChecks() {
        wakeCheck?.cancel()
        wakeCheck = nil
        spaceCheck?.cancel()
        spaceCheck = nil
    }

    private func queueSpaceRecovery() {
        guard !isSleeping, !extendedWindows.isEmpty else { return }
        spaceCheck?.cancel()
        // An inactive Space's windows can become readable only after the
        // switch has finished, even long after the wake retries ended.
        scheduleSpaceCheck(after: 0.65, retry: true)
    }

    private func scheduleSpaceCheck(after delay: TimeInterval, retry: Bool) {
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.restoreClampedWindows(reason: "Desktop switch")
            if retry {
                self.scheduleSpaceCheck(after: 1.35, retry: false)
            } else {
                self.spaceCheck = nil
            }
        }
        spaceCheck = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func restoreClampedWindows(reason: String) {
        extendedWindows.removeAll { $0.window.application.isTerminated }
        var readable = 0
        var candidates = 0
        var restored = 0
        let tracked = extendedWindows.count
        for saved in extendedWindows {
            guard !saved.window.application.isHidden, saved.window.canRestoreOverhang,
                  let current = try? WindowSnapshot(window: saved.window) else { continue }
            readable += 1
            guard Geometry.lostOverhang(current.frame, in: current.usable,
                                        before: saved.frame, usableBefore: saved.usable) else { continue }
            candidates += 1
            // Keep the original placement if an early write is ignored.
            if let applied = onFill(current),
               Geometry.hasOverhang(applied.frame, in: applied.usable),
               !Geometry.isMissingOverhang(applied.frame, in: applied.usable,
                                           before: saved.frame, usableBefore: saved.usable) {
                rememberPlacement(applied)
                restored += 1
            }
        }
        wakeLog.notice("\(reason, privacy: .public) recovery read \(readable, privacy: .public) of \(tracked, privacy: .public) tracked windows and restored \(restored, privacy: .public) of \(candidates, privacy: .public) clamped windows")
    }
}
