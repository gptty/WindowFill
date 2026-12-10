import AppKit
import ApplicationServices

@main
enum WindowFill {
    private static let help = """
    Usage: windowfill [--left POINTS] [--right POINTS] [--delay SECONDS] [--dry-run]
           windowfill --follow-fill [--left POINTS] [--right POINTS] [--dry-run]
           windowfill --displays | --request-access | --help

    Fill the frontmost window, preserving the display's usable height.
    --left, --right    Horizontal extension in points (default 3 each, minimum 0).
    --delay            Wait 0–60 seconds before selecting the frontmost window.
    --dry-run          Print the current and requested frames without moving the window.
    --follow-fill      Apply offsets when the focused window reaches a macOS Fill frame.
    --displays         Print active display bounds and usable frames without Accessibility.
    --request-access   Ask macOS to prompt for Accessibility access.

    Exit status: 0 success, 1 error, 2 window did not reach the requested frame.
    """

    static func main() {
        do {
            exit(try run(Array(CommandLine.arguments.dropFirst())))
        } catch {
            report(error.localizedDescription)
            exit(1)
        }
    }

    private static func run(_ arguments: [String]) throws -> Int32 {
        if Bundle.main.bundleIdentifier == "local.windowfill.app" {
            guard #available(macOS 15, *) else {
                throw FillError("The WindowFill app requires macOS 15 or later.")
            }
            if arguments == ["--login-status"] {
                print(MenuBarController.loginStatusDescription)
                return 0
            }
            MenuBarController.run(enableLogin: arguments.contains("--enable-login"))
            return 0
        }

        switch arguments {
        case ["--help"], ["-h"]:
            print(help)
            return 0
        case ["--request-access"]:
            let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
            guard AXIsProcessTrustedWithOptions([key: true] as CFDictionary) else {
                throw permissionError
            }
            print("Accessibility access is enabled.")
            return 0
        case ["--displays"]:
            let screens = NSScreen.screens
            guard let primary = screens.first else { throw FillError("No active displays.") }
            for (index, screen) in screens.enumerated() {
                let bounds = Geometry.flip(screen.frame, primaryTop: primary.frame.maxY)
                let usable = Geometry.flip(screen.visibleFrame, primaryTop: primary.frame.maxY)
                print("Display \(index + 1) (\(screen.localizedName)): bounds \(describe(bounds)), usable \(describe(usable))")
            }
            return 0
        default:
            break
        }

        let options = try Options(arguments)
        guard AXIsProcessTrusted() else { throw permissionError }
        if options.delay > 0 { Thread.sleep(forTimeInterval: options.delay) }

        if options.followFill {
            guard #available(macOS 15, *) else {
                throw FillError("--follow-fill requires macOS 15 or later.")
            }
            let follower = FillFollower { snapshot in
                defer { fflush(stdout) }
                do {
                    _ = try fill(snapshot, left: options.left, right: options.right, dryRun: options.dryRun)
                    return options.dryRun ? nil : try WindowSnapshot(window: snapshot.window)
                } catch {
                    report(error.localizedDescription)
                    return nil
                }
            }
            print("Watching for macOS Fill. Press Control-C to stop.")
            fflush(stdout)
            let application = NSApplication.shared
            application.setActivationPolicy(.prohibited)
            follower.start()
            defer { follower.stop() }
            application.run()
            return 0
        }

        return try fill(WindowSnapshot(), left: options.left, right: options.right, dryRun: options.dryRun)
    }

    static func fill(_ snapshot: WindowSnapshot, left: CGFloat, right: CGFloat, dryRun: Bool = false) throws -> Int32 {
        let window = snapshot.window
        let original = snapshot.frame
        let usable = snapshot.usable
        guard let target = Geometry.filledFrame(in: usable, left: left, right: right) else {
            throw FillError("The usable display frame and offsets do not produce a valid window frame.")
        }
        print("Window: \(window.appName), display: \(snapshot.displayNumber) (\(snapshot.displayName))")
        print("Usable:    \(describe(usable))")
        print("Current:   \(describe(original))")
        print("Requested: \(describe(target))")
        if dryRun { return 0 }

        if Geometry.needsPlacement(original, target) {
            try window.checkSettable(from: original, to: target)
        }
        let result = try window.apply(target, from: original, usableRight: usable.maxX)
        print("Actual:    \(describe(result.frame))")
        let leftOverhang = usable.minX - result.frame.minX
        let rightOverhang = result.frame.maxX - usable.maxX
        print("Overhang:  left \(leftOverhang) pt, right \(rightOverhang) pt (negative means inset)")

        let mismatch = Geometry.mismatchedEdges(of: result.frame, against: target)
        if !mismatch.isEmpty {
            for error in result.writeErrors { report(error) }
            let details = mismatch.map { edge, delta in
                let direction = switch edge {
                case "left", "right": delta < 0 ? "left of" : "right of"
                default: delta < 0 ? "above" : "below"
                }
                return "\(edge) edge \(abs(delta)) pt \(direction) the target"
            }
            report("Window placement differs. \(details.joined(separator: ", ")).")
            if window.bundleIdentifier == "com.apple.Terminal",
               abs(result.frame.width - target.width) > 0.5 {
                report("Terminal can round widths to whole columns. Enable Smooth resize in Terminal > Settings > Profiles > Window, then open a new window with that profile.")
            }
            return 2
        }
        return 0
    }

    private static var permissionError: FillError {
        FillError("Accessibility access is required. Run windowfill --request-access, "
            + "enable the indicated entry under System Settings > Privacy & Security > Accessibility, then retry.")
    }

    private static func describe(_ frame: CGRect) -> String {
        "(x: \(frame.minX), y: \(frame.minY), width: \(frame.width), height: \(frame.height))"
    }

    private static func report(_ message: String) {
        FileHandle.standardError.write(Data("windowfill: \(message)\n".utf8))
    }
}

private struct Options {
    var left: CGFloat = 3
    var right: CGFloat = 3
    var delay: TimeInterval = 0
    var dryRun = false
    var followFill = false

    init(_ arguments: [String]) throws {
        var iterator = arguments.makeIterator()
        while let option = iterator.next() {
            switch option {
            case "--dry-run":
                dryRun = true
            case "--follow-fill":
                followFill = true
            case "--left", "--right", "--delay":
                guard let input = iterator.next(), let value = Double(input),
                      value.isFinite, value >= 0 else {
                    throw FillError("\(option) requires a finite, nonnegative number. See --help.")
                }
                switch option {
                case "--left": left = CGFloat(value)
                case "--right": right = CGFloat(value)
                default:
                    guard value <= 60 else { throw FillError("--delay must be at most 60 seconds.") }
                    delay = value
                }
            default:
                throw FillError("Unknown option '\(option)'. See --help.")
            }
        }
    }
}
