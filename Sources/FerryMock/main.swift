import AppKit
import CoreVideo
import FerryKit
import Network

// A stand-in for Ferry Host: made-up windows that draw what they are sent.
//
//   swift run FerryMock [--port 7420] [--name "Ferry Mock"] [--advertise]
//
// Sound, for testing a client's:
//
//   --sound <Hz>              sends a quiet tone as the remote apps' sound
//                             while the client wants sound
//   --microphone <name>       says it has a virtual microphone of this name
//                             (without it: none)
//   --recording 3-8,12-15     an app records from it during these seconds
//                             after the client said hello; SIGUSR1 also
//                             starts one recording, SIGUSR2 stops it
//   --recording-app <name>    the app's name (语音备忘录)
//   --mic-report <file>       what arrived from the client's microphone,
//                             as JSON, rewritten twice a second
//
// Ordinary-looking windows instead of the test windows, for pictures:
//
//   --demo                    Notes, Terminal, Calculator and TextEdit, in
//                             English, with this Mac's icons for
//                             them and their menus (DemoWindows.swift); the
//                             host is called "Mac mini" unless --name says
//   --appearance light|dark   how those windows look (light)
//   --demo-pictures <dir>     writes those windows' pictures, their icons
//                             and windows.json into <dir> and exits, without
//                             serving anything (Scripts/readme-demo.sh)
//
// As a Mac on macOS 27 does while its display is captured:
//
//   --share-cover             the front window's three buttons are under a
//                             small window of their own, which shows a grey
//                             capsule in their place
//
// As Ferry Host does when a window is dragged against the edge that faces
// the client (EdgeSender):
//
//   --hand-over 3:101:left:0.5,7:102:bottom:0.5:last
//                             at 3 seconds after hello, hands window 101
//                             over at the client's left edge, half way
//                             down; at 7, window 102 at the bottom edge of
//                             the client's last display (as its hello lists
//                             them; "first" too), in the middle, as Ferry
//                             Host does when Universal Control's arrangement
//                             names the display. Only to a client that takes
//                             hand-overs.
//
// It speaks the real protocol over the real connection (pairing included:
// it allows every request after a second and prints the number), but owns
// no display and touches nothing on this Mac: no permissions, no pointer,
// no other app's windows. Each window draws its own size, where it was
// tapped, what was typed into it and how far it was scrolled, so a client's
// input can be checked by looking at the client. Everything received is
// also printed, one line each.
//
// The windows stand for the kinds a client must cope with: one that takes
// any size, one that will not get narrow, one that never changes size.

setvbuf(stdout, nil, _IOLBF, 0)
Log.echo = false

struct MockWindow {
    var id: UInt32
    var pid: Int32
    var app: String
    var title: String
    var minSize: CGSize
    var maxSize: CGSize
    var color: NSColor
    var bundleID: String?
    /// On the stage, in stage points; nil while not fetched.
    var frame: CGRect?
    var home = CGRect(x: 80, y: 80, width: 900, height: 640)
    var scroll = CGPoint.zero
    var typed = ""
    var marks: [(point: CGPoint, label: String)] = []
    var magnification = 1.0

    func fitted(_ wanted: CGSize) -> CGSize {
        CGSize(width: min(max(wanted.width, minSize.width), maxSize.width),
               height: min(max(wanted.height, minSize.height), maxSize.height))
    }
}

final class MockHost {
    private let queue = DispatchQueue.main
    private let identity: DeviceIdentity
    private let store: PairingStore
    private let listener: SessionListener
    private let pairing: PairingServer
    private var connection: FerryConnection?
    /// Set: every client is turned away, with this notice when not empty.
    var refusal: String?
    /// The front window's buttons are covered, as macOS 27 covers them.
    var shareCover = false
    var pairDelay = 1.0
    /// --hand-over: when (seconds after hello), which window, where.
    var handOvers: [(after: Double, id: UInt32, edge: ScreenEdge, along: Double, display: String?)] = []
    /// Connected and not yet heard from; one of them becomes the session.
    private var candidates: [FerryConnection] = []
    private var windows: [MockWindow]
    /// The usable part of the stage, below a made-up menu bar.
    private var stage: CGRect?
    private let scale = 2.0
    private var encoder: Encoder?
    private var encoderSize = (0, 0)
    private var seq: UInt32 = 0
    private var wantKeyframe = true
    private var dirty = false
    /// A menu opened by a right click: a floating window of its own.
    private var menu: (frame: CGRect, owner: UInt32)?
    private var dialog: CGRect?
    private var started = Date()
    private let name: String
    private let sound: MockSound
    /// Set by --demo: what the windows look like.
    private let demo: DemoWindows?

    init(port: UInt16, name: String, advertise: Bool, sound: MockSound, demo: DemoWindows? = nil) throws {
        // Another port is another mock, with its own identity and pairings.
        let folder = port == Ferry.defaultPort ? "ferry-mock" : "ferry-mock-\(port)"
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(folder)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        self.name = name
        self.sound = sound
        self.demo = demo
        identity = DeviceIdentity.current(in: directory, name: name)
        store = PairingStore(directory: directory.appendingPathComponent("paired"))
        listener = SessionListener(port: port, service: advertise ? Discovery.service(for: identity) : nil)
        pairing = try PairingServer(identity: identity, store: store, port: port + 1)
        let huge = CGSize(width: 4000, height: 4000)
        if let demo {
            // Each starts at the size it is drawn at, its title bar included,
            // and is drawn again at the size a client asks for.
            windows = demo.apps.map {
                let size = demo.windowSize($0.id)
                return MockWindow(id: $0.id, pid: $0.pid, app: $0.name, title: $0.title, minSize: demo.minimumSize($0.id),
                                  maxSize: demo.resizable($0.id) ? huge : size,
                                  color: .windowBackgroundColor, bundleID: $0.bundleID, home: CGRect(origin: $0.origin, size: size))
            }
            return
        }
        windows = [
            MockWindow(id: 101, pid: 11, app: "Notes", title: "购物清单", minSize: CGSize(width: 300, height: 200),
                       maxSize: huge, color: NSColor(srgbRed: 0.99, green: 0.96, blue: 0.84, alpha: 1)),
            MockWindow(id: 102, pid: 12, app: "Terminal", title: "zsh — 80×24", minSize: CGSize(width: 200, height: 120),
                       maxSize: huge, color: NSColor(srgbRed: 0.10, green: 0.11, blue: 0.13, alpha: 1)),
            MockWindow(id: 103, pid: 13, app: "Xcode", title: "Ferry — Session.swift", minSize: CGSize(width: 800, height: 500),
                       maxSize: huge, color: NSColor(srgbRed: 0.93, green: 0.94, blue: 0.96, alpha: 1)),
            MockWindow(id: 104, pid: 14, app: "Calculator", title: "Calculator", minSize: CGSize(width: 230, height: 408),
                       maxSize: CGSize(width: 230, height: 408), color: NSColor(srgbRed: 0.16, green: 0.16, blue: 0.17, alpha: 1)),
            MockWindow(id: 105, pid: 12, app: "Terminal", title: "ssh mini — top", minSize: CGSize(width: 200, height: 120),
                       maxSize: huge, color: NSColor(srgbRed: 0.05, green: 0.16, blue: 0.20, alpha: 1)),
        ]
    }

    func start() {
        listener.onConnection = { [weak self] nw in self?.accept(nw) }
        listener.onReady = { port in print("mock: listening on port \(port)") }
        listener.start(keys: keys())
        pairing.onRequest = { [weak self] request in
            print("mock: pairing asked by \(request.clientName), number \(request.code); allowing")
            self?.queue.asyncAfter(deadline: .now() + (self?.pairDelay ?? 1)) { request.answer(true) }
        }
        pairing.onPaired = { [weak self] device in
            guard let self else { return }
            print("mock: paired with \(device.name)")
            self.listener.start(keys: self.keys())
        }
        pairing.start()
        Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in self?.render(force: true) }
        Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { [weak self] _ in self?.render(force: false) }
    }

    /// Those it has paired with, and the Scripts/deploy.sh secret when this
    /// Mac has one: a Mac client built here then connects without pairing,
    /// which would leave a mock host among the user's paired Macs.
    private func keys() -> [FerrySecurity.PreSharedKey] {
        let paired = store.all().map { FerrySecurity.PreSharedKey(identity: $0.id, secret: $0.key) }
        return paired + ((try? FerrySecurity.loadSecret()).map { [.legacy($0)] } ?? [])
    }

    private func accept(_ nw: NWConnection) {
        let connection = FerryConnection(nw, queue: queue)
        candidates.append(connection)
        connection.onFrame = { [weak self, weak connection] kind, data in
            guard let self, let connection else { return }
            if kind == .audio, self.connection === connection, let (header, samples) = AudioFrameHeader.decode(data) {
                return self.sound.received(header, samples)
            }
            guard kind == .control else { return }
            do {
                let message = try JSONDecoder().decode(ClientMessage.self, from: data)
                if case .hello = message {
                    // The newest connection is the session.
                    if self.connection !== connection, let old = self.connection {
                        old.send(HostMessage.goodbye(.replaced))
                        old.cancelAfterSending()
                    }
                    self.connection = connection
                    self.candidates.removeAll { $0 === connection }
                    self.reset()
                }
                guard self.connection === connection else { return }
                self.handle(message)
            } catch {
                print("mock: undecodable message: \(error)")
            }
        }
        connection.onClosed = { [weak self, weak connection] _ in
            self?.candidates.removeAll { $0 === connection }
            guard let self, self.connection === connection else { return }
            print("mock: client gone")
            self.connection = nil
            self.sound.clientGone()
            self.reset()
        }
        connection.start()
    }

    private func reset() {
        for index in windows.indices { windows[index].frame = nil }
        stage = nil
        menu = nil
        dialog = nil
        encoder = nil
        wantKeyframe = true
    }

    private func send(_ message: HostMessage) {
        connection?.send(message)
    }

    private func index(of id: UInt32) -> Int? { windows.firstIndex { $0.id == id } }

    /// The window a stage point is in, front one first.
    private func window(at point: CGPoint) -> Int? {
        windows.firstIndex { $0.frame?.contains(point) == true }
    }

    // MARK: Messages

    private func handle(_ message: ClientMessage) {
        switch message {
        case .hello(let hello):
            print("mock: hello from \(hello.clientName), version \(hello.version)")
            if let refusal {
                // As the host does when it will not have a client.
                print("mock: refusing\(refusal.isEmpty ? " without a word" : ": \(refusal)")")
                if refusal.isEmpty {
                    connection?.cancel()
                } else {
                    send(.notice(refusal))
                    connection?.cancelAfterSending()
                }
                return
            }
            send(.welcome(Welcome(version: Ferry.protocolVersion, hostName: name, screenRecording: true,
                                  accessibility: true, tailscaleAddress: nil, appIcons: true, desktop: true, handOver: true, apps: true,
                                  videoLimits: true)))
            if let video = hello.video { print("mock: video limits \(video)") }
            if let connection { sound.hello(connection, version: hello.version) }
            if hello.handOver == true {
                for planned in handOvers {
                    queue.asyncAfter(deadline: .now() + planned.after) {
                        guard let window = self.windows.first(where: { $0.id == planned.id }) else { return }
                        let size = (window.frame ?? window.home).size
                        let displays = hello.displays ?? []
                        let display = planned.display == "first" ? displays.first : planned.display == "last" ? displays.last : nil
                        print("mock: handing over \(planned.id) at the \(planned.edge.rawValue) edge, \(planned.along) along, display \(display ?? "none") of \(displays)")
                        self.send(.handOver(HandOver(windowID: planned.id, edge: planned.edge, along: planned.along,
                                                     grabX: display == nil ? 150 : size.width / 2,
                                                     grabY: display == nil ? 12 : size.height / 2,
                                                     width: size.width, height: size.height, display: display)))
                    }
                }
            } else if !handOvers.isEmpty {
                print("mock: this client does not take hand-overs")
            }
        case .listWindows:
            let list = windows.map {
                WindowInfo(id: $0.id, pid: $0.pid, app: $0.app, bundleID: $0.bundleID ?? "mock.\($0.app.lowercased())", title: $0.title,
                           width: ($0.frame ?? $0.home).width, height: ($0.frame ?? $0.home).height,
                           onStage: $0.frame != nil, minimized: false)
            }
            var seen = Set<Int32>()
            let icons = windows.filter { seen.insert($0.pid).inserted }.compactMap { window in
                icon(of: window, side: 64).map { AppIcon(pid: window.pid, png: $0) }
            }
            send(.windowList(windows: list, icons: icons))
        case .watchDesktop:
            print("mock: watch desktop")
            desktopWatched = true
            sendDesktop()
        case .requestAppIcon(let pid, let side):
            if let window = windows.first(where: { $0.pid == pid }), let png = icon(of: window, side: Double(side)) {
                send(.appIcon(AppIcon(pid: pid, png: png)))
            }
        case .listApps:
            send(.appList(Self.launchable.map { LaunchableApp(path: Self.path(of: $0), name: $0, bundleID: "mock.\($0.lowercased())") }))
        case .requestLaunchIcons(let paths, let side):
            for path in paths {
                guard let name = Self.launchable.first(where: { Self.path(of: $0) == path }),
                      let png = launchIcon(name, path: path, side: Double(side)) else { continue }
                send(.launchIcon(LaunchIcon(path: path, png: png)))
            }
        case .openApp(let path):
            print("mock: open \(path)")
            guard let name = Self.launchable.first(where: { Self.path(of: $0) == path }) else {
                return send(.appOpened(AppOpened(path: path, windowID: nil, failure: "The file doesn’t exist.")))
            }
            // A real app takes a moment to start and show its window.
            queue.asyncAfter(deadline: .now() + 0.8) {
                switch name {
                case "Music":
                    // Starts, and shows no window.
                    self.send(.appOpened(AppOpened(path: path, windowID: nil)))
                case "Weather":
                    self.send(.appOpened(AppOpened(path: path, windowID: nil,
                                                   failure: "The application “Weather” could not be launched because it is damaged.")))
                default:
                    // Running: its front window. Not running: a new one.
                    if let window = self.windows.first(where: { $0.app == name }) {
                        return self.send(.appOpened(AppOpened(path: path, windowID: window.id)))
                    }
                    let id = (self.windows.map(\.id).max() ?? 100) + 1
                    self.windows.append(MockWindow(
                        id: id, pid: Int32(id), app: name, title: name, minSize: CGSize(width: 300, height: 200),
                        maxSize: CGSize(width: 4000, height: 4000), color: Self.colour(of: name),
                        home: CGRect(x: 120, y: 120, width: 640, height: 440)))
                    self.send(.appOpened(AppOpened(path: path, windowID: id)))
                }
            }
        case .requestPreviews(let maxSide):
            for window in windows {
                let size = window.frame?.size ?? window.home.size
                let factor = min(Double(maxSide) / size.width, Double(maxSide) / size.height, 2)
                let pixels = CGSize(width: size.width * factor, height: size.height * factor)
                guard let jpeg = Self.bitmap(size: pixels, draw: { rect in
                    NSGraphicsContext.current?.cgContext.scaleBy(x: factor, y: factor)
                    self.draw(window, in: CGRect(origin: .zero, size: size))
                })?.representation(using: .jpeg, properties: [.compressionFactor: 0.6]) else { continue }
                send(.preview(WindowPreview(windowID: window.id, jpeg: jpeg, width: Int(pixels.width), height: Int(pixels.height))))
            }
        case .pull(let id, _, let screen, let frame):
            print("mock: pull \(id) screen \(Int(screen.visibleWidth))x\(Int(screen.visibleHeight)) @\(screen.scale)x frame \(frame.map { "\(Int($0.x)),\(Int($0.y)) \(Int($0.width))x\(Int($0.height))" } ?? "none")")
            guard index(of: id) != nil else {
                return send(.pulled(windowID: id, ok: false, message: "That window no longer exists."))
            }
            // A real host takes about two seconds over its first stage.
            // A demo window takes a little longer, to be seen arriving.
            let delay = stage == nil ? 1.2 : demo == nil ? 0.15 : 0.6
            queue.asyncAfter(deadline: .now() + delay) {
                if self.stage == nil {
                    let visible = CGRect(x: 0, y: 37, width: screen.visibleWidth, height: screen.visibleHeight)
                    self.stage = visible
                    self.send(.stage(StageInfo(width: visible.width, height: visible.maxY, visible: StageRect(visible), scale: self.scale)))
                    self.sendDesktop()
                }
                // Looked up again: a window fetched meanwhile went to the front.
                guard let index = self.index(of: id) else { return }
                self.windows[index].frame = self.placed(index, frame?.cgRect ?? CGRect(origin: self.demo == nil ? CGPoint(x: 100, y: 100) : self.windows[index].home.origin,
                                                                       size: self.windows[index].home.size))
                // Fetched last is in front.
                let window = self.windows.remove(at: index)
                self.windows.insert(window, at: 0)
                self.send(.pulled(windowID: id, ok: true, message: nil))
                // Demo windows keep the client's rounded corners.
                if self.demo == nil {
                    self.send(.shape(WindowShape(windowID: id, side: 0, scale: self.scale, alpha: Data())))
                }
                self.wantKeyframe = true
                self.dirty = true
            }
        case .place(let id, let frame):
            guard let index = index(of: id), windows[index].frame != nil else {
                return send(.placed(windowID: id, frame: nil))
            }
            // An app takes a moment to lay itself out again.
            queue.asyncAfter(deadline: .now() + 0.08) {
                guard let index = self.index(of: id) else { return }
                let taken = self.placed(index, frame.cgRect)
                self.windows[index].frame = taken
                print("mock: place \(id) asked \(Int(frame.width))x\(Int(frame.height)) at \(Int(frame.x)),\(Int(frame.y)) → \(Int(taken.width))x\(Int(taken.height)) at \(Int(taken.minX)),\(Int(taken.minY))")
                self.send(.placed(windowID: id, frame: StageRect(taken)))
                self.dirty = true
            }
        case .release(let id):
            print("mock: release \(id)")
            if let index = index(of: id) {
                windows[index].frame = nil
                if menu?.owner == id { menu = nil }
            }
            dirty = true
        case .focus(let id):
            print("mock: focus \(id)")
            // In front of the others, as on a real host.
            if let index = index(of: id), windows[index].frame != nil {
                let window = windows.remove(at: index)
                windows.insert(window, at: 0)
                dirty = true
            }
        case .tap(let tap):
            print(String(format: "mock: tap button %d count %d at %.1f,%.1f reach %.1f flags %llx", tap.button, tap.clickCount, tap.x, tap.y, tap.reach, tap.flags))
            click(CGPoint(x: tap.x, y: tap.y), button: tap.button, count: tap.clickCount)
        case .mouse(let event):
            if event.kind != .move || true {
                print(String(format: "mock: mouse %@ button %d at %.1f,%.1f flags %llx", event.kind.rawValue, event.button, event.x, event.y, event.flags))
            }
            let point = CGPoint(x: event.x, y: event.y)
            if event.kind == .down { click(point, button: event.button, count: event.clickCount, label: "↓") }
            if event.kind == .drag, let index = window(at: point), let frame = windows[index].frame {
                windows[index].marks.append((CGPoint(x: point.x - frame.minX, y: point.y - frame.minY), "·"))
                dirty = true
            }
            if event.kind == .up, let index = window(at: point), let frame = windows[index].frame {
                windows[index].marks.append((CGPoint(x: point.x - frame.minX, y: point.y - frame.minY), "↑"))
                dirty = true
            }
        case .scroll(let scroll):
            print(String(format: "mock: scroll %@ %.1f,%.1f at %.1f,%.1f", scroll.phase.rawValue, scroll.dx, scroll.dy, scroll.x, scroll.y))
            if let index = window(at: CGPoint(x: scroll.x, y: scroll.y)) {
                windows[index].scroll.x += scroll.dx
                windows[index].scroll.y += scroll.dy
                dirty = true
            }
        case .magnify(let pinch):
            print(String(format: "mock: magnify %@ %.3f at %.1f,%.1f", pinch.phase.rawValue, pinch.magnification, pinch.x, pinch.y))
            if let index = window(at: CGPoint(x: pinch.x, y: pinch.y)) {
                windows[index].magnification *= 1 + pinch.magnification
                dirty = true
            }
        case .text(let text):
            print("mock: text \(text.debugDescription)")
            if !windows.isEmpty, windows[0].frame != nil {
                windows[0].typed += text
                dirty = true
            }
        case .key(let key):
            print(String(format: "mock: key %d %@ flags %llx%@", key.keyCode, key.down ? "down" : "up", key.flags, key.isRepeat ? " repeat" : ""))
            guard key.down, !windows.isEmpty, windows[0].frame != nil else { return }
            if key.keyCode == MacKey.delete, !windows[0].typed.isEmpty { windows[0].typed.removeLast() }
            if key.keyCode == MacKey.returnKey { windows[0].typed += "\n" }
            dirty = true
        case .requestMenus:
            guard let front = windows.first(where: { $0.frame != nil }) else { return }
            func item(_ title: String, key: String? = nil, enabled: Bool = true, mark: String? = nil) -> MenuEntry {
                MenuEntry(title: title, enabled: enabled, mark: mark, key: key, modifiers: key == nil ? 0 : 1 << 20,
                          separator: false, children: nil)
            }
            let separator = MenuEntry(title: "", enabled: true, mark: nil, key: nil, modifiers: 0, separator: true, children: nil)
            func menu(_ title: String, _ items: [MenuEntry]) -> MenuEntry {
                MenuEntry(title: title, enabled: true, mark: nil, key: nil, modifiers: 0, separator: false, children: items)
            }
            if let app = demo?.apps.first(where: { $0.pid == front.pid }) {
                return send(.menus(MenuBar(pid: front.pid, app: front.app, menus: app.menus.enumerated().map { index, entry in
                    menu(entry.title, entry.items.map { item($0, key: index == 0 && $0 == entry.items.last ? "q" : nil) })
                })))
            }
            send(.menus(MenuBar(pid: front.pid, app: front.app, menus: [
                menu(front.app, [item("About \(front.app)"), separator, item("Settings…", key: ","), separator, item("Quit \(front.app)", key: "q")]),
                menu("Edit", [item("Undo", key: "z"), separator, item("Cut", key: "x"), item("Copy", key: "c"), item("Paste", key: "v"),
                              item("Select All", key: "a"), separator, menu("Find", [item("Find…", key: "f"), item("Find Next", key: "g")])]),
                menu("View", [item("Show Sidebar", mark: "✓"), item("Enter Full Screen", enabled: false)]),
                menu("Test", [item("Open Dialog"), item("Clear")]),
            ])))
        case .chooseMenu(_, let path, let titles):
            print("mock: menu \(titles.joined(separator: " › ")) \(path)")
            guard !windows.isEmpty, let frame = windows[0].frame else { return }
            switch titles.last {
            case "Copy":
                send(.clipboard(ClipboardContent(items: ["public.utf8-plain-text": Data(windows[0].typed.utf8)])))
            case "Clear":
                windows[0].typed = ""
                windows[0].marks = []
                windows[0].scroll = .zero
            case "Open Dialog":
                // Where a system would put it: the middle of the display,
                // and then, as the real host does, over the fetched window.
                let size = CGSize(width: min(420, frame.width - 20), height: 180)
                dialog = CGRect(x: frame.midX - size.width / 2, y: frame.midY - size.height / 2, width: size.width, height: size.height)
            default:
                windows[0].marks.append((CGPoint(x: 20, y: 60), "menu: \(titles.last ?? "")"))
            }
            dirty = true
        case .requestKeyframe:
            wantKeyframe = true
            dirty = true
        case .ping(let id, let clientTime):
            send(.pong(id: id, clientTime: clientTime, hostTime: uptime()))
        case .crossing(let crossing):
            // How far the host clock is from when it arrived tells whether
            // the client converted its time.
            print("mock: crossing \(crossing.kind.rawValue) at the \(crossing.edge.rawValue) edge, \(String(format: "%.2f", uptime() - crossing.time)) s ago")
        case .clipboard(let content):
            print("mock: clipboard \(content.items.keys.sorted())")
        case .inputSource(let id):
            print("mock: input source \(id)")
        case .videoLimits(let limits):
            print("mock: video limits \(limits)")
        case .audio(let enabled):
            print("mock: sound \(enabled ? "on" : "off")")
            sound.remoteSoundWanted = enabled
        case .videoDelay, .raw:
            break
        }
    }

    /// Where a window ends up when asked into `frame`, as on the host: its
    /// app's limits decide the size, the corner asked for stays where it was
    /// asked, and a window that came out larger is moved back onto the stage.
    private func placed(_ index: Int, _ frame: CGRect) -> CGRect {
        guard let stage else { return frame }
        let size = windows[index].fitted(CGSize(width: min(frame.width, stage.width), height: min(frame.height, stage.height)))
        var x = min(max(frame.minX, stage.minX), stage.maxX - min(frame.width, stage.width))
        var y = min(max(frame.minY, stage.minY), stage.maxY - min(frame.height, stage.height))
        x = max(min(x, stage.maxX - size.width), stage.minX)
        y = max(min(y, stage.maxY - size.height), stage.minY)
        return CGRect(x: x.rounded(), y: y.rounded(), width: size.width, height: size.height)
    }

    private func click(_ point: CGPoint, button: Int, count: Int, label: String? = nil) {
        if let dialog, dialog.contains(point) {
            self.dialog = nil
            dirty = true
            return
        }
        if let open = menu {
            // A click anywhere closes a menu; inside it, it chooses.
            menu = nil
            if open.frame.contains(point), let index = index(of: open.owner) {
                let row = Int((point.y - open.frame.minY - 6) / 24)
                windows[index].marks.append((CGPoint(x: 20, y: 80), "context item \(row + 1)"))
            }
            dirty = true
            return
        }
        guard let index = window(at: point), let frame = windows[index].frame, let stage else { return }
        let local = CGPoint(x: point.x - frame.minX, y: point.y - frame.minY)
        if button == 1 {
            // A context menu opens down and to the right of the pointer, and
            // the other way where the display ends, as a system's does.
            let size = CGSize(width: 220, height: 6 + 24 * 9 + 6)
            let x = point.x + size.width <= stage.maxX ? point.x : point.x - size.width
            let y = point.y + size.height <= stage.maxY ? point.y : max(stage.minY, point.y - size.height)
            menu = (CGRect(x: x, y: y, width: size.width, height: size.height), windows[index].id)
        } else {
            windows[index].marks.append((local, label ?? (count > 1 ? "×\(count)" : "●")))
            if windows[index].marks.count > 60 { windows[index].marks.removeFirst() }
        }
        dirty = true
    }

    // MARK: Drawing

    private static func draw(_ text: String, at point: CGPoint, size: CGFloat, color: NSColor, mono: Bool = false) {
        let font = mono ? NSFont.monospacedSystemFont(ofSize: size, weight: .regular) : NSFont.systemFont(ofSize: size)
        (text as NSString).draw(at: point, withAttributes: [.font: font, .foregroundColor: color])
    }

    /// One window, in a context whose origin is the window's top-left corner.
    private func draw(_ window: MockWindow, in rect: CGRect) {
        if let demo {
            // The front window as the key one, the others as behind it.
            let front = windows.first { $0.frame != nil }?.id == window.id
            if let picture = demo.picture(window.id, active: front, size: rect.size) {
                NSImage(cgImage: picture, size: rect.size).draw(in: rect, from: .zero, operation: .copy, fraction: 1,
                                                                respectFlipped: true, hints: nil)
            }
            return
        }
        let dark = window.color.brightnessComponent < 0.5
        let ink: NSColor = dark ? .white : .black
        window.color.setFill()
        rect.fill()
        // Title bar with the three buttons.
        (dark ? NSColor(white: 0.2, alpha: 1) : NSColor(white: 0.9, alpha: 1)).setFill()
        CGRect(x: 0, y: 0, width: rect.width, height: 30).fill()
        if shareCover, window.id == windows.first(where: { $0.frame != nil })?.id {
            // What macOS 27 shows instead of the buttons.
            NSColor(white: dark ? 0.32 : 0.78, alpha: 1).setFill()
            NSBezierPath(roundedRect: CGRect(x: 12, y: 4, width: 52, height: 20), xRadius: 10, yRadius: 10).fill()
            Self.draw("▣", at: CGPoint(x: 31, y: 5), size: 13, color: ink.withAlphaComponent(0.6))
        } else {
            for (offset, color) in [NSColor.systemRed, .systemYellow, .systemGreen].enumerated() {
                color.setFill()
                NSBezierPath(ovalIn: CGRect(x: 12 + Double(offset) * 20, y: 9, width: 12, height: 12)).fill()
            }
        }
        Self.draw("\(window.title)", at: CGPoint(x: 80, y: 7), size: 13, color: ink)
        Self.draw("\(Int(rect.width))×\(Int(rect.height))", at: CGPoint(x: rect.width - 86, y: 8), size: 12, color: ink.withAlphaComponent(0.6), mono: true)
        // Rows that scroll, numbered, with a ruler across to judge sharpness.
        let context = NSGraphicsContext.current?.cgContext
        context?.saveGState()
        context?.clip(to: CGRect(x: 0, y: 30, width: rect.width, height: rect.height - 30))
        let rowHeight = 22.0 * window.magnification
        let first = Int((-window.scroll.y / rowHeight).rounded(.down))
        var row = max(first, 0)
        while true {
            let y = 36 + Double(row) * rowHeight + window.scroll.y
            if y > rect.height { break }
            if y > 8 {
                Self.draw(String(format: "%03d  The quick brown fox · 敏捷的棕色狐狸 · ilI1| O0o", row + 1),
                          at: CGPoint(x: 14 + window.scroll.x, y: y), size: 13 * window.magnification,
                          color: ink.withAlphaComponent(0.85), mono: window.app == "Terminal")
            }
            row += 1
        }
        context?.restoreGState()
        // What was typed, at the bottom, where a prompt would be.
        if !window.typed.isEmpty || window.app == "Terminal" {
            let lines = window.typed.split(separator: "\n", omittingEmptySubsequences: false)
            let last = lines.suffix(3).joined(separator: "\n")
            (dark ? NSColor(white: 0.0, alpha: 0.85) : NSColor(white: 1, alpha: 0.9)).setFill()
            CGRect(x: 0, y: rect.height - 64, width: rect.width, height: 64).fill()
            Self.draw("> " + last + "▏", at: CGPoint(x: 12, y: rect.height - 58), size: 13, color: ink, mono: true)
        }
        // Where it was touched.
        for mark in window.marks {
            NSColor.systemPink.setFill()
            NSBezierPath(ovalIn: CGRect(x: mark.point.x - 5, y: mark.point.y - 5, width: 10, height: 10)).fill()
            Self.draw(mark.label, at: CGPoint(x: mark.point.x + 8, y: mark.point.y - 8), size: 11, color: .systemPink)
        }
        // One-pixel frame, to see that no edge is cut off.
        NSColor.systemBlue.setStroke()
        let border = NSBezierPath(rect: rect.insetBy(dx: 0.25, dy: 0.25))
        border.lineWidth = 0.5
        border.stroke()
    }

    private static func bitmap(size: CGSize, draw: (CGRect) -> Void) -> NSBitmapImageRep? {
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: max(Int(size.width), 1), pixelsHigh: max(Int(size.height), 1),
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context.cgContext, flipped: true)
        // Top-left origin, y down, like the stage.
        context.cgContext.translateBy(x: 0, y: CGFloat(rep.pixelsHigh))
        context.cgContext.scaleBy(x: 1, y: -1)
        draw(CGRect(origin: .zero, size: size))
        NSGraphicsContext.restoreGraphicsState()
        return rep
    }

    /// A made-up desktop: a screen of 1194 by 834 points, and the stage,
    /// once there is one, past its bottom right corner as a real host puts it.
    private var desktopWatched = false
    private func sendDesktop() {
        guard desktopWatched else { return }
        let own = CGRect(x: 0, y: 0, width: 1194, height: 834)
        let box = stage.map { own.union(CGRect(x: own.maxX, y: own.maxY, width: $0.width, height: $0.maxY)) } ?? own
        send(.desktop(HostDesktop(box: StageRect(box), own: StageRect(own))))
    }

    /// A made-up icon for a window's app: its colour, its first letter; with
    /// --demo, the app's icon on this Mac.
    private func icon(of window: MockWindow, side: Double) -> Data? {
        if let demo { return demo.icon(pid: window.pid, side: Int(side)) }
        return Self.png(size: CGSize(width: side, height: side)) { rect in
            let unit = side / 64
            window.color.setFill()
            NSBezierPath(roundedRect: rect.insetBy(dx: 4 * unit, dy: 4 * unit), xRadius: 14 * unit, yRadius: 14 * unit).fill()
            Self.draw(String(window.app.prefix(1)), at: CGPoint(x: 22 * unit, y: 14 * unit), size: 30 * unit,
                 color: window.color.brightnessComponent > 0.5 ? .black : .white)
        }
    }

    /// The apps this made-up Mac could open: those its windows belong to
    /// and some that are not running. Music starts without a window and
    /// Weather does not start; the others open one.
    private static let launchable = ["Calculator", "Calendar", "Finder", "Mail", "Maps", "Music", "Notes", "Photos", "Preview",
                                     "Safari", "System Settings", "Terminal", "TextEdit", "Weather", "Xcode"]

    private static func path(of name: String) -> String {
        name == "Finder" ? "/System/Library/CoreServices/Finder.app"
            : name == "Xcode" ? "/Applications/Xcode.app" : "/System/Applications/\(name).app"
    }

    private static func colour(of name: String) -> NSColor {
        let hue = Double(name.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) % 360 }) / 360
        return NSColor(hue: hue, saturation: 0.45, brightness: 0.85, alpha: 1)
    }

    /// The icon of an app in that list: of its window when it has one, else
    /// made up the same way; with --demo, the icon that app has on this Mac.
    private func launchIcon(_ name: String, path: String, side: Double) -> Data? {
        if demo != nil, FileManager.default.fileExists(atPath: path) {
            return Self.png(size: CGSize(width: side, height: side)) { NSWorkspace.shared.icon(forFile: path).draw(in: $0) }
        }
        if let window = windows.first(where: { $0.app == name }) { return icon(of: window, side: side) }
        let window = MockWindow(id: 0, pid: 0, app: name, title: name, minSize: .zero, maxSize: .zero, color: Self.colour(of: name))
        return icon(of: window, side: side)
    }

    private static func png(size: CGSize, draw: (CGRect) -> Void) -> Data? {
        bitmap(size: size, draw: draw)?.representation(using: .png, properties: [:])
    }

    /// Sends the layout and a picture of the stage around the windows.
    private func render(force: Bool) {
        guard let connection, stage != nil, force || dirty, connection.pendingBytes < 400_000 else { return }
        dirty = false
        var layout: [StageWindow] = []
        if let menu {
            layout.append(StageWindow(id: 900, pid: 0, layer: 101, frame: StageRect(menu.frame), title: "", app: ""))
        }
        if let dialog {
            layout.append(StageWindow(id: 901, pid: windows.first?.pid ?? 0, layer: 0, frame: StageRect(dialog), title: "Dialog", app: ""))
        }
        var covered = false
        // Where the close button is drawn: the demo windows are real windows
        // with a toolbar, whose buttons sit lower than a plain title bar's.
        let closeButton = demo == nil ? StageRect(x: 12, y: 9, width: 12, height: 12)
                                      : StageRect(x: 20, y: 21, width: 14, height: 14)
        for window in windows {
            guard let frame = window.frame else { continue }
            if shareCover, !covered {
                covered = true
                layout.append(StageWindow(id: 950, pid: window.pid, layer: 0,
                                          frame: StageRect(x: frame.minX + 12, y: frame.minY + 4, width: 66, height: 20),
                                          title: "Window", app: window.app))
            }
            layout.append(StageWindow(id: window.id, pid: window.pid, layer: 0, frame: StageRect(frame), title: window.title,
                                      app: window.app, pulled: true, closeButton: closeButton))
        }
        TitleBarControls.mark(&layout)
        seq &+= 1
        send(.geometry(Geometry(frameSeq: seq, windows: layout, minimized: [])))
        guard let box = layout.map(\.frame.cgRect).reduce(nil as CGRect?, { $0?.union($1) ?? $1 }) else { return }
        // Even pixels, as a real encoder's colour planes need.
        let x = Int((box.minX * scale).rounded(.down)) & ~1, y = Int((box.minY * scale).rounded(.down)) & ~1
        let width = (Int((box.maxX * scale).rounded(.up)) - x + 1) & ~1, height = (Int((box.maxY * scale).rounded(.up)) - y + 1) & ~1
        guard width >= 16, height >= 16, let buffer = picture(x: x, y: y, width: width, height: height, layout: layout) else { return }
        if encoder == nil || encoderSize != (width, height) {
            encoder?.finish()
            encoder = Encoder(width: width, height: height, fps: 60, bitrate: 20_000_000)
            encoderSize = (width, height)
            wantKeyframe = true
        }
        let number = seq
        let keyframe = wantKeyframe
        wantKeyframe = false
        let captured = UInt64(uptime() * 1e9)
        encoder?.encode(buffer, forceKeyframe: keyframe) { [weak self] outcome in
            self?.queue.async {
                guard let self, case .picture(let output) = outcome, let connection = self.connection else { return }
                if let format = output.format { connection.send(.videoFormat, format.encoded()) }
                let header = VideoFrameHeader(seq: number, keyframe: output.keyframe, captureTime: captured,
                                              encodeTime: UInt64(uptime() * 1e9), originX: UInt16(x), originY: UInt16(y))
                connection.send(.video, header.encoded(with: output.picture))
            }
        }
    }

    /// The part of the stage at these pixels, drawn afresh.
    private func picture(x: Int, y: Int, width: Int, height: Int, layout: [StageWindow]) -> CVPixelBuffer? {
        var created: CVPixelBuffer?
        let attributes: [CFString: Any] = [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
                                           kCVPixelBufferCGBitmapContextCompatibilityKey: true]
        CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, attributes as CFDictionary, &created)
        guard let buffer = created else { return nil }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let context = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: 1, y: -1)
        // A desktop behind the windows, loud enough to notice if it shows.
        NSColor(srgbRed: 0.45, green: 0.1, blue: 0.5, alpha: 1).setFill()
        CGRect(x: 0, y: 0, width: width, height: height).fill()
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: -Double(x) / scale, y: -Double(y) / scale)
        // Back to front.
        for info in layout.reversed() {
            let frame = info.frame.cgRect
            context.saveGState()
            context.translateBy(x: frame.minX, y: frame.minY)
            let local = CGRect(origin: .zero, size: frame.size)
            if info.id == 900 {
                NSColor(white: 0.97, alpha: 1).setFill()
                NSBezierPath(roundedRect: local, xRadius: 8, yRadius: 8).fill()
                for row in 0..<9 {
                    Self.draw("Context item \(row + 1)", at: CGPoint(x: 14, y: 6 + Double(row) * 24 + 4), size: 13, color: .black)
                }
            } else if info.id == 901 {
                NSColor(white: 0.95, alpha: 1).setFill()
                NSBezierPath(roundedRect: local, xRadius: 12, yRadius: 12).fill()
                Self.draw("A dialog the app opened by itself", at: CGPoint(x: 20, y: 24), size: 14, color: .black)
                Self.draw("Tap it to close it.", at: CGPoint(x: 20, y: 52), size: 13, color: .darkGray)
            } else if let window = windows.first(where: { $0.id == info.id }) {
                if demo != nil {
                    // Rounded, as the client cuts it, so what is behind a
                    // corner shows there as on a real Mac.
                    NSBezierPath(roundedRect: local, xRadius: 16, yRadius: 16).addClip()
                }
                draw(window, in: local)
                if demo == nil {
                    Self.draw(String(format: "%.1f s", Date().timeIntervalSince(started)), at: CGPoint(x: frame.width - 150, y: 8),
                              size: 12, color: (window.color.brightnessComponent < 0.5 ? NSColor.white : .black).withAlphaComponent(0.6), mono: true)
                }
            }
            context.restoreGState()
        }
        NSGraphicsContext.restoreGraphicsState()
        return buffer
    }
}

let arguments = CommandLine.arguments
func option(_ name: String) -> String? {
    arguments.firstIndex(of: name).flatMap { arguments.count > $0 + 1 ? arguments[$0 + 1] : nil }
}
let port = option("--port").flatMap(UInt16.init) ?? Ferry.defaultPort
let sound = MockSound(tone: option("--sound").flatMap(Double.init), device: option("--microphone"),
                      schedule: option("--recording").map(MockSound.spans) ?? [],
                      app: option("--recording-app") ?? "语音备忘录",
                      report: option("--mic-report").map { URL(fileURLWithPath: $0) })
if let directory = option("--demo-pictures") {
    do {
        try DemoWindows(dark: option("--appearance") == "dark").export(to: URL(fileURLWithPath: directory))
        exit(0)
    } catch {
        print("mock: could not write the demo pictures: \(error)")
        exit(1)
    }
}
let demo = arguments.contains("--demo") ? DemoWindows(dark: option("--appearance") == "dark") : nil
do {
    let host = try MockHost(port: port, name: option("--name") ?? (demo == nil ? "Ferry Mock" : "Mac mini"),
                            advertise: arguments.contains("--advertise"), sound: sound, demo: demo)
    // --refuse <text>: answer every hello with this notice and hang up; --hang-up: hang up without one.
    host.refusal = option("--refuse") ?? (arguments.contains("--hang-up") ? "" : nil)
    host.shareCover = arguments.contains("--share-cover")
    // --pair-delay <seconds>: how long the mock's user takes to allow pairing.
    host.pairDelay = option("--pair-delay").flatMap(Double.init) ?? 1
    host.handOvers = (option("--hand-over") ?? "").split(separator: ",").compactMap { item in
        let parts = item.split(separator: ":").map(String.init)
        guard parts.count >= 4, let after = Double(parts[0]), let id = UInt32(parts[1]),
              let edge = ScreenEdge(rawValue: parts[2]), let along = Double(parts[3]) else { return nil }
        return (after, id, edge, along, parts.count > 4 ? parts[4] : nil)
    }
    host.start()
    sound.start()
    print("mock: pairing on port \(port + 1); connect a client to this Mac's address")
    RunLoop.main.run()
} catch {
    print("mock: could not start: \(error)")
    exit(1)
}
