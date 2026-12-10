import AppKit
import FerryKit

/// Knows which windows exist on the host, moves them onto the stage and back,
/// and reports what is on the stage.
final class WindowDirector {
    private let stage: Stage
    /// Where each pulled window was before it was moved to the stage.
    private var home: [CGWindowID: (pid: pid_t, frame: CGRect)] = [:]
    /// Each pulled window's close button, measured from its top-left corner.
    private var closeButtons: [CGWindowID: CGRect] = [:]
    private let lock = NSLock()
    private var appNames: [pid_t: AppInfo] = [:]
    private struct AppInfo {
        var name: String
        var bundleID: String?
        /// The system's furniture: never on the client.
        var chrome: Bool
        /// Neither Apple's nor an input method: its floating windows on the
        /// stage are its own business unless it has a window there.
        var foreign: Bool
    }
    /// Apps whose floating windows sit on the stage without belonging to
    /// anything fetched: a dictation app's bar that follows the display in
    /// use, say. Kept out of the picture and the list of the stage's apps.
    private var overlayApps: Set<pid_t> = []
    /// Called off the main queue when `overlayApps` changes.
    var onOverlaysChanged: ((Set<pid_t>) -> Void)?
    /// The app that was in front on the host before the first window was
    /// pulled. Pulling a window brings its app forward; when the session ends
    /// this one gets the keyboard back.
    private var frontBefore: NSRunningApplication?

    /// What became of a pulled window that is no longer on the stage.
    private enum Absence {
        /// Being found out; until then the window is reported as still there.
        case checking(since: Double)
        case minimized(checked: Double)
    }
    private var absent: [CGWindowID: Absence] = [:]
    /// How each pulled window looked when it was last seen on the stage.
    private var lastSeen: [CGWindowID: StageWindow] = [:]
    private let absenceQueue = DispatchQueue(label: "ferry.absence", qos: .userInitiated)

    /// The part of the stage a client with a small screen is looking at, in
    /// global coordinates: where it last asked for its window to be. Nil for
    /// a client that sees the whole stage.
    private var lookedAt: CGRect?
    /// Windows that opened by themselves and have been brought into that
    /// part of the stage, or found to be there already.
    private var arranged: Set<CGWindowID> = []

    /// Where the windows that existed before the stage were then. macOS
    /// remembers, for every arrangement of displays it has seen, where each
    /// window was, and puts windows back there when the arrangement returns.
    /// A stage is such an arrangement: a window that was fetched once comes
    /// back to the stage by itself the next time one is made, though nobody
    /// asked for it. Those are sent home again; see `sendHomeStrays`.
    private var before: [CGWindowID: (pid: pid_t, frame: CGRect)]
    private var straysSent: [CGWindowID: Int] = [:]
    private let created = uptime()
    /// The system has put its windows back within a second or two; after
    /// that, a window that moves to the stage was moved there on purpose.
    private static let strayTime = 5.0

    /// `windowsBefore`: the on-screen windows as they were just before the
    /// stage was made.
    init(stage: Stage, windowsBefore: [ServerWindow] = []) {
        self.stage = stage
        before = Dictionary(windowsBefore.filter { $0.layer == 0 }.map { ($0.id, ($0.pid, $0.bounds)) },
                            uniquingKeysWith: { first, _ in first })
    }

    /// Call with `lock` held. Takes out of `windows` those the system moved
    /// to the stage when it appeared, and starts them on their way home.
    private func sendHomeStrays(_ windows: inout [StageWindow]) {
        guard !before.isEmpty else { return }
        guard uptime() - created < Self.strayTime else {
            before.removeAll()
            return
        }
        windows.removeAll { window in
            guard window.layer == 0, home[window.id] == nil, let was = before[window.id] else { return false }
            // Ask a few times: an app is busy while its windows are moved.
            let asked = straysSent[window.id, default: 0]
            if asked < 4 {
                straysSent[window.id] = asked + 1
                absenceQueue.asyncAfter(deadline: .now() + 0.15 * Double(asked)) {
                    // Fetched in the meantime: then the stage is its place.
                    self.lock.lock()
                    let fetched = self.home[window.id] != nil
                    self.lock.unlock()
                    guard !fetched, let stray = AXWindow.find(pid: was.pid, windowID: window.id) else { return }
                    stray.setFrame(was.frame)
                    if asked == 0 {
                        Log.info("windows: \(window.id) (\(window.title)) came to the stage by itself; back to \(was.frame)")
                    }
                }
            }
            return true
        }
    }

    // MARK: Catalog

    /// System processes whose windows are furniture, not something to ferry.
    private static let chromeBundles: Set<String> = [
        "com.apple.dock", "com.apple.WindowManager", "com.apple.controlcenter",
        "com.apple.notificationcenterui", "com.apple.systemuiserver", "com.apple.wallpaper.agent",
        "com.apple.Spotlight", "com.apple.screencaptureui",
        // Ferry Host itself: its setup window and its pairing question.
        Bundle.main.bundleIdentifier ?? "com.whyeung.ferry.host",
    ]

    private func appInfo(_ pid: pid_t) -> AppInfo {
        lock.lock(); defer { lock.unlock() }
        if let known = appNames[pid] { return known }
        let app = NSRunningApplication(processIdentifier: pid)
        let bundleID = app?.bundleIdentifier
        // An input method's candidates belong to whatever is being typed in.
        let inputMethod = app?.bundleURL?.path.contains("/Input Methods/") ?? false
        let info = AppInfo(name: app?.localizedName ?? "", bundleID: bundleID,
                           chrome: app == nil || bundleID.map(Self.chromeBundles.contains) ?? false,
                           foreign: app != nil && !(bundleID?.hasPrefix("com.apple.") ?? false) && !inputMethod)
        appNames[pid] = info
        return info
    }

    /// Every window the user could pull: the standard windows of ordinary apps,
    /// on any desktop, minimized ones included.
    static func catalog(stageBounds: CGRect?) -> (windows: [WindowInfo], icons: [AppIcon]) {
        var windows: [WindowInfo] = []
        var icons: [AppIcon] = []
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
            let pid = app.processIdentifier
            var found = false
            for window in fetchable(of: pid) {
                guard let id = window.windowID, let frame = window.frame else { continue }
                let title = window.title
                windows.append(WindowInfo(
                    id: id, pid: pid, app: app.localizedName ?? "", bundleID: app.bundleIdentifier,
                    title: title, width: frame.width, height: frame.height,
                    onStage: stageBounds?.contains(CGPoint(x: frame.midX, y: frame.midY)) ?? false,
                    minimized: window.isMinimized))
                found = true
            }
            if found, let png = Self.iconPNG(app.icon, side: 64) {
                icons.append(AppIcon(pid: pid, png: png))
            }
        }
        return (windows, icons)
    }

    /// The windows of an app that can be fetched: standard windows and
    /// dialogs of some size, front to back.
    static func fetchable(of pid: pid_t) -> [AXWindow] {
        AXWindow.windows(of: pid).filter { window in
            guard window.windowID != nil, let frame = window.frame, frame.width >= 80, frame.height >= 60 else { return false }
            let subrole = window.subrole
            return subrole == kAXStandardWindowSubrole as String || subrole == kAXDialogSubrole as String
        }
    }

    /// An app's icon as a PNG of `side` pixels square.
    static func iconPNG(_ icon: NSImage?, side: Int) -> Data? {
        guard let icon else { return nil }
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side,
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        icon.draw(in: NSRect(x: 0, y: 0, width: side, height: side))
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])
    }

    // MARK: Pull and release

    enum PullError: Error, CustomStringConvertible {
        case notFound, fullScreen, wouldNotMove
        var description: String {
            switch self {
            case .notFound: return "That window no longer exists."
            case .fullScreen: return "The window is in full screen on the host. Leave full screen there first."
            case .wouldNotMove: return "The window refused to move to the stage."
            }
        }
    }

    /// A rectangle given in stage points, in global coordinates, kept inside
    /// the part of the stage windows may use.
    private func global(_ frame: CGRect) -> CGRect {
        let area = stage.visible.offsetBy(dx: stage.origin.x, dy: stage.origin.y)
        let size = CGSize(width: min(max(frame.width, 1), area.width), height: min(max(frame.height, 1), area.height))
        let wanted = frame.offsetBy(dx: stage.origin.x, dy: stage.origin.y).origin
        return CGRect(x: min(max(wanted.x, area.minX), area.maxX - size.width),
                      y: min(max(wanted.y, area.minY), area.maxY - size.height),
                      width: size.width, height: size.height).integral
    }

    /// Moves a window onto the stage: into `frame` (stage points) when the
    /// client names one, otherwise centered and shrunk to fit if needed.
    /// `home`: where it goes back to, when not where it is now (a window
    /// handed over by dragging it to the edge goes back to where the drag
    /// began).
    func pull(_ id: CGWindowID, focus: Bool, frame wanted: CGRect? = nil, home homeFrame: CGRect? = nil) throws {
        guard let window = locate(id) else { throw PullError.notFound }
        if window.isFullScreen { throw PullError.fullScreen }
        if let app = NSRunningApplication(processIdentifier: window.pid), app.isHidden {
            app.unhide()
            Thread.sleep(forTimeInterval: 0.3)
        }
        if window.isMinimized {
            window.setMinimized(false)
            Thread.sleep(forTimeInterval: 0.4)
        }
        guard var frame = window.frame else { throw PullError.notFound }
        lock.lock()
        // The system may have moved it to the stage already, when the stage
        // appeared (see `before`): home is where it was before that.
        if let was = before[id] { frame = was.frame }
        if home[id] == nil { home[id] = (window.pid, homeFrame ?? frame) }
        if focus, frontBefore == nil { frontBefore = NSWorkspace.shared.frontmostApplication }
        lock.unlock()

        let target: CGRect
        if let wanted {
            target = global(wanted)
            look(at: target)
        } else {
            let area = stage.visible.offsetBy(dx: stage.origin.x, dy: stage.origin.y)
            let size = CGSize(width: min(frame.width, area.width), height: min(frame.height, area.height))
            target = CGRect(x: area.midX - size.width / 2, y: area.midY - size.height / 2,
                            width: size.width, height: size.height).integral
        }
        window.setFrame(target)
        if wanted != nil { keepOnStage(window) }
        if focus { window.focus() }
        guard let now = window.frame, stage.bounds.contains(CGPoint(x: now.midX, y: now.midY)) else {
            throw PullError.wouldNotMove
        }
        let button = window.closeButton
        lock.lock()
        closeButtons[id] = button
        lock.unlock()
        Log.info("windows: pulled \(id) (\(window.title)) from \(frame) to \(now)")
    }

    /// Gives a window on the stage another rectangle (stage points). Returns
    /// the rectangle it took, which its app may have had a say in, or nil
    /// when the window is gone.
    func place(_ id: CGWindowID, frame: CGRect) -> CGRect? {
        guard let window = locate(id) else { return nil }
        let target = global(frame)
        look(at: target)
        if window.frame != target { window.setFrame(target) }
        keepOnStage(window)
        guard let now = window.frame else { return nil }
        if now != target { Log.info("windows: \(id) asked to be \(target), is \(now)") }
        return now.offsetBy(dx: -stage.origin.x, dy: -stage.origin.y)
    }

    /// An app may refuse the size it was asked for. A window that came out
    /// larger than its rectangle would hang over the stage's right or bottom
    /// edge, where nothing is captured: move it back until all of it is on
    /// the stage, or its top-left corner is.
    private func keepOnStage(_ window: AXWindow) {
        guard let now = window.frame else { return }
        let area = stage.visible.offsetBy(dx: stage.origin.x, dy: stage.origin.y)
        let origin = CGPoint(x: max(min(now.minX, area.maxX - now.width), area.minX),
                             y: max(min(now.minY, area.maxY - now.height), area.minY))
        if origin != now.origin { window.setPosition(origin) }
    }

    private func look(at area: CGRect) {
        lock.lock()
        lookedAt = area
        lock.unlock()
    }

    /// A window that opened by itself (a dialog, a settings window, a second
    /// document) appears where its app or the system puts it, which on a
    /// stage larger than the client's screen is usually out of its sight.
    /// Bring it over the window the client is looking at. Sheets stay with
    /// their window and menus with their click; neither is touched.
    private func bringIntoView(_ id: CGWindowID, pid: pid_t) {
        lock.lock()
        let area = lookedAt
        lock.unlock()
        // It may have left the stage since it was seen there: sent back, or
        // moved away by its app.
        guard let area, let window = AXWindow.find(pid: pid, windowID: id), let frame = window.frame,
              stage.bounds.contains(CGPoint(x: frame.midX, y: frame.midY)),
              !area.contains(frame), window.subrole != (kAXSheetRole as String) else { return }
        // In the middle; when it is the larger one, corner on corner, so that
        // its title bar is the part in sight.
        let origin = CGPoint(x: frame.width <= area.width ? area.midX - frame.width / 2 : area.minX,
                             y: frame.height <= area.height ? area.midY - frame.height / 2 : area.minY)
        window.setPosition(CGPoint(x: origin.x.rounded(), y: origin.y.rounded()))
        Log.info("windows: \(id) (\(window.title)) opened at \(frame); moved into view at \(origin)")
    }

    /// Puts a window back where it was before `pull`.
    func release(_ id: CGWindowID) {
        lock.lock()
        let saved = home.removeValue(forKey: id)
        absent[id] = nil
        lastSeen[id] = nil
        closeButtons[id] = nil
        // For the moment it is still on the stage and no longer a pulled
        // window; it is not one that opened by itself either.
        arranged.insert(id)
        // Nor is it one that came to the stage by itself: it is on its way
        // home already.
        before[id] = nil
        lock.unlock()
        guard let saved, let window = AXWindow.find(pid: saved.pid, windowID: id) else { return }
        window.setFrame(saved.frame)
        Log.info("windows: released \(id) back to \(saved.frame)")
    }

    /// Sends home every window that was pulled, and moves anything else that
    /// ended up on the stage to the main display.
    func releaseAll() {
        lock.lock()
        let ids = Array(home.keys)
        lock.unlock()
        ids.forEach(release)
        let stageBounds = stage.bounds
        let main = CGDisplayBounds(CGMainDisplayID())
        for window in ServerWindow.onScreen() where window.layer == 0 && stageBounds.contains(CGPoint(x: window.bounds.midX, y: window.bounds.midY)) {
            // A window sent home just above may still be listed where it
            // was; moving it again would take it from its place.
            guard !ids.contains(window.id) else { continue }
            guard !appInfo(window.pid).chrome, let ax = AXWindow.find(pid: window.pid, windowID: window.id) else { continue }
            ax.setPosition(CGPoint(x: main.minX + 40, y: main.minY + 60))
        }
        lock.lock()
        let front = frontBefore
        frontBefore = nil
        lock.unlock()
        if let front, !front.isTerminated {
            front.activate()
        }
    }

    func focus(_ id: CGWindowID) {
        locate(id)?.focus()
    }

    private func locate(_ id: CGWindowID) -> AXWindow? {
        lock.lock()
        let knownPID = home[id]?.pid
        lock.unlock()
        if let pid = knownPID ?? ServerWindow.lookup(id)?.pid, let window = AXWindow.find(pid: pid, windowID: id) {
            return window
        }
        // Minimized windows and windows on another desktop are missing from
        // the window server's on-screen list; ask every app instead.
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
            if let window = AXWindow.find(pid: app.processIdentifier, windowID: id) { return window }
        }
        return nil
    }

    /// The app owning the frontmost ordinary window on the stage.
    func frontStagePID() -> pid_t? {
        stageLayout().windows.first { $0.layer == 0 }?.pid
    }

    // MARK: Stage contents

    /// What is on the stage right now, front to back. Cheap enough to call for
    /// every captured picture.
    func stageLayout() -> StageLayout {
        let stageBounds = stage.bounds
        var result: [StageWindow] = []
        var foreign: Set<pid_t> = []
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        for window in ServerWindow.onScreen() {
            // Below 0 is the desktop; 24 and 25 are the menu bar and its
            // status items. 20 is the Dock's level, but not only the Dock's:
            // the bar of candidates an input method shows while one types
            // Chinese is a window of the app itself at that level (macOS
            // 27). The Dock's own windows are left out by their owner below.
            guard window.layer >= 0, window.layer != 24, window.layer != 25,
                  window.alpha > 0.01, window.bounds.width >= 2, window.bounds.height >= 2 else { continue }
            let inside = window.bounds.intersection(stageBounds)
            guard !inside.isNull, inside.width * inside.height >= window.bounds.width * window.bounds.height / 2 else { continue }
            let app = appInfo(window.pid)
            guard !app.chrome else { continue }
            if app.foreign { foreign.insert(window.pid) }
            result.append(StageWindow(
                id: window.id, pid: window.pid, layer: window.layer,
                frame: StageRect(window.bounds.offsetBy(dx: -stageBounds.minX, dy: -stageBounds.minY)),
                title: window.title, app: app.name))
        }
        lock.lock()
        sendHomeStrays(&result)
        for index in result.indices where home[result[index].id] != nil {
            result[index].pulled = true
            result[index].closeButton = closeButtons[result[index].id].map { StageRect($0) }
        }
        TitleBarControls.mark(&result)
        // Floating windows of an app with nothing fetched on the stage, and
        // not in front (where its windows are what the user is working
        // with), are not part of any window here.
        let fetchedApps = Set(result.filter { $0.pulled == true }.map(\.pid))
        var overlays: Set<pid_t> = []
        result.removeAll { window in
            guard window.layer > 0, window.pulled != true, window.controlsOf == nil, foreign.contains(window.pid),
                  !fetchedApps.contains(window.pid), window.pid != front else { return false }
            overlays.insert(window.pid)
            return true
        }
        var overlaysChanged: Set<pid_t>?
        if overlays != overlayApps {
            overlayApps = overlays
            overlaysChanged = overlays
        }
        if lookedAt != nil {
            if arranged.count > 400 { arranged = arranged.intersection(result.map(\.id)) }
            // Ordinary windows and panels; menus and the like float far higher.
            for window in result where window.pulled != true && window.controlsOf == nil && window.layer < 20
                && arranged.insert(window.id).inserted {
                absenceQueue.async { self.bringIntoView(window.id, pid: window.pid) }
            }
        }
        lock.unlock()
        if let overlaysChanged {
            let names = overlaysChanged.map { appInfo($0).name }.sorted()
            Log.info("windows: floating windows of \(names.isEmpty ? "no app" : names.joined(separator: ", ")) left out of the stage")
            onOverlaysChanged?(overlaysChanged)
        }

        // A pulled window that has left the stage was either minimized or is
        // gone (closed, hidden, moved away). Telling which takes a question to
        // its app, which cannot be asked from here without risking a stall; so
        // the window is reported as still present until the answer is in.
        let now = uptime()
        let present = Set(result.map(\.id))
        var minimized: [UInt32] = []
        lock.lock()
        for window in result where home[window.id] != nil {
            lastSeen[window.id] = window
            absent[window.id] = nil
        }
        for (id, entry) in home where !present.contains(id) {
            guard let last = lastSeen[id] else { continue }
            switch absent[id] {
            case nil:
                absent[id] = .checking(since: now)
                checkAbsence(id, pid: entry.pid)
                result.append(last)
            case .checking(let since):
                if now - since < 0.6 {
                    result.append(last)
                } else {
                    forget(id)
                }
            case .minimized(let checked):
                minimized.append(id)
                if now - checked > 1 {
                    absent[id] = .minimized(checked: now)
                    checkAbsence(id, pid: entry.pid)
                }
            }
        }
        lock.unlock()
        return StageLayout(windows: result, minimized: minimized.sorted())
    }

    /// Call with `lock` held.
    private func forget(_ id: CGWindowID) {
        home[id] = nil
        absent[id] = nil
        lastSeen[id] = nil
        closeButtons[id] = nil
    }

    private func checkAbsence(_ id: CGWindowID, pid: pid_t) {
        absenceQueue.async {
            let minimized = AXWindow.find(pid: pid, windowID: id)?.isMinimized ?? false
            self.lock.lock()
            if self.absent[id] != nil {
                if minimized {
                    self.absent[id] = .minimized(checked: uptime())
                } else {
                    self.forget(id)
                }
            }
            self.lock.unlock()
        }
    }
}
