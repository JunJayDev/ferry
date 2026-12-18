import AppKit
import PaperboatClientKit
import PaperboatKit

/// One Mac whose windows this Mac uses, or is trying to: its connection,
/// the stage the host made for this Mac and the windows on it, and how the
/// connection stands. Each Mac connects, reconnects and goes on its own;
/// one failing never touches another's windows. What exists once on this
/// Mac (the window list, the Dock, the microphone, pairing) is `ClientApp`'s.
final class MacLink {
    typealias State = PickerModel.MacGroup.State

    /// For this run: tells this Mac's windows, Dock tiles and part of the
    /// list from another's, whose window and process numbers may be the same.
    let id: Int
    private(set) var address: String
    let port: UInt16
    private(set) var state: State = .connecting
    /// As the host names itself in its welcome.
    private(set) var hostName = ""
    private(set) var session: RemoteSession?
    private(set) var manager: MirrorManager?
    private(set) var welcome: Welcome?
    /// The windows the host lists.
    private(set) var catalog: [WindowInfo] = []
    /// What the host says about its virtual microphone; nil while not
    /// connected, or connected to a host that does not say.
    private(set) var hostMicrophone: MicrophoneState?
    /// This Mac's sound. Each Mac has a player of its own: the pieces of two
    /// Macs' sound fed to one player would come out as noise.
    let audio: AudioPlayer
    /// The failure is one pairing again could mend: not when the host
    /// turned this Mac away with a reason (missing permissions there).
    private(set) var failureCanPair = true
    /// The windows this client fetched, by their number on that Mac.
    private(set) var pulled: Set<UInt32> = []
    /// Whether the host lists the apps it could open, and opens them.
    private(set) var hostListsApps = false

    private unowned let app: ClientApp
    /// The screen the host's stage was made for.
    private var stageScreen: NSScreen?
    private var reconnectTimer: Timer?
    /// Counts calls of `connect`, so that an answer for an earlier one is dropped.
    private var connectAttempt = 0
    /// Failed attempts in a row since the last connection or the user's own
    /// try; the wait before the next try grows with them.
    private var failuresInARow = 0
    /// This attempt is one made by itself after a failure: the list keeps
    /// saying why the last one failed instead of flipping to "Connecting…"
    /// and back every few seconds.
    private var retrying = false
    /// The user left this Mac.
    private var ended = false
    /// Handed over, not yet on screen here: they come in front of every app.
    private var handedOver: Set<UInt32> = []
    /// Whether the host sends app icons in the Dock's size.
    private var hostSendsAppIcons = false
    /// The apps whose icons have been asked of the host.
    private var launchIconsAsked: Set<String> = []
    /// The window of the app being opened, once the host has named it.
    private var openingWindow: UInt32?
    /// When the window list last asked the host for pictures of its windows.
    private var previewsAsked = Date.distantPast

    init(id: Int, address: String, port: UInt16, app: ClientApp, audio: AudioPlayer) {
        self.id = id
        self.address = address
        self.port = port
        self.app = app
        self.audio = audio
    }

    var isReady: Bool { state == .ready }

    /// What the list calls it: the name it gave, or the name it is found
    /// under on the network, or its address.
    var name: String {
        if !hostName.isEmpty { return hostName }
        return app.directoryName(of: address) ?? address
    }

    /// Takes the pointer's crossings of this Mac's edges, to learn which
    /// side this Mac is on.
    var takesCrossings: Bool { isReady && welcome?.handOver == true }

    // MARK: Connection

    /// `pairIfNeeded`: the user asked for this host, so pairing may start
    /// when there is no key for it. Automatic attempts never ask the host's user.
    func connect(pairIfNeeded: Bool = false, retry: Bool = false) {
        guard !ended else { return }
        reconnectTimer?.invalidate()
        app.abandonPairing(of: self)
        session?.disconnect()
        session = nil
        closeWindows()
        retrying = retry
        if !retry {
            failuresInARow = 0
            app.picker.notice = nil
            setState(.connecting)
        }
        setHostMicrophone(nil)
        connectAttempt += 1
        let attempt = connectAttempt, target = address
        // A host reached under a name not used before is first asked who it
        // is, so that its pairing key is found and it is not paired again.
        app.directory.resolve(target, force: pairIfNeeded, pairingPort: port + 1) { [weak self] in
            guard let self, !self.ended, self.connectAttempt == attempt, self.address == target else { return }
            self.open(pairIfNeeded: pairIfNeeded)
        }
    }

    /// The user leaves this Mac: its windows go back, and it is not
    /// connected again by itself.
    func end() {
        ended = true
        reconnectTimer?.invalidate()
        connectAttempt += 1
        let ending = session
        session = nil
        ending?.disconnect()
        closeWindows()
        pulled.removeAll()
        hostMicrophone = nil
    }

    /// Pairing with this host is about to start: no connection meanwhile.
    func pairingStarts() {
        reconnectTimer?.invalidate()
        connectAttempt += 1
        session?.disconnect()
        session = nil
        closeWindows()
    }

    /// Paired: connect with the new key once the host has taken it.
    func paired() {
        setState(.connecting)
        // The host restarts its listener to take the new key.
        reconnectTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: false) { [weak self] _ in
            self?.connect()
        }
    }

    func pairingFailed(_ reason: String) {
        failureCanPair = true
        setState(.failed(reason))
    }

    private func open(pairIfNeeded: Bool) {
        guard let key = app.directory.key(for: address) else {
            session = nil
            if pairIfNeeded { return app.pair(self) }
            setState(.needsPairing)
            return
        }

        // `multiDevice`: this client knows `windowTaken` and `elsewhere`.
        let hello = Hello(version: Paperboat.protocolVersion, clientName: DeviceIdentity.localName, handOver: true,
                          displays: UniversalControl.displayUUIDs(), multiDevice: true)
        let session = RemoteSession(host: address, port: port)
        self.session = session
        app.sessionStarted(for: self)

        session.onState = { [weak self, weak session] state in
            guard let self, let session, self.session === session else { return }
            switch state {
            case .connecting:
                if !self.retrying { self.setState(.connecting) }
            case .ready(let welcome):
                self.ready(welcome, session)
            case .failed(let reason):
                self.failed(reason, session)
            }
        }
        session.onStage = { [weak self, weak session] stage in
            guard let self, let session, self.session === session else { return }
            self.stageChanged(stage, session)
        }
        session.onWindowList = { [weak self, weak session] windows, icons in
            guard let self, let session, self.session === session else { return }
            self.catalog = windows
            let images = icons.compactMap { icon in NSImage(data: icon.png).map { (icon.pid, $0) } }
            self.app.picker.update(mac: self.id) { group in
                group.windows = windows
                group.previews = group.previews.filter { preview in windows.contains { $0.id == preview.key } }
                for (pid, image) in images { group.icons[pid] = image }
            }
            self.app.autoPull(from: self, windows)
        }
        session.onPreview = { [weak self, weak session] preview in
            guard let self, let session, self.session === session, let image = NSImage(data: preview.jpeg) else { return }
            self.app.picker.update(mac: self.id) { $0.previews[preview.windowID] = image }
        }
        session.onAppIcon = { [weak self] icon in
            guard let self else { return }
            self.app.dockTiles.setIcon(icon.png, for: TileKey(mac: self.id, pid: icon.pid))
        }
        session.onAppList = { [weak self, weak session] apps in
            guard let self, let session, self.session === session else { return }
            self.app.picker.update(mac: self.id) { $0.apps = apps }
            // Icons once per app: they are as large as all the rest together.
            let missing = apps.map(\.path).filter { self.launchIconsAsked.insert($0).inserted }
            if !missing.isEmpty { session.send(.requestLaunchIcons(paths: missing, side: 96)) }
        }
        session.onLaunchIcon = { [weak self, weak session] icon in
            guard let self, let session, self.session === session, let image = NSImage(data: icon.png) else { return }
            self.app.picker.update(mac: self.id) { $0.appIcons[icon.path] = image }
        }
        session.onAppOpened = { [weak self, weak session] opened in
            guard let self, let session, self.session === session,
                  self.app.picker.opening == AppPath(mac: self.id, path: opened.path) else { return }
            let name = self.app.picker.macs.first { $0.id == self.id }?.apps.first { $0.path == opened.path }?.name ?? ""
            if let window = opened.windowID {
                // The app's row stays busy until the window is here.
                self.openingWindow = window
                self.pull(id: window, label: name)
            } else {
                self.app.picker.opening = nil
                self.notify(opened.failure.map { LaunchCopy.failed(name, reason: $0) } ?? LaunchCopy.noWindow(name))
            }
        }
        session.onPulled = { [weak self, weak session] window, ok, message in
            guard let self, let session, self.session === session else { return }
            if self.app.picker.pulling == WindowKey(mac: self.id, id: window) { self.app.picker.pulling = nil }
            if window == self.openingWindow {
                self.openingWindow = nil
                if self.app.picker.opening?.mac == self.id { self.app.picker.opening = nil }
            }
            if ok {
                self.pulled.insert(window)
                self.app.picker.notice = nil
                self.app.pickerWindow?.orderOut(nil)
            } else {
                self.notify(message ?? L("无法将该窗口移到这台 Mac。", "Could not bring the window to this Mac."))
            }
            session.send(.listWindows)
        }
        session.onHandOver = { [weak self, weak session] over in
            guard let self, let session, self.session === session else { return }
            self.receive(over)
        }
        session.onWindowTaken = { [weak self, weak session] taken in
            guard let self, let session, self.session === session else { return }
            self.taken(taken)
        }
        session.onGeometry = { [weak self] geometry in self?.manager?.receive(geometry) }
        session.onPicture = { [weak self] buffer, header in self?.manager?.present(buffer, header) }
        session.onCursor = { [weak self] shape in
            self?.manager?.cursors.add(shape)
            self?.manager?.cursorChanged()
        }
        session.onCursorID = { [weak self] id in
            self?.manager?.cursors.select(id)
            self?.manager?.cursorChanged()
        }
        session.onNotice = { [weak self] text in self?.notify(text) }
        session.onFilesDropped = { [weak self] result in
            // A window that took them shows it; otherwise say where they are.
            guard !result.taken else { return }
            self?.notify(result.saved ? DropCopy.saved : DropCopy.failed)
        }
        session.onClipboard = { [weak self] content in self?.manager?.receiveClipboard(content) }
        session.onMenus = { [weak self] bar in self?.manager?.menus.receive(bar) }
        session.onShape = { [weak self] shape in self?.manager?.receive(shape) }
        session.onMicrophone = { [weak self, weak session] state in
            guard let self, let session, self.session === session else { return }
            self.setHostMicrophone(state)
        }
        session.audio = audio
        session.connect(hello: hello, key: key)
    }

    private func ready(_ welcome: Welcome, _ session: RemoteSession) {
        failuresInARow = 0
        retrying = false
        self.welcome = welcome
        hostSendsAppIcons = welcome.appIcons == true
        // Another Mac has other apps, at other places.
        if hostName != welcome.hostName || welcome.apps != true {
            app.picker.update(mac: id) { group in
                group.apps = []
                group.appIcons = [:]
            }
            launchIconsAsked = []
        }
        hostListsApps = welcome.apps == true
        if app.picker.opening?.mac == id { app.picker.opening = nil }
        openingWindow = nil
        hostName = welcome.hostName
        Log.info("app: connected to \(hostName) at \(address):\(port)\(welcome.multiDevice == true ? ", which serves several devices" : "")")
        setState(.ready)
        warnIfRelayed(session)
        session.send(.audio(enabled: app.wantsSound))
        session.send(.listWindows)
        if hostListsApps { session.send(.listApps) }
        app.picker.update(mac: id) { $0.previews = [:] }
        askForPreviews(force: true)
        app.linkBecameReady(self)
    }

    private func failed(_ reason: String, _ session: RemoteSession) {
        let wasFailing = retrying
        welcome = nil
        failureCanPair = !(session.problem == .turnedAway && session.refusal != nil)
        // Said once, as the reason, not again in the footer.
        if app.picker.notice == app.noticeText(reason, from: self) { app.picker.notice = nil }
        setHostMicrophone(nil)
        closeWindows()
        failuresInARow += 1
        // The way there may be over Tailscale; see what it says now.
        app.directory.refreshTailscale()
        // Another device took this Mac's place at an older host, which
        // serves one at a time. Coming back by itself would take the host
        // from it again, and the two would trade places every few seconds.
        // Only this Mac waits: the others are not touched.
        if session.problem == .endedByHost, session.farewell == .replaced {
            Log.info("app: another device has \(name); waiting to be asked back")
            setState(.replaced)
            if !wasFailing { app.connectionLost(self) }
            return
        }
        setState(.failed(reason))
        // The list comes forward once, when the connection is lost, not
        // again at every failed retry.
        if !wasFailing { app.connectionLost(self) }
        // Keep trying: the host may simply not be up yet. If the same Mac is
        // seen under another address, this Mac has moved to another
        // network, or back: try it there.
        // 3 seconds after the first failure, then longer, up to 30.
        let wait = min(30, 3 * pow(2, Double(min(failuresInARow, 5) - 1)))
        reconnectTimer = Timer.scheduledTimer(withTimeInterval: wait, repeats: false) { [weak self] _ in
            guard let self, !self.ended else { return }
            if let other = self.app.directory.alternative(to: self.address) {
                Log.info("app: \(self.address) does not answer; the same Mac is at \(other)")
                self.address = other
                self.app.addressChanged(of: self)
            }
            self.connect(retry: true)
        }
    }

    private func stageChanged(_ stage: StageInfo?, _ session: RemoteSession) {
        closeWindows()
        guard let stage else {
            pulled.removeAll()
            return
        }
        let screen = stageScreen ?? NSScreen.main ?? NSScreen.screens[0]
        let manager = MirrorManager(session: session, stage: stage, screen: screen, mac: id, macName: name)
        manager.pointerIsScripted = app.options.script != nil
        manager.comeForward = handedOver
        handedOver = []
        // The last window has gone back or was closed: offer the list again.
        manager.onEmpty = { [weak self] in self?.app.mirrorsEmptied() }
        manager.onSendBack = { [weak self] id in self?.release(windowID: id) }
        manager.onList = { [weak self] in self?.app.showPicker() }
        manager.onDropNotice = { [weak self] text in self?.notify(text) }
        manager.onApps = { [weak self] _ in self?.app.mirrorsChanged() }
        self.manager = manager
    }

    /// The windows of this Mac leave the screen, and its Dock tiles go.
    private func closeWindows() {
        guard let manager else { return }
        self.manager = nil
        manager.closeAll()
        app.mirrorsChanged()
    }

    private func setState(_ new: State) {
        guard new != state else { return }
        state = new
        if new != .ready { forgetList() }
        publish()
        app.linkChanged(self)
    }

    /// Not connected: what the host listed may be gone, and none of it
    /// could be fetched now. The list shows this Mac's heading alone.
    private func forgetList() {
        catalog = []
        app.picker.update(mac: id) { group in
            group.windows = []
            group.previews = [:]
        }
        if app.picker.pulling?.mac == id { app.picker.pulling = nil }
    }

    /// What the list shows of this Mac, apart from its windows and pictures.
    func publish() {
        let name = name, address = address, state = state, canPair = failureCanPair
        let hostID = app.directory.hostID(for: address)
        app.picker.update(mac: id) { group in
            group.name = name
            group.address = address
            group.hostID = hostID
            group.state = state
            group.canPair = canPair
        }
    }

    private func setHostMicrophone(_ state: MicrophoneState?) {
        guard state != hostMicrophone else { return }
        hostMicrophone = state
        app.hostMicrophoneChanged(of: self)
    }

    /// Something the list's footer says about this Mac.
    private func notify(_ text: String) {
        app.picker.notice = app.noticeText(text, from: self)
    }

    /// Over Tailscale the picture may travel through one of its relays,
    /// which is slow. Said once the connection has had time to find the
    /// direct way.
    private func warnIfRelayed(_ session: RemoteSession) {
        let target = address
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self, weak session] in
            guard let self, let session, self.session === session else { return }
            self.app.directory.relayed(target) { [weak self, weak session] relayed in
                guard let self, let session, self.session === session, let relayed else { return }
                Log.info("net: \(target) is reached over Tailscale, \(relayed ? "through a relay" : "directly")")
                guard relayed else { return }
                self.notify(L("当前通过 Tailscale 中继连接，画面较模糊且存在延迟。当两侧网络条件允许时，Tailscale 会自动切换为直连。", "Connected through a Tailscale relay, so the image is softer and lags. Tailscale switches to a direct connection automatically when both networks allow it."))
            }
        }
    }

    // MARK: Windows

    /// The window list shows pictures of the windows; they are asked for
    /// when the list comes up and every few seconds while it is on screen.
    func askForPreviews(force: Bool) {
        guard isReady, force || Date().timeIntervalSince(previewsAsked) > 6 else { return }
        previewsAsked = Date()
        session?.send(.requestPreviews(maxSide: 560))
    }

    /// The list came up: what is there now, and what could be opened.
    func refreshList(apps: Bool) {
        guard isReady else { return }
        session?.send(.listWindows)
        if apps && hostListsApps { session?.send(.listApps) }
    }

    func requestAppIcon(pid: Int32) {
        guard hostSendsAppIcons else { return }
        session?.send(.requestAppIcon(pid: pid, side: DockTiles.iconSide))
    }

    func setSound(_ enabled: Bool) {
        session?.send(.audio(enabled: enabled))
    }

    func pull(_ window: WindowInfo, focus: Bool = true) {
        pull(id: window.id, label: "\(window.app) — \(window.title)", focus: focus)
    }

    private func pull(id window: UInt32, label: String, focus: Bool = true) {
        // Already here: just bring it forward.
        if focus, let mirrored = manager?.window(id: window) {
            if mirrored.isMiniaturized { mirrored.deminiaturize(nil) }
            mirrored.makeKeyAndOrderFront(nil)
            app.pickerWindow?.orderOut(nil)
            if window == openingWindow {
                openingWindow = nil
                app.picker.opening = nil
            }
            return
        }
        Log.info("app: pulling \(window) \(label) from \(name)")
        app.picker.pulling = WindowKey(mac: id, id: window)
        // Remote windows appear on the screen the list is on. Once a stage
        // exists it stays on the screen it was made for.
        if manager == nil {
            stageScreen = app.pickerWindow?.screen ?? NSScreen.main ?? NSScreen.screens[0]
        }
        guard let screen = stageScreen else { return }
        session?.send(.pull(windowID: window, focus: focus, screen: Self.screenInfo(screen)))
    }

    /// Opens an app on this Mac. Its answer names the window to fetch
    /// (`onAppOpened`).
    func open(_ launchable: LaunchableApp) {
        // One at a time: the row that was clicked shows it is busy.
        guard app.picker.opening == nil, let session else { return }
        let opening = AppPath(mac: id, path: launchable.path)
        Log.info("app: opening \(launchable.path) on \(name)")
        app.picker.opening = opening
        app.picker.notice = nil
        session.send(.openApp(path: launchable.path))
        // An answer that never comes must not leave the list waiting.
        DispatchQueue.main.asyncAfter(deadline: .now() + 30) { [weak self, weak session] in
            guard let self, self.session === session, self.app.picker.opening == opening, self.openingWindow == nil else { return }
            self.app.picker.opening = nil
            self.notify(LaunchCopy.noWindow(launchable.name))
        }
    }

    /// Puts a window back on this Mac, where it stays open.
    func release(windowID: UInt32) {
        Log.info("app: sending \(windowID) back to \(name)")
        pulled.remove(windowID)
        session?.send(.release(windowID: windowID))
        session?.send(.listWindows)
    }

    /// Another device fetched one of this client's windows from the host:
    /// it goes from here, and the list says where it went.
    private func taken(_ taken: WindowTaken) {
        let title = taken.title.isEmpty
            ? manager?.window(id: taken.windowID)?.info.app ?? catalog.first { $0.id == taken.windowID }?.app ?? ""
            : taken.title
        Log.info("app: \(taken.by) took \(taken.windowID) from \(name)")
        pulled.remove(taken.windowID)
        manager?.letGo(of: taken.windowID)
        notify(MacsCopy.taken(title, by: taken.by))
        app.revealPicker()
        session?.send(.listWindows)
    }

    /// The user pushed a window against this Mac's edge that faces the one
    /// here: it comes in at this Mac's matching edge, where the pointer held
    /// it, on the screen at that side.
    private func receive(_ over: HandOver) {
        if let mirrored = manager?.window(id: over.windowID) {
            if mirrored.isMiniaturized { mirrored.deminiaturize(nil) }
            mirrored.orderFrontRegardless()
            return
        }
        if manager == nil {
            stageScreen = over.display.flatMap(Self.screen(uuid:)) ?? Self.screen(at: over.edge)
        }
        guard let screen = stageScreen else { return }
        // Frames in `pull` count from the stage's top-left corner, above its
        // menu bar. Before there is a stage its menu bar's height is not
        // known: this screen's own is the best guess, and a window for the
        // bottom edge is asked for past it, which the host brings back to
        // the very bottom.
        var below = manager?.mapping.stageVisible.origin
            ?? CGPoint(x: 0, y: screen.frame.maxY - screen.visibleFrame.maxY)
        if manager == nil, over.edge == .bottom { below.y += 10_000 }
        let frame = over.frame(in: screen.visibleFrame.size).offsetBy(dx: below.x, dy: below.y)
        Log.info("app: \(over.windowID) handed over by \(name) at the \(over.edge.rawValue) edge, to \(frame)")
        if let manager { manager.comeForward.insert(over.windowID) } else { handedOver.insert(over.windowID) }
        app.picker.pulling = WindowKey(mac: id, id: over.windowID)
        session?.send(.pull(windowID: over.windowID, focus: true, screen: Self.screenInfo(screen), frame: StageRect(frame)))
    }

    static func screenInfo(_ screen: NSScreen) -> ScreenInfo {
        let visible = screen.visibleFrame
        return ScreenInfo(visibleWidth: visible.width, visibleHeight: visible.height, scale: screen.backingScaleFactor,
                          refreshRate: Double(screen.maximumFramesPerSecond))
    }

    /// The screen whose display has this UUID (Universal Control's names).
    private static func screen(uuid: String) -> NSScreen? {
        NSScreen.screens.first { screen in
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return false }
            return UniversalControl.uuid(of: number.uint32Value) == uuid.uppercased()
        }
    }

    /// The screen farthest out on one side.
    private static func screen(at edge: ScreenEdge) -> NSScreen? {
        let screens = NSScreen.screens
        switch edge {
        case .left: return screens.min { $0.frame.minX < $1.frame.minX }
        case .right: return screens.max { $0.frame.maxX < $1.frame.maxX }
        case .top: return screens.max { $0.frame.maxY < $1.frame.maxY }
        case .bottom: return screens.min { $0.frame.minY < $1.frame.minY }
        }
    }

    // MARK: Inspection (for tests and debugging)

    var summary: [String: Any] {
        [
            "id": id, "name": name, "address": address, "port": Int(port), "state": "\(state)",
            "multiDevice": welcome?.multiDevice ?? false,
            "stage": manager != nil,
            "pulled": pulled.sorted().map(Int.init),
            "windows": manager?.describe() ?? [],
            "catalog": catalog.map { ["id": $0.id, "app": $0.app, "title": $0.title, "onStage": $0.onStage,
                                      "elsewhere": $0.elsewhere ?? ""] },
            "hostMicrophone": hostMicrophone.map { ["device": $0.device ?? "", "recording": $0.recording] } ?? [:],
            "audio": audio.summary,
        ]
    }
}
