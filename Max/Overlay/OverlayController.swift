import AppKit
import Observation

/// Owns the overlay window and keeps it in sync with the settings, the Dock, and the displays.
final class OverlayController {
    private let store: SettingsStore
    private let dockObserver: DockObserver
    private let skinTracker: DockSkinTracker
    private let trash: TrashWatcher
    private let idle: IdleWatcher
    private let revealTracker = DockRevealTracker()
    private let window = OverlayWindow()
    private let backdrop: OverlayBackdropView
    private let skinView: DockSkinView
    /// Darkens the whole bar while the user is away; opaque, so the Dock beneath never shows through.
    private let dimView = NSView()
    private var observationTask: Task<Void, Never>?
    private var visibilityGeneration = 0
    private var hasApplied = false
    /// Where the window belongs, and whether it is animating there (moves then are expected).
    private var targetFrame: CGRect?
    private var isAnimatingFrame = false
    private var isForcingFrame = false
    private var lastSnapshot: Snapshot?
    private var observers: [any NSObjectProtocol] = []

    private let changeDuration = 0.25
    private let dragFadeDuration = 0.12

    init(store: SettingsStore, dockObserver: DockObserver, skinTracker: DockSkinTracker, trash: TrashWatcher, idle: IdleWatcher) {
        self.store = store
        self.dockObserver = dockObserver
        self.skinTracker = skinTracker
        self.trash = trash
        self.idle = idle
        let content = NSView(frame: NSRect(x: 0, y: 0, width: 1, height: 1))
        // The backdrop is laid out on every change: it fills the bar, not the headroom above it.
        backdrop = OverlayBackdropView(frame: content.bounds)
        skinView = DockSkinView(frame: content.bounds)
        skinView.autoresizingMask = [.width, .height]
        content.addSubview(backdrop)
        content.addSubview(skinView)
        dimView.wantsLayer = true
        dimView.layer?.backgroundColor = NSColor.black.cgColor
        dimView.alphaValue = 0
        content.addSubview(dimView)
        window.contentView = content

        // macOS can move the window itself while displays are added or removed (a tablet extending the desktop),
        // and nothing in the snapshot changes then, so put it back whenever it moves or the displays change.
        for name in [NSWindow.didMoveNotification, NSWindow.didResizeNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.restoreFrame() }
            })
        }
        observers.append(NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.restoreFrameAfterDisplayChange() }
        })
    }

    private func restoreFrame() {
        guard let targetFrame, !isAnimatingFrame, !isForcingFrame, window.frame != targetFrame else { return }
        // Not from inside the move notification itself: a move made there can be dropped by the window server
        // while AppKit goes on reporting the new frame, leaving the bar a Dock-height up.
        Task { [weak self] in self?.forceFrame() }
    }

    /// Puts the window where it belongs even when AppKit already reports it there: a one-point nudge and back
    /// makes the window server really move it.
    private func forceFrame() {
        guard let targetFrame, !isAnimatingFrame else { return }
        isForcingFrame = true
        window.setFrame(targetFrame.offsetBy(dx: 0, dy: 1), display: false)
        window.setFrame(targetFrame, display: true)
        isForcingFrame = false
    }

    /// Display changes settle over several seconds (the Dock itself goes away and comes back), and the bar can
    /// end up out of place with nothing in the snapshot changing. So for the next few seconds, re-read the Dock and
    /// lay the bar out again from scratch, as a click on the Dock would.
    private func restoreFrameAfterDisplayChange() {
        restoreFrame()
        Task { [weak self] in
            for delay in [300, 700, 1000, 1500, 2500, 4000] {
                try? await Task.sleep(for: .milliseconds(delay))
                guard let self else { return }
                self.dockObserver.refresh()
                self.skinTracker.refresh()
                if let snapshot = self.lastSnapshot { self.apply(snapshot) }
                self.forceFrame()
            }
        }
    }

    private struct Snapshot: Equatable {
        var configuration: OverlayConfiguration
        var isInteracting: Bool
        var dock: DockInfo
        var screenFrame: CGRect
        var visibleFrame: CGRect
        var isRevealed: Bool
        var isIdle: Bool
        var skin: Skin
    }

    /// What the skin needs from Apple's Dock; empty while not skinning.
    private struct Skin: Equatable {
        var items: [SkinItem] = []
        var canRead = false
        var isDragging = false
        var trashIsFull = false
        var dockFrame: CGRect?
    }

    func start() {
        observationTask?.cancel()
        observationTask = Task { [store, dockObserver, skinTracker, trash, idle, revealTracker] in
            // Emits the current snapshot first, then one per change (coalesced per run-loop turn).
            let snapshots = Observations {
                let configuration = store.configuration
                return Snapshot(
                    configuration: configuration,
                    isInteracting: store.isInteracting,
                    dock: dockObserver.dock,
                    screenFrame: dockObserver.screenFrame,
                    visibleFrame: dockObserver.visibleFrame,
                    isRevealed: revealTracker.isRevealed,
                    isIdle: configuration.dimsWhenIdle && idle.isIdle,
                    skin: configuration.skinsDock
                        ? Skin(items: skinTracker.items, canRead: skinTracker.isTrusted, isDragging: skinTracker.isDragging,
                               trashIsFull: trash.isFull, dockFrame: skinTracker.dockFrame)
                        : Skin()
                )
            }
            for await snapshot in snapshots {
                guard !Task.isCancelled else { break }
                self.apply(snapshot)
            }
        }
    }

    private func apply(_ snapshot: Snapshot) {
        let config = snapshot.configuration
        let animated = hasApplied && config.animationsEnabled && !snapshot.isInteracting
        defer { hasApplied = true }
        lastSnapshot = snapshot
        // An auto-hiding Dock waits past its display's edge, which can be on a neighboring display: no evidence then.
        // A change of display here comes back as a new snapshot.
        dockObserver.locate(dockFrame: snapshot.dock.autoHides ? nil : snapshot.skin.dockFrame)

        let thickness = DockGeometry.thickness(
            configuration: config, dock: snapshot.dock,
            screenFrame: snapshot.screenFrame, visibleFrame: snapshot.visibleFrame
        )
        let frame = DockGeometry.overlayFrame(
            thickness: thickness, orientation: snapshot.dock.orientation,
            screenFrame: snapshot.screenFrame, visibleFrame: snapshot.visibleFrame
        )
        // Skinning, the bar sits over Apple's Dock, opaque, drawing the Dock's items where the Dock draws them.
        // Until Max may read the Dock (Accessibility access), it stays behind the Dock instead.
        let skins = config.skinsDock && snapshot.skin.canRead
        // Bouncing icons hop past the bar, into clear, click-through headroom.
        let headroom = skins && config.bouncesOnLaunch ? max(20, thickness * 0.5) : 0
        let windowFrame = DockGeometry.windowFrame(bar: frame, headroom: headroom, orientation: snapshot.dock.orientation)
        setFrame(windowFrame, animated: animated)
        let barRect = frame.offsetBy(dx: -windowFrame.minX, dy: -windowFrame.minY)
        backdrop.frame = barRect
        dimView.frame = barRect
        idle.configure(enabled: config.dimsWhenIdle, after: config.idleDimMinutes * 60)
        setDimmed(snapshot.isIdle)

        if config.skinsDock { skinTracker.start() } else { skinTracker.stop() }
        skinTracker.dockRegion = frame
        backdrop.apply(config, orientation: snapshot.dock.orientation, opaque: skins)
        window.setCoversDock(skins)
        skinView.isHidden = !skins
        if skins {
            let style = DockSkinView.Style(
                iconScale: config.iconScale, showsIndicators: config.showsIndicators, marksFrontmost: config.marksFrontmostApp,
                showsBadges: config.showsBadges,
                bounces: config.bouncesOnLaunch, trashIsFull: snapshot.skin.trashIsFull, drifts: config.driftsIcons
            )
            // Only what is really on this display: the Dock can sit on another one, or hidden below its edge.
            let items = snapshot.skin.items.filter { $0.frame.intersects(snapshot.screenFrame) }
            skinView.update(items: items, orientation: snapshot.dock.orientation, style: style, barRect: barRect)
        }

        let followsDock = config.isEnabled && snapshot.dock.autoHides && config.mirrorsDockAutoHide
        if followsDock {
            let zone = DockGeometry.revealZone(orientation: snapshot.dock.orientation, screenFrame: snapshot.screenFrame, thickness: thickness)
            revealTracker.start(zone: zone, revealDelay: snapshot.dock.autoHideDelay)
        } else {
            revealTracker.stop()
        }

        let visible: Bool
        if !config.isEnabled {
            visible = false
        } else if skins, snapshot.skin.isDragging {
            // Step aside so the Dock's own drag feedback shows.
            visible = false
        } else if skins, let dockFrame = snapshot.skin.dockFrame, !dockFrame.intersects(snapshot.screenFrame) {
            // The Dock is on another display, or hidden off this one: there is nothing here to draw over.
            visible = false
        } else if snapshot.dock.autoHides {
            visible = config.mirrorsDockAutoHide && snapshot.isRevealed
        } else {
            visible = true
        }
        let duration = snapshot.skin.isDragging ? dragFadeDuration : snapshot.dock.autoHides ? snapshot.dock.autoHideDuration : changeDuration
        setVisible(visible, opacity: skins ? 1 : config.opacity, animated: animated, duration: duration)
    }

    /// Fades the bar down slowly when the user goes idle, and back up quickly when they return.
    private func setDimmed(_ dimmed: Bool) {
        let target: CGFloat = dimmed ? 0.45 : 0
        guard dimView.alphaValue != target else { return }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = dimmed ? 1.5 : 0.2
            dimView.animator().alphaValue = target
        }
    }

    private func setFrame(_ frame: CGRect, animated: Bool) {
        targetFrame = frame
        guard window.frame != frame else { return }
        if animated, window.isVisible {
            isAnimatingFrame = true
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = changeDuration
                context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                window.animator().setFrame(frame, display: true)
            }, completionHandler: { [weak self] in
                MainActor.assumeIsolated {
                    self?.isAnimatingFrame = false
                    self?.restoreFrame()
                }
            })
        } else {
            window.setFrame(frame, display: true)
        }
    }

    private func setVisible(_ visible: Bool, opacity: Double, animated: Bool, duration: Double) {
        visibilityGeneration += 1
        let generation = visibilityGeneration
        let target = CGFloat(opacity)

        if visible {
            if !window.isVisible {
                window.alphaValue = animated ? 0 : target
                window.orderFrontRegardless()
                // macOS can shift a window as it comes back on screen, out of the Dock's strip; put it back.
                Task { [weak self] in self?.forceFrame() }
            }
            if animated {
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = duration
                    window.animator().alphaValue = target
                }
            } else {
                window.alphaValue = target
            }
        } else {
            guard window.isVisible else { return }
            if animated {
                NSAnimationContext.runAnimationGroup({ context in
                    context.duration = duration
                    window.animator().alphaValue = 0
                }, completionHandler: { [weak self] in
                    MainActor.assumeIsolated {
                        // A show that started mid-fade bumps the generation; leave the window alone then.
                        guard let self, self.visibilityGeneration == generation else { return }
                        self.window.orderOut(nil)
                    }
                })
            } else {
                window.orderOut(nil)
            }
        }
    }
}
