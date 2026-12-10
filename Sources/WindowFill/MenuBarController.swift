import AppKit
import ApplicationServices
import ServiceManagement

@available(macOS 15, *)
final class MenuBarController: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let enableLogin: Bool
    private let settings = UserDefaults.standard
    private let status = NSMenuItem()
    private let follow = NSMenuItem(title: "Follow macOS Fill", action: #selector(toggleFollowing), keyEquivalent: "")
    private let offsets = NSMenuItem(title: "Offsets…", action: #selector(editOffsets), keyEquivalent: "")
    private let accessibility = NSMenuItem(title: "Enable Accessibility…", action: #selector(requestAccess), keyEquivalent: "")
    private let login = NSMenuItem(title: "Launch at Login", action: #selector(toggleLogin), keyEquivalent: "")
    private var statusItem: NSStatusItem?
    private var accessCheck: Timer?
    private var lastResult: String?
    private var lastFilledWindow: WindowSnapshot?
    private var offsetsWindow: OffsetSettingsWindow?
    private var followsFill = true
    private var left: CGFloat = 0
    private var right: CGFloat = 3

    private lazy var follower = FillFollower { [weak self] snapshot in
        self?.applyFill(snapshot)
    }

    private init(enableLogin: Bool) {
        self.enableLogin = enableLogin
        super.init()
        settings.register(defaults: ["FollowsFill": true, "LeftOffset": 0.0, "RightOffset": 3.0])
        followsFill = settings.bool(forKey: "FollowsFill")
        left = CGFloat(settings.double(forKey: "LeftOffset"))
        right = CGFloat(settings.double(forKey: "RightOffset"))
    }

    static func run(enableLogin: Bool) {
        let app = NSApplication.shared
        let controller = MenuBarController(enableLogin: enableLogin)
        app.setActivationPolicy(.accessory)
        app.delegate = controller
        withExtendedLifetime(controller) { app.run() }
    }

    static var loginStatusDescription: String {
        switch SMAppService.mainApp.status {
        case .enabled: return "Enabled"
        case .requiresApproval: return "Needs approval in System Settings"
        case .notRegistered: return "Disabled"
        case .notFound: return "Unavailable"
        @unknown default: return "Unknown"
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let icon = NSImage(systemSymbolName: "macwindow", accessibilityDescription: "WindowFill")
        icon?.isTemplate = true
        item.button?.image = icon
        item.button?.toolTip = "WindowFill"

        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        status.isEnabled = false
        menu.addItem(status)
        menu.addItem(.separator())

        for action in [follow, offsets, accessibility, login] {
            action.target = self
            menu.addItem(action)
        }
        menu.addItem(.separator())
        let quit = NSMenuItem(title: "Quit WindowFill", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        quit.target = NSApplication.shared
        menu.addItem(quit)
        item.menu = menu
        statusItem = item

        let loginStatus = SMAppService.mainApp.status
        if enableLogin && loginStatus != .enabled && loginStatus != .requiresApproval {
            do {
                try SMAppService.mainApp.register()
            } catch {
                lastResult = "Login item: \(error.localizedDescription)"
            }
        }
        syncAccessibility()
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            self?.syncAccessibility()
        }
        RunLoop.main.add(timer, forMode: .common)
        accessCheck = timer
    }

    func applicationWillTerminate(_ notification: Notification) {
        follower.stop()
        accessCheck?.invalidate()
        if let statusItem { NSStatusBar.system.removeStatusItem(statusItem) }
    }

    func menuWillOpen(_ menu: NSMenu) {
        let trusted = AXIsProcessTrusted()
        if !followsFill {
            status.title = "Paused"
        } else if !trusted {
            status.title = "Accessibility access needed"
        } else {
            status.title = lastResult ?? "Watching for macOS Fill"
        }
        status.toolTip = lastResult
        follow.state = followsFill ? .on : .off
        offsets.title = "Offsets… (\(left.formatted()) / \(right.formatted()) pt)"
        accessibility.isHidden = trusted
        let launchStatus = SMAppService.mainApp.status
        login.state = launchStatus == .enabled ? .on : .off
        login.title = launchStatus == .requiresApproval ? "Approve Launch at Login…" : "Launch at Login"
    }

    @objc private func toggleFollowing() {
        followsFill.toggle()
        settings.set(followsFill, forKey: "FollowsFill")
        lastResult = nil
        syncAccessibility()
    }

    @objc private func editOffsets() {
        if let offsetsWindow {
            offsetsWindow.showWindow(nil)
            return
        }

        let frontmost = NSWorkspace.shared.frontmostApplication
        let externalWindow = frontmost?.processIdentifier == getpid()
            ? follower.lastExternalWindow
            : try? FocusedWindow()
        let restoreApp = externalWindow?.application ?? frontmost
        let target = externalWindow.flatMap { currentFilledWindow($0) }
        let controller = OffsetSettingsWindow(
            left: left,
            right: right,
            targetName: target?.window.appName,
            onSave: { [weak self] left, right in self?.saveOffsets(left: left, right: right, target: target) },
            onClose: { [weak self] in
                self?.offsetsWindow = nil
                if NSApplication.shared.isActive, let restoreApp, restoreApp.processIdentifier != getpid() {
                    restoreApp.activate()
                }
            }
        )
        offsetsWindow = controller
        controller.showWindow(nil)
        NSApplication.shared.activate(ignoringOtherApps: true)
    }

    private func saveOffsets(left: Double, right: Double, target: WindowSnapshot?) {
        self.left = CGFloat(left)
        self.right = CGFloat(right)
        settings.set(left, forKey: "LeftOffset")
        settings.set(right, forKey: "RightOffset")
        lastResult = nil

        // The settings window owns focus during editing. Resolve the captured
        // window directly and skip it if the user changed its placement.
        if followsFill, AXIsProcessTrusted(), let target,
           let current = try? WindowSnapshot(window: target.window),
           current.frame == target.frame, current.usable == target.usable {
            follower.applyFill(current)
        }
    }

    private func currentFilledWindow(_ window: FocusedWindow) -> WindowSnapshot? {
        guard followsFill, AXIsProcessTrusted(), let current = try? WindowSnapshot(window: window) else { return nil }
        if let lastFilledWindow, CFEqual(current.window.element, lastFilledWindow.window.element),
           current.frame == lastFilledWindow.frame, current.usable == lastFilledWindow.usable {
            return current
        }
        if Geometry.looksFilled(current.frame, in: current.usable) { return current }
        if let target = Geometry.filledFrame(in: current.usable, left: left, right: right),
           Geometry.matches(current.frame, target) {
            return current
        }
        return nil
    }

    @objc private func requestAccess() {
        let prompt = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        if !AXIsProcessTrustedWithOptions([prompt: true] as CFDictionary),
           let settingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(settingsURL)
        }
    }

    @objc private func toggleLogin() {
        do {
            let service = SMAppService.mainApp
            switch service.status {
            case .enabled:
                try service.unregister()
            case .requiresApproval:
                SMAppService.openSystemSettingsLoginItems()
            default:
                try service.register()
                if service.status == .requiresApproval {
                    SMAppService.openSystemSettingsLoginItems()
                }
            }
        } catch {
            let alert = NSAlert(error: error)
            NSApplication.shared.activate(ignoringOtherApps: true)
            alert.runModal()
        }
    }

    private func syncAccessibility() {
        if followsFill && AXIsProcessTrusted() {
            follower.start()
        } else {
            follower.stop()
        }
    }

    private func applyFill(_ snapshot: WindowSnapshot) -> WindowSnapshot? {
        do {
            let result = try WindowFill.fill(snapshot, left: left, right: right)
            lastFilledWindow = try? WindowSnapshot(window: snapshot.window)
            let appName = snapshot.window.appName
            lastResult = result == 0 ? "Filled \(appName)" : "\(appName) constrained the fill"
            return lastFilledWindow
        } catch {
            lastResult = error.localizedDescription
            return nil
        }
    }
}
