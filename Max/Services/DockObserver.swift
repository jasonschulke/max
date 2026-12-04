import AppKit
import Observation

/// Tracks the Dock's preferences and the geometry of the display it is on, refreshing when either changes.
@Observable
final class DockObserver {
    private(set) var dock = DockInfo()
    private(set) var screenFrame: CGRect = .zero
    private(set) var visibleFrame: CGRect = .zero

    @ObservationIgnored private var observers: [any NSObjectProtocol] = []
    @ObservationIgnored private var dockDisplayID: CGDirectDisplayID?
    @ObservationIgnored private var dockFrame: CGRect?

    /// Where the Dock's items really are (AppKit screen coordinates), when that is known and the Dock is showing.
    /// It overrides the reserved strip, which macOS can leave on a display the Dock is no longer on.
    func locate(dockFrame: CGRect?) {
        guard dockFrame != self.dockFrame else { return }
        self.dockFrame = dockFrame
        refresh()
    }

    init() {
        refresh()

        // Fires when displays change and when the Dock's reserved strip changes (size, position, auto-hide).
        observers.append(NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        })

        // Posted by the Dock whenever its preferences are written.
        observers.append(DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.apple.dock.prefchanged"), object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        })
    }

    func refresh() {
        let info = DockInfo(preferences: Self.dockPreferences())
        if info != dock { dock = info }

        guard let screen = dockScreen(orientation: info.orientation) else { return }
        if screen.frame != screenFrame { screenFrame = screen.frame }
        if screen.visibleFrame != visibleFrame { visibleFrame = screen.visibleFrame }
        watchForMisplacedStrip()
    }

    // MARK: Putting the Dock's strip back

    @ObservationIgnored private var stripTimer: Timer?
    @ObservationIgnored private var lastDockRestart: Date?
    /// Display changes settle over several seconds; the strip has to stay misplaced this long to count.
    private let stripSettleDelay = 6.0
    /// Never restart the Dock more often than this, whatever macOS reports.
    private let dockRestartInterval = 120.0

    private var stripIsMisplaced: Bool {
        guard let dockFrame else { return false }
        let geometry = NSScreen.screens.map { (frame: $0.frame, visibleFrame: $0.visibleFrame) }
        return DockGeometry.stripIsMisplaced(in: geometry, orientation: dock.orientation, dockFrame: dockFrame)
    }

    /// macOS can keep the Dock's strip reserved on a display the Dock has left, and reserve none where it is; other
    /// apps' windows then maximize under the Dock. Only restarting the Dock puts the strip right, so do that once the
    /// mismatch has lasted.
    private func watchForMisplacedStrip() {
        guard stripIsMisplaced else {
            stripTimer?.invalidate()
            stripTimer = nil
            return
        }
        guard stripTimer == nil else { return }
        stripTimer = Timer.scheduledTimer(withTimeInterval: stripSettleDelay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.stripTimer = nil
                self.refresh()
                guard self.stripIsMisplaced else { return }
                if let last = self.lastDockRestart, Date().timeIntervalSince(last) < self.dockRestartInterval { return }
                self.lastDockRestart = Date()
                self.stripTimer?.invalidate()
                self.stripTimer = nil
                // launchd starts the Dock again right away.
                let killall = Process()
                killall.executableURL = URL(fileURLWithPath: "/usr/bin/killall")
                killall.arguments = ["Dock"]
                try? killall.run()
            }
        }
    }

    /// The display reserving the Dock's strip. While the Dock auto-hides no display reserves one, so stay on
    /// the last display that did, falling back to the primary display (the first screen, origin 0,0).
    private func dockScreen(orientation: DockOrientation) -> NSScreen? {
        let screens = NSScreen.screens
        let geometry = screens.map { (frame: $0.frame, visibleFrame: $0.visibleFrame) }
        if let index = DockGeometry.dockScreenIndex(in: geometry, orientation: orientation, dockFrame: dockFrame) {
            dockDisplayID = screens[index].displayID
            return screens[index]
        }
        return screens.first { $0.displayID == dockDisplayID } ?? screens.first
    }

    private static let preferenceKeys = ["orientation", "autohide", "tilesize", "autohide-delay", "autohide-time-modifier"]

    private static func dockPreferences() -> [String: Any] {
        let domain = "com.apple.dock" as CFString
        CFPreferencesAppSynchronize(domain)
        var values: [String: Any] = [:]
        for key in preferenceKeys {
            if let value = CFPreferencesCopyAppValue(key as CFString, domain) {
                values[key] = value
            }
        }
        return values
    }
}

private extension NSScreen {
    var displayID: CGDirectDisplayID? {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }
}
