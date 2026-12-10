import AppKit
import FerryKit
import Network

/// Everything the host does for one connected client.
final class Session {
    /// Posted on the main queue when a device was turned away because this
    /// Mac has not allowed Ferry Host yet: the setup window comes forward.
    static let turnedAwayForPermissions = Notification.Name("FerryHostTurnedAwayForPermissions")

    private let connection: FerryConnection
    /// Serial queue for everything arriving from the client. Input events are
    /// posted from here, so nothing slow may run on it.
    private let queue = DispatchQueue(label: "ferry.session", qos: .userInteractive)
    /// Accessibility calls can block on a busy app; they get their own queue.
    private let windowQueue = DispatchQueue(label: "ferry.windows", qos: .userInitiated)
    /// Listing the apps this Mac could open, drawing their icons and waiting
    /// for one to show a window take long: not on the windows' queue.
    private let launchQueue = DispatchQueue(label: "ferry.apps", qos: .userInitiated)
    private(set) var clientName: String?
    private var clientVersion = 0
    /// The client pulls the windows handed over to it (`Hello.handOver`).
    private(set) var takesHandOver = false
    /// The client's displays' UUIDs (`Hello.displays`).
    private(set) var clientDisplays: [String] = []
    /// Windows handed over and not pulled yet: where each was before it was
    /// dragged to the edge. Main queue.
    private var handOverHomes: [UInt32: CGRect] = [:]
    /// The client's interface language; the notices below are worded in it.
    private var clientChinese = Language.chinese
    private var ended = false

    /// What exists while windows are being ferried. Set and cleared on `queue`.
    private struct Active {
        let stage: Stage
        let director: WindowDirector
        let video: VideoPipeline
        let injector: Injector
        let shapes: WindowShapes
        let audio: AudioCapture
        let dock: DockKeeper
        let pointer: PointerGuard
    }
    private var active: Active?
    /// Whether the client wants the sound, and the processes owning windows on
    /// the stage, whose apps it comes from. Session queue.
    private var soundWanted = false
    /// The client's caps on the pictures. Session queue.
    private var videoLimits = VideoLimits()
    private var stageApps: Set<pid_t> = []
    private let cursor = CursorTracker()
    private let previews = WindowPreviews()
    /// Plays the client's microphone to this Mac's apps.
    private let microphone: VirtualMicrophone
    /// The client understands `HostMessage.microphone`, and has been told
    /// the state last sent. Session queue.
    private var microphoneClient = false
    private var microphoneSent: MicrophoneState?
    /// The client asked to be told the shape of this Mac's desktop. Main queue.
    private var desktopObserver: NSObjectProtocol?
    private var desktopSent: HostDesktop?
    private var desktopTimer: Timer?

    // Main queue: bringing the stage up and taking it down.
    private var stageWaiters: [(Active?) -> Void] = []
    private var creatingStage = false
    private var pullsInFlight = 0
    /// Nil while the stage has windows; otherwise since when it has had none.
    private var emptySince: Double?
    private var idleTimer: Timer?
    /// How long an empty stage is kept, in case another window follows.
    private static let emptyStageGrace = 3.0

    /// When the client last sent mouse or key input. The host's clipboard is
    /// passed to the client only shortly after that: a copy the client's user
    /// just made, not whatever someone at the host happens to copy.
    private var lastInput = 0.0
    private var clipboardTimer: Timer?
    private var clipboardSeen = Clipboard.changeCount
    /// Change count produced by writing the client's clipboard here.
    private var clipboardApplied = -1
    /// The content last received from or sent to the client.
    private var clipboardDigest: Data?
    /// The host's input source before the client first changed it.
    private var inputSourceBefore: String?

    /// All called on the main queue.
    var onHello: ((Hello) -> Void)?
    var onEnded: (() -> Void)?
    var onChange: (() -> Void)?
    /// The pointer left or came onto the client at one of its edges.
    var onCrossing: ((PointerCrossing) -> Void)?

    init(connection: NWConnection, microphone: VirtualMicrophone) {
        self.connection = FerryConnection(connection, queue: queue)
        self.microphone = microphone
    }

    func start() {
        connection.onFrame = { [weak self] kind, data in
            guard let self else { return }
            switch kind {
            case .control:
                do {
                    self.handle(try JSONDecoder().decode(ClientMessage.self, from: data))
                } catch {
                    Log.error("session: undecodable message: \(error)")
                }
            case .audio:
                // The client's microphone, sent only once this session has
                // told it that an app records.
                guard self.microphoneClient, let (header, samples) = AudioFrameHeader.decode(data) else { return }
                self.microphone.receive(header, samples)
            case .video, .videoFormat:
                break
            }
        }
        connection.onClosed = { [weak self] error in
            Log.info("session: connection closed\(error.map { " (\($0))" } ?? "")")
            DispatchQueue.main.async { self?.teardown() }
        }
        connection.start()
    }

    /// `completion` runs on the main queue once the stage is gone.
    /// `afterSending`: the client was just told why; let that reach it.
    func close(reason: String, afterSending: Bool = false, completion: (() -> Void)? = nil) {
        Log.info("session: closing: \(reason)")
        if afterSending { connection.cancelAfterSending() } else { connection.cancel() }
        teardown(completion: completion)
    }

    /// Ends a session that was under way, telling a client that knows the
    /// word why: one that is merely cut off comes back by itself.
    func end(reason: String, farewell: Farewell, completion: (() -> Void)? = nil) {
        let knows = clientVersion >= 4 && !ended
        if knows { connection.send(HostMessage.goodbye(farewell)) }
        close(reason: reason, afterSending: knows, completion: completion)
    }

    /// Main queue. Puts every window back and removes the stage.
    private func teardown(completion: (() -> Void)? = nil) {
        guard !ended else {
            completion?()
            return
        }
        ended = true
        desktopTimer?.invalidate()
        if let desktopObserver { NotificationCenter.default.removeObserver(desktopObserver) }
        desktopObserver = nil
        closeStage(completion: completion)
        onEnded?()
    }

    // MARK: Stage

    /// Main queue. Hands over the stage, creating it first if need be.
    private func withStage(for screen: ScreenInfo, _ body: @escaping (Active?) -> Void) {
        if let existing = queue.sync(execute: { active }) {
            return body(existing)
        }
        stageWaiters.append(body)
        guard !creatingStage else { return }
        creatingStage = true

        let visible = CGSize(width: screen.visibleWidth.rounded(), height: screen.visibleHeight.rounded())
        // The stage refreshes as often as the client's screen can show.
        let refresh = min(max(screen.refreshRate.rounded(), 60), 120)
        let windowsBefore = ServerWindow.onScreen()
        Stage.create(visibleSize: visible, scale: screen.scale, refreshRate: refresh) { [weak self] stage in
            guard let self else { return stage?.destroy() ?? () }
            self.creatingStage = false
            let waiters = self.stageWaiters
            self.stageWaiters = []
            guard let stage, !self.ended else {
                stage?.destroy()
                if !self.ended {
                    self.connection.send(HostMessage.notice(self.text("对方 Mac 没能建立用来放窗口的虚拟显示器。",
                                                                          "The other Mac couldn't create the virtual display for the windows.")))
                }
                return waiters.forEach { $0(nil) }
            }

            let director = WindowDirector(stage: stage, windowsBefore: windowsBefore)
            let video = VideoPipeline(stage: stage, director: director, connection: self.connection,
                                      fps: Int(stage.refreshRate), bitrate: 40_000_000)
            let shapes = WindowShapes(scale: stage.scale, displayID: stage.displayID)
            shapes.onShape = { [weak self] shape in self?.connection.send(HostMessage.shape(shape)) }
            let audio = AudioCapture(displayID: stage.displayID, connection: self.connection)
            video.onLayout = { [weak self, weak shapes] layout in
                // The system's cover over a window's buttons gets no window
                // of its own on the client, so needs no outline.
                shapes?.ensure(layout.windows.filter { $0.controlsOf == nil })
                let apps = Set(layout.windows.map(\.pid))
                self?.queue.async {
                    guard let self else { return }
                    self.stageApps = apps
                    self.updateSound()
                }
                let occupied = !layout.windows.isEmpty || !layout.minimized.isEmpty
                DispatchQueue.main.async {
                    guard let self else { return }
                    if occupied {
                        self.emptySince = nil
                    } else if self.emptySince == nil {
                        self.emptySince = uptime()
                    }
                }
            }
            stage.pointerMargin = DockKeeper.margin
            let dock = DockKeeper(stage: stage, windowsBefore: windowsBefore)
            dock.start()
            let pointer = PointerGuard(stage: stage)
            pointer.start()
            let created = Active(stage: stage, director: director, video: video,
                                 injector: Injector(stage: stage, pointer: pointer), shapes: shapes, audio: audio, dock: dock,
                                 pointer: pointer)
            self.queue.sync {
                self.active = created
                video.limit(self.videoLimits)
            }
            self.emptySince = uptime()

            // Before anything that refers to the stage.
            self.connection.send(HostMessage.stage(StageInfo(
                width: stage.size.width, height: stage.size.height,
                visible: StageRect(stage.visible), scale: stage.scale)))

            self.cursor.onNewShape = { [weak self] shape in self?.connection.send(HostMessage.cursor(shape)) }
            self.cursor.onKnownShape = { [weak self] id in self?.connection.send(HostMessage.cursorID(id)) }
            self.cursor.reset()
            self.cursor.start()
            self.clipboardSeen = Clipboard.changeCount
            self.clipboardTimer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
                self?.checkClipboard()
            }
            self.idleTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                self?.closeStageIfIdle()
            }
            video.start { [weak self] error in
                guard let error else { return }
                Log.error("session: video did not start: \(error)")
                guard let self else { return }
                self.connection.send(HostMessage.notice(self.text("对方 Mac 没能开始采集画面：\(error.localizedDescription)",
                                                                  "The other Mac couldn't start capturing the screen: \(error.localizedDescription)")))
            }
            waiters.forEach { $0(created) }
        }
    }

    private func closeStageIfIdle() {
        guard let emptySince, pullsInFlight == 0, !creatingStage,
              uptime() - emptySince > Self.emptyStageGrace else { return }
        Log.info("session: the stage is empty; removing it")
        closeStage {
            if !self.ended { self.connection.send(HostMessage.stageClosed) }
        }
    }

    /// Main queue. Leaves the host as it was before the first pull: windows
    /// home, pointer, front app and input source restored, stage gone.
    private func closeStage(completion: (() -> Void)? = nil) {
        cursor.stop()
        clipboardTimer?.invalidate()
        clipboardTimer = nil
        idleTimer?.invalidate()
        idleTimer = nil
        emptySince = nil
        // After the windows are home and the app that was in front is in
        // front again: the input source has to reach that app.
        let before = inputSourceBefore
        inputSourceBefore = nil
        func restoreInputSource() {
            guard let before else { return }
            InputSourceSwitch.shared.select(before)
            Log.info("session: input source back to \(before)")
        }
        let closing = queue.sync { () -> Active? in
            defer {
                self.active = nil
                self.stageApps = []
            }
            return self.active
        }
        guard let closing else {
            restoreInputSource()
            completion?()
            return
        }
        closing.dock.stop()
        closing.pointer.stop()
        closing.injector.releaseAll()
        closing.video.stop()
        // The stage goes, and the host may quit, only once the sound's
        // stream has stopped (see `AudioCapture.stop`).
        let done = DispatchGroup()
        done.enter()
        closing.audio.stop { done.leave() }
        done.enter()
        windowQueue.async {
            closing.director.releaseAll()
            done.leave()
        }
        done.notify(queue: .main) {
            closing.stage.destroy()
            restoreInputSource()
            completion?()
        }
    }

    // MARK: Messages (session queue)

    private func handle(_ message: ClientMessage) {
        switch message {
        case .hello(let hello):
            Log.info("session: hello from \(hello.clientName)")
            DispatchQueue.main.async { self.onHello?(hello) }
        case .mouse(let event):
            if event.kind != .move { lastInput = uptime() }
            active?.injector.mouse(event)
        case .raw(let event):
            active?.injector.raw(event)
        case .key(let event):
            lastInput = uptime()
            active?.injector.key(event)
        case .scroll(let event):
            active?.injector.scroll(event)
        case .magnify(let event):
            active?.injector.magnify(event)
        case .tap(let event):
            lastInput = uptime()
            active?.injector.tap(event)
        case .text(let text):
            lastInput = uptime()
            active?.injector.text(text)
        case .clipboard(let content):
            // Here, not on the main queue: a paste keystroke may be the very
            // next message and must find the pasteboard already filled.
            clipboardDigest = content.digest
            clipboardApplied = Clipboard.write(content)
        case .inputSource(let id):
            DispatchQueue.main.async {
                guard !self.ended else { return }
                if self.inputSourceBefore == nil { self.inputSourceBefore = InputSource.currentID }
                let ok = InputSourceSwitch.shared.select(id)
                Log.info("session: input source \(id) \(ok ? "selected" : "is not available on this Mac") (was \(self.inputSourceBefore ?? "?"))")
            }
        case .listWindows:
            let stageBounds = active?.stage.bounds
            windowQueue.async {
                let catalog = WindowDirector.catalog(stageBounds: stageBounds)
                self.connection.send(HostMessage.windowList(windows: catalog.windows, icons: catalog.icons))
            }
        case .pull(let id, let focus, let screen, let frame):
            DispatchQueue.main.async { self.pull(id, focus: focus, screen: screen, frame: frame?.cgRect) }
        case .place(let id, let frame):
            guard let director = active?.director else {
                return connection.send(HostMessage.placed(windowID: id, frame: nil))
            }
            windowQueue.async {
                let taken = director.place(id, frame: frame.cgRect)
                self.connection.send(HostMessage.placed(windowID: id, frame: taken.map { StageRect($0) }))
            }
        case .release(let id):
            guard let director = active?.director else { return }
            windowQueue.async { director.release(id) }
        case .focus(let id):
            guard let director = active?.director else { return }
            windowQueue.async { director.focus(id) }
        case .requestMenus:
            guard let director = active?.director else { return }
            windowQueue.async {
                guard let pid = director.frontStagePID(), let bar = MenuReader.read(pid: pid) else { return }
                self.connection.send(HostMessage.menus(bar))
            }
        case .chooseMenu(let pid, let path, let titles):
            lastInput = uptime()
            windowQueue.async {
                if !MenuReader.choose(pid: pid, path: path, titles: titles) {
                    Log.info("session: menu item \(titles.joined(separator: " › ")) is no longer there")
                }
            }
        case .requestKeyframe:
            active?.video.requestKeyframe()
        case .videoDelay(let seconds):
            active?.video.clientDelay(seconds)
        case .videoLimits(let limits):
            videoLimits = limits
            active?.video.limit(limits)
        case .audio(let enabled):
            Log.info("session: sound \(enabled ? "on" : "off")")
            soundWanted = enabled
            updateSound()
        case .requestPreviews(let maxSide):
            let stageBounds = active?.stage.bounds
            windowQueue.async {
                let ids = WindowDirector.catalog(stageBounds: stageBounds).windows.map(\.id)
                self.previews.capture(ids, maxSide: maxSide) { [weak self] preview in
                    self?.connection.send(HostMessage.preview(preview))
                }
            }
        case .watchDesktop:
            DispatchQueue.main.async { self.watchDesktop() }
        case .requestAppIcon(let pid, let side):
            windowQueue.async {
                let icon = NSRunningApplication(processIdentifier: pid)?.icon
                guard let png = WindowDirector.iconPNG(icon, side: min(max(side, 16), 1024)) else { return }
                self.connection.send(HostMessage.appIcon(AppIcon(pid: pid, png: png)))
            }
        case .listApps:
            launchQueue.async { self.connection.send(HostMessage.appList(AppLauncher.catalog())) }
        case .requestLaunchIcons(let paths, let side):
            launchQueue.async {
                // Only of the apps in the list, not of any file a client names.
                let listed = Set(AppLauncher.catalog().map(\.path))
                for path in paths where listed.contains(path) {
                    guard let png = AppLauncher.icon(path: path, side: min(max(side, 16), 256)) else { continue }
                    self.connection.send(HostMessage.launchIcon(LaunchIcon(path: path, png: png)))
                }
            }
        case .openApp(let path):
            lastInput = uptime()
            AppLauncher.open(path: path, queue: launchQueue) { opened in
                self.connection.send(HostMessage.appOpened(opened))
            }
        case .ping(let id, let clientTime):
            connection.send(HostMessage.pong(id: id, clientTime: clientTime, hostTime: uptime()))
        case .crossing(let crossing):
            DispatchQueue.main.async {
                guard !self.ended else { return }
                self.onCrossing?(crossing)
            }
        }
    }

    /// Session queue. Sound comes while there is a stage and the client wants
    /// it, from the apps that have windows on the stage.
    private func updateSound() {
        active?.audio.setApps(pids: soundWanted ? stageApps : [])
    }

    /// Main queue.
    private func pull(_ id: UInt32, focus: Bool, screen: ScreenInfo, frame: CGRect?) {
        guard !ended else { return }
        pullsInFlight += 1
        let home = handOverHomes.removeValue(forKey: id)
        withStage(for: screen) { active in
            guard let active else {
                self.pullsInFlight -= 1
                self.connection.send(HostMessage.pulled(windowID: id, ok: false, message: self.text("对方 Mac 没能准备好。", "The other Mac couldn't get ready.")))
                return
            }
            self.windowQueue.async {
                do {
                    try active.director.pull(id, focus: focus, frame: frame, home: home)
                    self.connection.send(HostMessage.pulled(windowID: id, ok: true, message: nil))
                } catch {
                    Log.error("session: pull \(id) failed: \(error)")
                    self.connection.send(HostMessage.pulled(windowID: id, ok: false, message: "\(error)"))
                }
                DispatchQueue.main.async {
                    self.pullsInFlight -= 1
                    // Give the window time to show up in the layout before
                    // the stage may be judged empty.
                    if self.emptySince != nil { self.emptySince = uptime() }
                }
            }
        }
    }

    /// Main queue, a few times a second.
    private func checkClipboard() {
        let count = Clipboard.changeCount
        guard count != clipboardSeen else { return }
        clipboardSeen = count
        guard count != clipboardApplied, uptime() - lastInput < 3, let content = Clipboard.read() else { return }
        let digest = content.digest
        guard digest != clipboardDigest else { return }
        clipboardDigest = digest
        connection.send(HostMessage.clipboard(content))
        Log.info("clipboard: sent \(content.items.keys.sorted()) to the client")
    }

    /// A notice for the client, in its language.
    private func text(_ zh: String, _ en: String) -> String { clientChinese ? zh : en }

    /// Main queue. Called by the server once this connection is the session.
    func begin(_ hello: Hello) {
        guard !ended else { return }
        clientName = hello.clientName
        clientVersion = hello.version
        takesHandOver = hello.handOver == true
        clientDisplays = hello.displays ?? []
        let limits = hello.video ?? VideoLimits()
        queue.async { self.videoLimits = limits }
        if let language = hello.language { clientChinese = language == "zh" }
        onChange?()
        // An older client is served as before: nothing it sends or expects
        // has changed. A newer one may count on things this host lacks.
        guard (Ferry.oldestClientVersion...Ferry.protocolVersion).contains(hello.version) else {
            connection.send(HostMessage.notice(text("两端版本不一致：对方 Mac 是 \(Ferry.protocolVersion)，这台是 \(hello.version)。请把两边更新到同一个版本。",
                                                    "The two Macs run different versions of Ferry (the other Mac: \(Ferry.protocolVersion), this Mac: \(hello.version)). Update both to the same version.")))
            return close(reason: "protocol version mismatch", afterSending: true)
        }
        guard Permissions.screenRecording, Permissions.accessibility else {
            connection.send(HostMessage.notice(text("对方 Mac 上的 Ferry Host 缺少权限。请在那台 Mac 的「系统设置 → 隐私与安全性」里，在「屏幕与系统音频录制」和「辅助功能」两处允许 Ferry Host。",
                                                    "Ferry Host on the other Mac is missing permissions. On that Mac, in System Settings → Privacy & Security, allow Ferry Host under Screen & System Audio Recording and under Accessibility.")))
            DispatchQueue.main.async { NotificationCenter.default.post(name: Session.turnedAwayForPermissions, object: nil) }
            return close(reason: "missing permission", afterSending: true)
        }
        connection.send(HostMessage.welcome(Welcome(
            version: Ferry.protocolVersion,
            hostName: Host.current().localizedName ?? "Mac",
            screenRecording: Permissions.screenRecording,
            accessibility: Permissions.accessibility,
            tailscaleAddress: RemoteAccess.tailscaleAddress, appIcons: true, desktop: true, handOver: true, apps: true,
            videoLimits: true)))
        // An older client would not understand it.
        guard hello.version >= Ferry.microphoneVersion else { return }
        let state = microphone.facts.state
        queue.async {
            self.microphoneClient = true
            self.sendMicrophone(state)
        }
    }

    /// Main queue. Tells the client the shape of this Mac's desktop, and
    /// again whenever the displays change. A stage coming up changes them
    /// several times within a second; the client hears of it once they have
    /// come to rest.
    private func watchDesktop() {
        guard !ended else { return }
        sendDesktop()
        guard desktopObserver == nil else { return }
        desktopObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            self.desktopTimer?.invalidate()
            self.desktopTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: false) { [weak self] _ in
                self?.sendDesktop()
            }
        }
    }

    private func sendDesktop() {
        guard !ended else { return }
        let desktop = Stage.desktop()
        guard desktop != desktopSent else { return }
        desktopSent = desktop
        Log.info("session: desktop \(desktop.box.cgRect), own displays \(desktop.own.cgRect)")
        connection.send(HostMessage.desktop(desktop))
    }

    /// Main queue. The user pushed a window against the edge that faces the
    /// client; `home` is where it was before the drag.
    func handOver(_ over: HandOver, home: CGRect) {
        guard !ended, takesHandOver else { return }
        handOverHomes[over.windowID] = home
        connection.send(HostMessage.handOver(over))
    }

    /// Main queue. The virtual microphone changed.
    func microphoneChanged(_ state: MicrophoneState) {
        queue.async { self.sendMicrophone(state) }
    }

    /// Session queue.
    private func sendMicrophone(_ state: MicrophoneState) {
        guard microphoneClient, state != microphoneSent else { return }
        microphoneSent = state
        connection.send(HostMessage.microphone(state))
    }
}
