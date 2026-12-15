# WindowFill

When a macOS window fills the desktop, reaching for the scrollbar at the far right can grab the resize border instead. WindowFill adds a small, adjustable overhang to macOS’s built-in **Fill** to move that border out of the way while preserving space for the visible Dock and menu bar.

## Install the menu bar app

The prebuilt app is for Apple silicon Macs running macOS 15 or later. Download **WindowFill-macos-arm64.zip** from the [latest release](https://github.com/gptty/WindowFill/releases/latest) and unzip it.

1. Drag **WindowFill.app** into **Applications**, then open it. A window-shaped icon appears in the menu bar.
2. Click the icon and choose **Enable Accessibility…**. Turn on **WindowFill** in the settings that open. If it isn’t listed, use **+** to add it from **Applications**.
3. Turn on **Launch at Login** in the WindowFill menu if you want it to open automatically when you sign in.

Once the menu says **Watching for macOS Fill**, setup is complete. [Apple’s Accessibility instructions](https://support.apple.com/en-ie/guide/mac-help/mh43185/27/mac/27)

The prebuilt app uses ad-hoc signing. If macOS blocks the download, [build the app locally](#build-from-source). [Apple’s Gatekeeper guide](https://support.apple.com/en-us/102445)

## Everyday use

- **Fill a window.** Press **Fn–Control–F**, choose **Window → Fill**, or hover over the green button and choose **Fill**. WindowFill applies the offsets automatically. [Apple’s guide to window tiling](https://support.apple.com/guide/mac-help/tile-app-windows-mchlef287e5d/27/mac/27)
- **Use a Fill gesture.** If **Drag windows to menu bar to fill screen** is enabled, drag the window to the menu bar at the top of the screen and let go when the Fill preview appears. If **Window title bar double-click action** is set to **Fill**, double-click the window’s title bar. Both options are in **System Settings → Desktop & Dock**. [Apple’s Desktop & Dock settings](https://support.apple.com/en-mt/guide/mac-help/mchlp1119/27/mac/27)
- **Change the offsets.** Open **Offsets…** from the WindowFill icon. Enter the left and right values in points, then click **Save**. The app starts with **Left 0 / Right 3**. Enter `0` to keep an edge flush. If the window you opened settings from is still filled, Save updates it immediately. Future fills use the saved values.
- **Pause.** Uncheck **Follow macOS Fill** in the WindowFill menu. Check it again to resume.

## Installing from Terminal

The manual steps above are all you need. If you prefer a script, run this from the unzipped release or the source checkout:

```sh
sh App/install.sh
```

The script copies **WindowFill.app** to **Applications** and opens it with Launch at Login requested. Check the menu to confirm it’s enabled. If WindowFill was already open, use its **Launch at Login** menu item. You still grant Accessibility access in System Settings.

To install in your personal Applications folder, use `sh App/install.sh "$HOME/Applications"`. The script reuses the included signed app and builds it from source if the app bundle is missing. If there’s a different build at the destination, quit WindowFill and replace it in Finder.

## Troubleshooting

- **Accessibility is checked but WindowFill still needs access.** After replacing a locally signed build, remove the old WindowFill entry in **System Settings → Privacy & Security → Accessibility**, then use **+** to add the installed app and turn it on again. [Apple’s Accessibility instructions](https://support.apple.com/en-ie/guide/mac-help/mh43185/27/mac/27)
- **Apple Terminal snaps to a different width.** Terminal can round widths to whole text columns. Enable **Smooth resize** under **Terminal → Settings → Profiles → Window**, then open a new window with that profile. [Apple Terminal User Guide](https://support.apple.com/en-mt/guide/terminal/trmlwindw/mac)

## Optional CLI for diagnostics and automation

The menu bar app is the normal way to use WindowFill. The command line is available for inspecting display geometry, troubleshooting a specific window, or scripting a fill. Run these examples from the unzipped release. If you built from source, use `.build/release/windowfill` instead of `./bin/windowfill`.

```sh
./bin/windowfill --displays
./bin/windowfill --request-access
./bin/windowfill --delay 3 --dry-run --left 0 --right 5
```

`--displays` lists display bounds and usable frames without Accessibility access. `--dry-run` prints the requested frame without moving the window. Use the delay to focus the intended window before the command takes its measurements. Remove `--dry-run` to apply the fill. macOS may ask you to grant access to the CLI or its Terminal separately.

### Trace native Fill from the command line

```sh
./bin/windowfill --follow-fill --left 0 --right 3 --dry-run
```

Trigger Fill in the app you’re testing and read the result in Terminal. Press **Control-C** to stop. Omit `--dry-run` to apply offsets from the CLI. Pause the menu bar app first if you’re testing the CLI’s placement.

## Build from source

Building requires Apple’s Swift 5.9 or later toolchain from Xcode or Command Line Tools. The CLI supports macOS 12 or later. The menu bar app and `--follow-fill` require macOS 15 or later.

```sh
sh App/package.sh       # Build and sign WindowFill.app in this folder
swift build -c release  # Build the standalone CLI
sh Tests/run.sh         # Run the geometry tests
```

## Behavior and verification

WindowFill listens for macOS Accessibility events. It recognizes a focused window transitioning to the full usable frame or the standard eight-point inset used by tiled-window margins. It also reapplies the overhang when a newly opened window restores to one of those frames. Manually resizing to the same geometry can also trigger it. Half and quarter tiles are ignored, and simply switching to an already-filled window leaves it alone. Apps that report a substantially different frame or omit the relevant events can be missed.

Live tests triggered the actual Fill menu action in Apple Terminal and in two freshly activated AppKit test windows. The listener applied a three-point right overhang in each case and left a left-half tile alone.

If an extended window slides sideways until one edge snaps flush with the screen, WindowFill restores the offsets when it detects the move or the app becomes active again. This applies only to windows WindowFill has already extended and whose width and vertical placement remain unchanged.

After sleep, WindowFill checks windows it extended while running and restores overhangs that macOS clamped, including on windows behind another app. It retries briefly while the display settles and checks again when you switch desktops, in case a window on another desktop was unavailable during wake.

- WindowFill uses the display with the greatest overlap with the focused window. For an entirely off-screen window, it chooses the display nearest its center. Display and window coordinates are printed in the same global top-left coordinate system.
- The requested top and bottom edges come directly from the usable frame. A Dock or menu bar set to auto-hide retains macOS’s normal behavior. With side-by-side monitors, a side overhang can be visible on the neighboring display.
- WindowFill checks that the required Accessibility attributes are writable, moves and resizes the same focused window, and reads the result back. To extend the right edge, it moves the window left far enough to establish the requested width before placing it at its final position. Window minimum or maximum sizes, fixed-size dialogs, full-screen windows, and system placement rules can limit the result. A partially applied move can remain in place. The tool prints the achieved overhang on each side. It reports the specific edges that missed and returns status `2` for differences of more than half a point, with up to one point of clearance at the bottom allowed. Status `1` indicates a permission, input, or operational error.
- The window stays resizable. Scrollbar access depends on where the app draws its scrollbar, the resize hit area, and whether macOS accepts the overhang. On a representative app with a scrollbar, compare `Requested` and `Actual`, then try dragging the scrollbar and check that the bottom Dock and menu bar still reserve their usual space.

In live tests with a disposable AppKit window, the built-in display accepted the exact horizontal edges for both `3/3` and `0/5` point offsets. Its usable height was 791 points, and the window settled at 790. WindowFill accepts that one-point clearance. The Sidecar display above the primary accepted both three-point overhangs and placed the window 30 points below the top of the reported usable area. WindowFill identifies the top-edge difference and returns status `2`. These tests verified window placement. Scrollbar hit-testing remains unverified.

A first-run regression test used a disposable AppKit window that stopped resizing one point inside the right edge. The previous build left that edge inset. The revised build reached the requested five-point right overhang on the first invocation. Fresh-window checks also exercised both flag orders.

## Rectangle source review

An Ask Different thread describes the scrollbar problem and Rectangle’s negative-gap workaround. [Ask Different discussion](https://apple.stackexchange.com/questions/327958/how-to-disable-resize-window-on-mouse-over-edge)

Reviewed Rectangle’s `main` at commit [99bfa548](https://github.com/rxhanson/Rectangle/tree/99bfa5487867cea10961594d59a051359b0cc195). Both horizontal gap settings are signed `FloatDefault` values. Rectangle reads them with `UserDefaults.float(forKey:)`, adds the left gap to the frame’s x origin, and subtracts both gaps from its width. With both set to `-3`, the adjusted frame starts three points farther left and grows six points wider. [Defaults](https://github.com/rxhanson/Rectangle/blob/99bfa5487867cea10961594d59a051359b0cc195/Rectangle/Config/Defaults.swift#L394) · [ScreenDetection](https://github.com/rxhanson/Rectangle/blob/99bfa5487867cea10961594d59a051359b0cc195/Rectangle/General/ScreenDetection.swift#L456)

The normal maximize calculation returns that adjusted visible frame. The window manager runs the target through its placement pipeline. The standard mover flips to Accessibility coordinates, chooses the move/resize order to avoid intermediate screen violations, and can retry a size after moving. The setters wrap the origin and size as separate AX values and call `AXUIElementSetAttributeValue`. Rectangle also has Dock corrections, animation paths, and app-specific fallbacks. [MaximizeCalculation](https://github.com/rxhanson/Rectangle/blob/99bfa5487867cea10961594d59a051359b0cc195/Rectangle/WindowCalculation/MaximizeCalculation.swift) · [WindowManager](https://github.com/rxhanson/Rectangle/blob/99bfa5487867cea10961594d59a051359b0cc195/Rectangle/Managers/WindowManager.swift#L160) · [StandardWindowMover](https://github.com/rxhanson/Rectangle/blob/99bfa5487867cea10961594d59a051359b0cc195/Rectangle/WindowMover/StandardWindowMover.swift) · [AccessibilityElement](https://github.com/rxhanson/Rectangle/blob/99bfa5487867cea10961594d59a051359b0cc195/Rectangle/General/AccessibilityElement.swift#L160) · [AXExtension](https://github.com/rxhanson/Rectangle/blob/99bfa5487867cea10961594d59a051359b0cc195/Rectangle/Utilities/AXExtension.swift#L58)

The display conversion and separate native AX writes are appropriate for this one-shot command. A direct Swift implementation avoids running Rectangle’s larger placement pipeline or adding dependencies. WindowFill was written independently after reviewing Rectangle’s approach. Rectangle’s MIT license requires retaining its notice when distributing copies or substantial portions of its source. [Rectangle license](https://github.com/rxhanson/Rectangle/blob/99bfa5487867cea10961594d59a051359b0cc195/LICENSE)
