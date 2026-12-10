import AppKit
import Combine
import CoreImage
import FerryClientKit
import FerryKit
import ScreenCaptureKit
import SwiftUI

/// Command line switches, mostly for driving the app from scripts.
struct Options {
    var host: String?
    /// Pull the first window whose app name or title contains this text.
    var pull: String?
    /// Directory to write pictures and state into on request (SIGUSR1).
    var dumpDirectory: URL?
    /// File with scripted steps to run once connected.
    var script: URL?
    var quitAfter: Double?
    /// Ask for the remote sound whatever the setting, receive and measure it,
    /// but play none of it: tests must not make noise on this Mac.
    var mute = false
    /// Play the remote sound at this level, 0 to 1, instead of the full one.
    var volume: Float?
    /// Pair with the host at launch when there is no key for it, as a click
    /// on the host in the list would. Without it, launching never makes the
    /// host ask its user.
    var pair = false
    /// A file with a made-up state of Tailscale and of the hosts found, for
    /// looking at the window list in states this Mac is not in. See
    /// `HostDirectory.Fixture`.
    var networkFixture: String?
    /// A quiet sine of this pitch takes the place of the microphone, and the
    /// system is never asked for it. Everything else is as usual.
    var micTone: Double?
    /// The host's session port, when it is not the usual one (a mock host);
    /// pairing is on the next port.
    var port: UInt16?
    /// Appear without taking the keyboard from whoever is working on this
    /// Mac. For tests run while someone is.
    var quiet = false
    /// Behave as if the system had refused the microphone, without asking
    /// it. For looking at what Ferry then says.
    var micDenied = false
    /// After this many seconds, write the dump `picker` and a picture of the
    /// window list into the `--dump` directory, and quit. For looking at
    /// the list before any host is chosen.
    var pickerShot: Double?
    /// Steps run on the window list at launch, before any host is chosen,
    /// with buttons that only log what they would do. See `PickerTest`.
    var pickerScript: String?

    init(arguments: [String]) {
        var index = 1
        func value() -> String? {
            index += 1
            return index < arguments.count ? arguments[index] : nil
        }
        while index < arguments.count {
            switch arguments[index] {
            case "--host": host = value()
            case "--pull": pull = value()
            case "--dump": dumpDirectory = value().map { URL(fileURLWithPath: $0) }
            case "--script": script = value().map { URL(fileURLWithPath: $0) }
            case "--quit-after": quitAfter = value().flatMap(Double.init)
            case "--mute": mute = true
            case "--volume": volume = value().flatMap(Float.init)
            case "--pair": pair = true
            case "--network-fixture": networkFixture = value()
            case "--mic-tone": micTone = value().flatMap(Double.init)
            case "--port": port = value().flatMap(UInt16.init)
            case "--quiet": quiet = true
            case "--mic-denied": micDenied = true
            case "--picker-shot": pickerShot = value().flatMap(Double.init)
            case "--picker-script": pickerScript = value()
            default: break
            }
            index += 1
        }
    }
}

final class ClientApp: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuItemValidation {
    private let options = Options(arguments: CommandLine.arguments)
    let picker = PickerModel()
    private var pickerWindow: NSWindow?
    private var session: RemoteSession?
    /// Hosts on the network, and the keys for the paired ones.
    private let directory = HostDirectory()
    private var pairing: PairingClient?
    private var manager: MirrorManager?
    /// The screen the host's stage was made for.
    private var stageScreen: NSScreen?
    private var refreshTimer: Timer?
    private var reconnectTimer: Timer?
    /// Counts calls of `connect`, so that an answer for an earlier one is dropped.
    private var connectAttempt = 0
    private var signalSource: DispatchSourceSignal?
    private var automation: Automation?
    private var didAutoPull = false
    /// The windows this client fetched, by their ID on the other Mac.
    private var pulled: Set<UInt32> = []
    /// One Dock icon per remote app that has a window here.
    private let dockTiles = DockTiles()
    /// Whether the connected host sends app icons in the Dock's size.
    private var hostSendsAppIcons = false
    /// Whether the connected host lists the apps it could open, and opens them.
    private var hostListsApps = false
    /// The apps whose icons have been asked of the host.
    private var launchIconsAsked: Set<String> = []
    /// The window of the app being opened, once the host has named it.
    private var openingWindow: UInt32?
    private lazy var audio = AudioPlayer(muted: options.mute, volume: options.volume)
    private lazy var microphone: MicrophoneSender = {
        // `defaults write com.whyeung.ferry microphoneVoiceProcessing -bool false`
        // turns echo cancellation off, should it do more harm than good.
        let processing = UserDefaults.standard.object(forKey: "microphoneVoiceProcessing") as? Bool ?? true
        let sender = MicrophoneSender(tone: options.micTone, voiceProcessing: processing,
                                      deniedForTest: options.micDenied)
        sender.remoteSound = audio
        sender.onStatus = { [weak self] _ in self?.showMicrophone() }
        return sender
    }()
    /// What the connected host says about its virtual microphone; nil while
    /// not connected, or connected to a host that does not say.
    private var hostMicrophone: MicrophoneState?
    /// The Settings window (⌘, and the gear in the window list).
    let settings = SettingsModel()
    private lazy var settingsWindow = SettingsWindowController(model: settings)
    /// Rereads whether Ferry Host has its permissions while the list shows.
    private var sharingTimer: Timer?
    /// What went wrong the last time sharing was switched.
    private var sharingFailure: String?
    /// Automatic updates; only release builds have a feed.
    private let updates = Updates()
    private lazy var updateItem = updates.menuItem()
    private var statusWatch: AnyCancellable?
    private var titleWatch: AnyCancellable?
    private var updateTest: ClientUpdateTest?
    private var pickerTest: PickerTest?
    /// When the window list last asked the host for pictures of its windows.
    private var previewsAsked = Date.distantPast

    /// Where the host is. Kept for the next launch, unless this launch was
    /// given a host on the command line.
    private lazy var address: String = options.host ?? UserDefaults.standard.string(forKey: "host") ?? "" {
        didSet { if options.host == nil { UserDefaults.standard.set(address, forKey: "host") } }
    }

    /// Whether the remote apps' sound plays here. On until turned off.
    private var playSound: Bool {
        get { UserDefaults.standard.object(forKey: "playSound") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "playSound") }
    }

    /// Whether apps on the other Mac may hear this Mac's microphone. On until
    /// turned off.
    private var shareMicrophone: Bool {
        get { UserDefaults.standard.object(forKey: "shareMicrophone") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "shareMicrophone") }
    }

    private var port: UInt16 { options.port ?? Ferry.defaultPort }

    func applicationDidFinishLaunching(_ notification: Notification) {
        buildMenu()
        // `--update-test <dir>`: the updater alone; see `ClientUpdateTest`.
        if let i = CommandLine.arguments.firstIndex(of: "--update-test"), CommandLine.arguments.count > i + 1 {
            updateTest = ClientUpdateTest(updates: updates, menuItem: updateItem,
                                          directory: URL(fileURLWithPath: CommandLine.arguments[i + 1]))
            return
        }
        // After an update, the Ferry Host that runs is still the one from before.
        Sharing.restartIfOutdated()
        picker.address = address
        picker.onPull = { [weak self] window in self?.pull(window) }
        picker.onOpenApp = { [weak self] app in self?.open(app) }
        picker.onRelease = { [weak self] window in self?.release(windowID: window.id) }
        picker.onConnect = { [weak self] address in
            guard let self else { return }
            self.address = address.trimmingCharacters(in: .whitespaces)
            self.connect(pairIfNeeded: true)
        }
        picker.onChoose = { [weak self] host in
            guard let self else { return }
            self.directory.remember(address: host.address, id: host.id)
            self.address = host.address
            self.picker.address = host.address
            self.connect(pairIfNeeded: true)
        }
        picker.onDisconnect = { [weak self] in self?.disconnect() }
        picker.onPair = { [weak self] address in
            guard let self else { return }
            self.address = address.trimmingCharacters(in: .whitespaces)
            self.pair()
        }
        picker.onCancelPairing = { [weak self] in
            self?.stopPairing()
            self?.picker.status = .failed(L("已取消配对。", "Pairing was canceled."))
        }
        picker.onOpenTailscale = { [weak self] in
            guard let self else { return }
            let installed = self.directory.tailscale?.state != .notInstalled && self.directory.tailscaleHasApp
            NSWorkspace.shared.open(installed ? Tailscale.app : Tailscale.downloadPage)
        }
        picker.onCheckTailscale = { [weak self] in self?.directory.refreshTailscale(force: true) }
        picker.onOpenMicrophoneSettings = {
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!)
        }
        picker.onOpenLocalNetworkSettings = { NSWorkspace.shared.open(HostSearch.localNetworkSettingsURL) }
        picker.onSearchAgain = { [weak self] in
            Log.info("app: looking for hosts again")
            self?.directory.startBrowsing()
        }
        picker.onOpenLink = { NSWorkspace.shared.open($0) }
        picker.onShare = { [weak self] on in self?.setSharing(on) }
        picker.onOpenHostSetup = { Sharing.showHostSetup() }
        if let file = options.pickerScript {
            // Before anything can reach the network.
            pickerTest = PickerTest(file: file, model: picker, app: self)
        }
        dockTiles.onActivate = { [weak self] pid in self?.manager?.activate(app: pid) }
        dockTiles.onWindow = { [weak self] id in self?.manager?.activate(window: id) }
        dockTiles.onSendBack = { [weak self] pid in
            self?.manager?.fetched(of: pid).forEach { self?.release(windowID: $0) }
        }
        dockTiles.onNeedIcon = { [weak self] pid in
            guard let self, self.hostSendsAppIcons else { return }
            self.session?.send(.requestAppIcon(pid: pid, side: DockTiles.iconSide))
        }
        directory.onChange = { [weak self] in self?.refreshHosts() }
        if let file = options.networkFixture {
            directory.fixture = HostDirectory.Fixture(file: file)
            if directory.fixture == nil { Log.error("app: cannot read the network fixture \(file)") }
        }
        directory.startBrowsing()
        directory.refreshTailscale()
        refreshHosts()
        showPicker()
        if address.isEmpty || pickerTest != nil {
            picker.status = .choosing
        } else {
            connect(pairIfNeeded: options.pair)
        }
        installDumpSignal()
        pickerTest?.start()
        if let seconds = options.pickerShot, let directory = options.dumpDirectory {
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
                guard let self, let window = self.pickerWindow else { return }
                self.dump(name: "picker")
                WindowShot.write(window, to: directory.appendingPathComponent("picker-window.png")) { _ in
                    DispatchQueue.main.async { self.quit() }
                }
            }
        }
        if let seconds = options.quitAfter {
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in self?.quit() }
        }
        if !options.quiet { NSApp.activate() }
    }

    /// A click on the Dock icon always brings up the window list: it is where
    /// windows are fetched and sent back, and the one place that is easy to
    /// find while a remote app's menus fill the menu bar.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showPicker()
        return true
    }

    /// For tests. A sheet left open would keep the app from quitting.
    func quit() {
        for window in NSApp.windows {
            if let sheet = window.attachedSheet { window.endSheet(sheet) }
        }
        NSApp.terminate(nil)
    }

    func applicationWillTerminate(_ notification: Notification) {
        // The host is asking its user for as long as this connection is open.
        pairing?.cancel()
        session?.disconnect()
        dockTiles.shutDown()
        Log.flush()
    }

    // MARK: Connection

    /// `pairIfNeeded`: the user asked for this host, so pairing may start
    /// when there is no key for it. Automatic attempts never ask the host's user.
    /// Failed attempts in a row since the last connection or the user's own
    /// try; the wait before the next try grows with them.
    private var failuresInARow = 0
    /// This attempt is one the app makes by itself after a failure: the
    /// screen keeps saying why the last one failed instead of flipping to
    /// "Connecting…" and back every few seconds.
    private var retrying = false

    private func connect(pairIfNeeded: Bool = false, retry: Bool = false) {
        reconnectTimer?.invalidate()
        stopPairing()
        session?.disconnect()
        manager?.closeAll()
        manager = nil
        retrying = retry
        if !retry {
            failuresInARow = 0
            picker.notice = nil
            picker.status = .connecting
        }
        setHostMicrophone(nil)
        connectAttempt += 1
        let attempt = connectAttempt, target = address
        // A host reached under a name not used before is first asked who it
        // is, so that its pairing key is found and it is not paired again.
        directory.resolve(target, force: pairIfNeeded, pairingPort: port + 1) { [weak self] in
            guard let self, self.connectAttempt == attempt, self.address == target else { return }
            self.open(pairIfNeeded: pairIfNeeded)
        }
    }

    /// The user leaves the connected Mac: its windows go back, and the list
    /// of Macs comes up. Not connected again by itself, now or at the next
    /// launch, until a Mac is chosen.
    func disconnect() {
        Log.info("app: disconnecting from \(address)")
        reconnectTimer?.invalidate()
        refreshTimer?.invalidate()
        stopPairing()
        connectAttempt += 1
        let ended = session
        session = nil
        ended?.disconnect()
        crossings.stop()
        manager?.closeAll()
        manager = nil
        pulled.removeAll()
        showControlling(false)
        dockTiles.show([], icons: picker.icons)
        setHostMicrophone(nil)
        failuresInARow = 0
        retrying = false
        picker.notice = nil
        picker.windows = []
        picker.previews = [:]
        picker.hostName = ""
        address = ""
        picker.address = ""
        picker.status = .choosing
        refreshHosts()
        showPicker()
    }

    private func open(pairIfNeeded: Bool) {
        guard let key = directory.key(for: address) else {
            session = nil
            if pairIfNeeded { return pair() }
            picker.status = .failed(L("这台 Mac 尚未与 \(address) 配对。点击“配对”即可开始。", "This Mac is not paired with \(address) yet. Click Pair to start."))
            return
        }

        let hello = Hello(version: Ferry.protocolVersion, clientName: DeviceIdentity.localName, handOver: true,
                          displays: UniversalControl.displayUUIDs())
        let session = RemoteSession(host: address, port: port)
        self.session = session
        microphone.attach(session)

        session.onState = { [weak self, weak session] state in
            guard let self, let session, self.session === session else { return }
            switch state {
            case .connecting:
                if !self.retrying { self.picker.status = .connecting }
            case .ready(let welcome):
                self.failuresInARow = 0
                self.retrying = false
                self.hostSendsAppIcons = welcome.appIcons == true
                // Another Mac has other apps, at other places.
                if self.picker.hostName != welcome.hostName || welcome.apps != true {
                    self.picker.apps = []
                    self.picker.appIcons = [:]
                    self.launchIconsAsked = []
                }
                self.hostListsApps = welcome.apps == true
                self.picker.opening = nil
                self.openingWindow = nil
                self.picker.hostName = welcome.hostName
                self.picker.status = .ready
                // The host learns from the pointer's crossings which side of
                // it this Mac is on.
                if welcome.handOver == true {
                    self.crossings.onCrossing = { [weak session] crossing in
                        session?.sendCrossing(crossing.kind, edge: crossing.edge, time: crossing.time)
                    }
                    self.crossings.start()
                } else {
                    self.crossings.stop()
                }
                self.warnIfRelayed(session)
                // For the footer's note on reaching this host from elsewhere.
                self.directory.refreshTailscale()
                self.refreshHosts()
                session.send(.audio(enabled: self.playSound || self.options.mute))
                session.send(.listWindows)
                if self.hostListsApps { session.send(.listApps) }
                self.picker.previews = [:]
                self.askForPreviews(force: true)
                self.startRefreshing()
                if let script = self.options.script {
                    self.automation = Automation(script: script, app: self)
                    self.automation?.start()
                }
            case .failed(let reason):
                let wasFailing = self.retrying
                self.crossings.stop()
                self.picker.failureCanPair = !(session.problem == .turnedAway && session.refusal != nil)
                if self.picker.status != .failed(reason) { self.picker.status = .failed(reason) }
                // Said once, as the reason, not again in the footer.
                if self.picker.notice == reason { self.picker.notice = nil }
                self.setHostMicrophone(nil)
                self.refreshTimer?.invalidate()
                self.manager?.closeAll()
                self.manager = nil
                self.showControlling(false)
                // The list comes forward once, when the connection is lost,
                // not again at every failed retry.
                if !wasFailing { self.showPicker() }
                self.failuresInARow += 1
                // The way there may be over Tailscale; see what it says now.
                self.directory.refreshTailscale()
                // Another device took this Mac's place at the host. Coming
                // back by itself would take the Mac away from it again, and
                // the two would trade places every few seconds.
                if session.problem == .endedByHost, session.farewell == .replaced {
                    Log.info("app: another device has the host; waiting to be asked back")
                    self.picker.status = .replaced
                    return
                }
                // Keep trying: the host may simply not be up yet. If the same
                // Mac is seen under another address, this Mac has moved to
                // another network, or back: try it there.
                // 3 seconds after the first failure, then longer, up to 30.
                let wait = min(30, 3 * pow(2, Double(min(self.failuresInARow, 5) - 1)))
                self.reconnectTimer = Timer.scheduledTimer(withTimeInterval: wait, repeats: false) { [weak self] _ in
                    guard let self else { return }
                    if let other = self.directory.alternative(to: self.address) {
                        Log.info("app: \(self.address) does not answer; the same Mac is at \(other)")
                        self.address = other
                        self.picker.address = other
                    }
                    self.connect(retry: true)
                }
            }
        }
        session.onStage = { [weak self, weak session] stage in
            guard let self, let session, self.session === session else { return }
            self.manager?.closeAll()
            self.manager = nil
            self.showControlling(false)
            guard let stage else {
                self.pulled.removeAll()
                return
            }
            let screen = self.stageScreen ?? NSScreen.main ?? NSScreen.screens[0]
            self.manager = MirrorManager(session: session, stage: stage, screen: screen)
            self.manager?.pointerIsScripted = self.options.script != nil
            self.manager?.comeForward = self.handedOver
            self.handedOver = []
            // The last window has gone back or was closed: offer the list again.
            self.manager?.onEmpty = { [weak self] in self?.showPicker() }
            self.manager?.onSendBack = { [weak self] id in self?.release(windowID: id) }
            self.manager?.onList = { [weak self] in self?.showPicker() }
            self.manager?.onApps = { [weak self] apps in
                guard let self else { return }
                self.dockTiles.show(apps, icons: self.picker.icons)
                self.showControlling(!apps.isEmpty)
            }
        }
        session.onWindowList = { [weak self] windows, icons in
            guard let self else { return }
            self.picker.windows = windows
            self.picker.previews = self.picker.previews.filter { preview in windows.contains { $0.id == preview.key } }
            for icon in icons {
                if let image = NSImage(data: icon.png) { self.picker.icons[icon.pid] = image }
            }
            if let wanted = self.options.pull, !self.didAutoPull {
                let needle = wanted.lowercased()
                if let match = windows.first(where: { $0.app.lowercased().contains(needle) || $0.title.lowercased().contains(needle) }) {
                    self.didAutoPull = true
                    self.pull(match)
                }
            }
        }
        session.onPreview = { [weak self, weak session] preview in
            guard let self, let session, self.session === session, let image = NSImage(data: preview.jpeg) else { return }
            self.picker.previews[preview.windowID] = image
        }
        session.onAppIcon = { [weak self] icon in self?.dockTiles.setIcon(icon.png, for: icon.pid) }
        session.onAppList = { [weak self, weak session] apps in
            guard let self, let session, self.session === session else { return }
            self.picker.apps = apps
            // Icons once per app: they are as large as all the rest together.
            let missing = apps.map(\.path).filter { self.launchIconsAsked.insert($0).inserted }
            if !missing.isEmpty { session.send(.requestLaunchIcons(paths: missing, side: 96)) }
        }
        session.onLaunchIcon = { [weak self, weak session] icon in
            guard let self, let session, self.session === session, let image = NSImage(data: icon.png) else { return }
            self.picker.appIcons[icon.path] = image
        }
        session.onAppOpened = { [weak self, weak session] opened in
            guard let self, let session, self.session === session, self.picker.opening == opened.path else { return }
            let name = self.picker.apps.first { $0.path == opened.path }?.name ?? ""
            if let id = opened.windowID {
                // The app's row stays busy until the window is here.
                self.openingWindow = id
                self.pull(id: id, label: name)
            } else {
                self.picker.opening = nil
                self.picker.notice = opened.failure.map { LaunchCopy.failed(name, reason: $0) } ?? LaunchCopy.noWindow(name)
            }
        }
        session.onPulled = { [weak self] id, ok, message in
            guard let self else { return }
            self.picker.pulling = nil
            if id == self.openingWindow {
                self.openingWindow = nil
                self.picker.opening = nil
            }
            if ok {
                self.pulled.insert(id)
                self.picker.notice = nil
                self.pickerWindow?.orderOut(nil)
            } else {
                self.picker.notice = message ?? L("无法将该窗口移到这台 Mac。", "Could not bring the window to this Mac.")
            }
            session.send(.listWindows)
        }
        session.onHandOver = { [weak self, weak session] over in
            guard let self, let session, self.session === session else { return }
            self.receive(over)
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
        session.onNotice = { [weak self] text in self?.picker.notice = text }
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

    /// Over Tailscale the picture may travel through one of its relays,
    /// which is slow. Said once the connection has had time to find the
    /// direct way.
    private func warnIfRelayed(_ session: RemoteSession) {
        let target = address
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self, weak session] in
            guard let self, let session, self.session === session else { return }
            self.directory.relayed(target) { [weak self, weak session] relayed in
                guard let self, let session, self.session === session, let relayed else { return }
                Log.info("net: \(target) is reached over Tailscale, \(relayed ? "through a relay" : "directly")")
                guard relayed else { return }
                self.picker.notice = L("当前通过 Tailscale 中继连接，画面较模糊且存在延迟。当两侧网络条件允许时，Tailscale 会自动切换为直连。", "Connected through a Tailscale relay, so the image is softer and lags. Tailscale switches to a direct connection automatically when both networks allow it.")
            }
        }
    }

    private func startRefreshing() {
        refreshTimer?.invalidate()
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            guard let self, self.pickerWindow?.isVisible == true else { return }
            self.session?.send(.listWindows)
            self.askForPreviews(force: false)
        }
    }

    /// The window list shows pictures of the windows; they are asked for
    /// when the list comes up and every few seconds while it is on screen.
    private func askForPreviews(force: Bool) {
        guard picker.status == .ready, force || Date().timeIntervalSince(previewsAsked) > 6 else { return }
        previewsAsked = Date()
        session?.send(.requestPreviews(maxSide: 560))
    }

    // MARK: Pairing

    private func refreshHosts() {
        picker.hosts = directory.found
        picker.pairedIDs = directory.pairedIDs
        picker.searching = directory.searching
        picker.localNetworkDenied = directory.localNetworkDenied
        picker.tailscale = directory.tailscale
        picker.tailscaleHosts = directory.reachable
        picker.checkingTailscale = directory.checkingTailscale
        picker.tailscaleHasApp = directory.tailscaleHasApp
        picker.reachableFromAnywhere = directory.reachableFromAnywhere(address)
    }

    /// Pairs with the host at `address`, then connects with the new key.
    private func pair() {
        let target = address
        guard !target.isEmpty else {
            picker.status = .failed(L("请先输入另一台 Mac 的主机名（例如 Mac-mini.local）或 IP 地址。", "Enter the other Mac's hostname (for example, Mac-mini.local) or IP address first."))
            return
        }
        reconnectTimer?.invalidate()
        session?.disconnect()
        session = nil
        stopPairing()
        Log.info("pairing: asking \(target)")
        let client = PairingClient(host: target, port: port + 1, identity: directory.identity, store: directory.store)
        pairing = client
        picker.notice = nil
        picker.status = .pairing(.contacting(target))
        var hostName = target
        client.onCode = { [weak self, weak client] code, name in
            guard let self, self.pairing === client else { return }
            hostName = name
            Log.info("pairing: showing \(code) for \(name)")
            self.picker.status = .pairing(.confirming(code: code, host: name))
        }
        client.onFinished = { [weak self, weak client] result in
            guard let self, self.pairing === client else { return }
            self.pairing = nil
            switch result {
            case .success(let device):
                Log.info("pairing: paired with \(device.name) (\(device.id))")
                self.directory.remember(address: target, id: device.id)
                self.refreshHosts()
                self.picker.status = .connecting
                // The host restarts its listener to take the new key.
                self.reconnectTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: false) { [weak self] _ in
                    self?.connect()
                }
            case .failure(let error):
                Log.info("pairing: \(error)")
                self.picker.status = .failed(PairingClient.explain(error, host: hostName))
            }
        }
        client.start()
    }

    private func stopPairing() {
        pairing?.cancel()
        pairing = nil
    }

    func pull(_ window: WindowInfo, focus: Bool = true) {
        pull(id: window.id, label: "\(window.app) — \(window.title)", focus: focus)
    }

    /// Opens an app on the other Mac. Its answer names the window to fetch
    /// (`onAppOpened`).
    private func open(_ app: LaunchableApp) {
        // One at a time: the row that was clicked shows it is busy.
        guard picker.opening == nil, let session else { return }
        Log.info("app: opening \(app.path) on the host")
        picker.opening = app.path
        picker.notice = nil
        session.send(.openApp(path: app.path))
        // An answer that never comes must not leave the list waiting.
        DispatchQueue.main.asyncAfter(deadline: .now() + 30) { [weak self, weak session] in
            guard let self, self.session === session, self.picker.opening == app.path, self.openingWindow == nil else { return }
            self.picker.opening = nil
            self.picker.notice = LaunchCopy.noWindow(app.name)
        }
    }

    private func pull(id: UInt32, label: String, focus: Bool = true) {
        // Already here: just bring it forward.
        if focus, let mirrored = manager?.window(id: id) {
            if mirrored.isMiniaturized { mirrored.deminiaturize(nil) }
            mirrored.makeKeyAndOrderFront(nil)
            pickerWindow?.orderOut(nil)
            if id == openingWindow {
                openingWindow = nil
                picker.opening = nil
            }
            return
        }
        Log.info("app: pulling \(id) \(label)")
        picker.pulling = id
        // Remote windows appear on the screen the list is on. Once a stage
        // exists it stays on the screen it was made for.
        if manager == nil {
            stageScreen = pickerWindow?.screen ?? NSScreen.main ?? NSScreen.screens[0]
        }
        guard let screen = stageScreen else { return }
        session?.send(.pull(windowID: id, focus: focus, screen: Self.screenInfo(screen)))
    }

    private static func screenInfo(_ screen: NSScreen) -> ScreenInfo {
        let visible = screen.visibleFrame
        return ScreenInfo(visibleWidth: visible.width, visibleHeight: visible.height, scale: screen.backingScaleFactor,
                          refreshRate: Double(screen.maximumFramesPerSecond))
    }

    /// Where the pointer leaves and arrives, for the host.
    let crossings = CrossingWatcher()

    /// Handed over, not yet on screen here: they come in front of every app.
    private var handedOver: Set<UInt32> = []

    /// The user pushed a window against the other Mac's edge that faces this
    /// one: it comes in at this Mac's matching edge, where the pointer held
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
        Log.info("app: \(over.windowID) handed over at the \(over.edge.rawValue) edge, to \(frame)")
        if let manager { manager.comeForward.insert(over.windowID) } else { handedOver.insert(over.windowID) }
        picker.pulling = over.windowID
        session?.send(.pull(windowID: over.windowID, focus: true, screen: Self.screenInfo(screen), frame: StageRect(frame)))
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

    // MARK: Windows and menus

    /// The Dock icon: the ferry from the side, like Ferry Host's, and the
    /// ferry coming bow first while another Mac's windows are here (the
    /// owner, 2026-11-25).
    private lazy var controllingIcon: NSImage? = Bundle.main.url(forResource: "FerryControlling", withExtension: "png")
        .flatMap { NSImage(contentsOf: $0) }
    private var showsControlling = false

    private func showControlling(_ on: Bool) {
        guard on != showsControlling else { return }
        showsControlling = on
        NSApp.applicationIconImage = on ? controllingIcon : nil
    }

    @objc func showPicker() {
        if pickerWindow == nil {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 600),
                                  styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                                  backing: .buffered, defer: false)
            window.title = "Ferry"
            window.titlebarAppearsTransparent = true
            window.isReleasedWhenClosed = false
            let hosting = NSHostingView(rootView: PickerView(model: picker))
            // The list's title, its count and its buttons go into the row of
            // the window's three buttons.
            hosting.sceneBridgingOptions = [.toolbars]
            window.contentView = hosting
            window.toolbarStyle = .unified
            // The name is drawn by the list as a menu to switch Macs; the
            // window keeps it for Mission Control and the Window menu.
            window.titleVisibility = .hidden
            window.center()
            // A test's window always has the size it is made with.
            if !options.quiet { window.setFrameAutosaveName("FerryPicker") }
            pickerWindow = window
            // That row has buttons only while connected; the other screens
            // have nothing there, not even the title (PickerView).
            statusWatch = picker.$status.removeDuplicates().receive(on: DispatchQueue.main).sink { status in
                Log.info("list: \(status)")
            }
            titleWatch = picker.$hostName.combineLatest(picker.$status, picker.$windows)
                .receive(on: DispatchQueue.main)
                .sink { [weak window] name, status, windows in
                    guard let window else { return }
                    let connected = status == .ready && !name.isEmpty
                    window.title = connected ? name : "Ferry"
                    window.subtitle = connected ? PickerView.windowCount(windows.count) : ""
                }
        }
        refreshSettings()
        session?.send(.listWindows)
        // An app installed or removed there since the list was last up.
        if hostListsApps { session?.send(.listApps) }
        askForPreviews(force: true)
        if options.quiet {
            pickerWindow?.orderFrontRegardless()
        } else {
            pickerWindow?.makeKeyAndOrderFront(nil)
        }
    }

    @objc private func sendBack() {
        guard let key = NSApp.keyWindow as? MirrorWindow, let window = manager?.fetchedWindow(for: key) else { return }
        release(windowID: window.remoteID)
    }

    @objc private func sendBackFromDock(_ sender: NSMenuItem) {
        release(windowID: UInt32(sender.tag))
    }

    private func setPlaySound(_ on: Bool) {
        playSound = on
        session?.send(.audio(enabled: playSound || options.mute))
        refreshSettings()
    }

    /// What the menu item does; also for tests.
    func setShareMicrophone(_ on: Bool) {
        shareMicrophone = on
        Log.info("app: microphone for the other Mac's apps \(on ? "on" : "off")")
        microphoneChanged()
    }

    // MARK: Microphone

    private func setHostMicrophone(_ state: MicrophoneState?) {
        guard state != hostMicrophone else { return }
        hostMicrophone = state
        microphoneChanged()
    }

    /// The host's state, the setting or the system's answer changed: the
    /// microphone opens or closes, and the menu and the list say so.
    private func microphoneChanged() {
        microphone.update(host: hostMicrophone, enabled: shareMicrophone)
        showMicrophone()
    }

    private func showMicrophone() {
        let apps = hostMicrophone?.recording ?? []
        let note: PickerModel.MicrophoneNote?
        switch microphone.status {
        case .sending: note = .inUse(apps)
        case .denied: note = .denied(apps)
        case .failed(let text): note = .failed(text)
        case .closed, .asking: note = nil
        }
        if case .denied = note, picker.microphone != note {
            // Someone over there is talking into a microphone that stays
            // silent: say why, without taking the keyboard from their window.
            if pickerWindow == nil { showPicker() } else { pickerWindow?.orderFront(nil) }
        }
        picker.microphone = note
        refreshMicrophoneSettings()
    }

    /// The microphone's switch in Settings and what it is doing now.
    private func refreshMicrophoneSettings() {
        let apps = (hostMicrophone?.recording ?? []).map { L("“\($0)”", "“\($0)”") }.joined(separator: L("、", ", "))
        let noDevice = hostMicrophone.map { $0.device == nil } ?? false
        var status: String?
        if noDevice {
            status = L("另一台 Mac 上未安装虚拟麦克风，该 Mac 上的 App 无法接收声音。", "The other Mac doesn’t have a virtual microphone, so its apps can’t receive audio.")
        } else if shareMicrophone {
            switch microphone.status {
            case .sending: status = L("\(apps) 正在使用麦克风", "Microphone in use by \(apps)")
            case .denied: status = L("Ferry 没有使用此 Mac 麦克风的权限。", "Ferry doesn’t have permission to use this Mac’s microphone.")
            case .asking: status = L("正在请求麦克风权限…", "Requesting microphone access…")
            case .failed(let text): status = text
            case .closed: status = nil
            }
        }
        settings.shareMicrophone = shareMicrophone
        settings.microphoneStatus = status
        settings.microphoneNeedsHelp = noDevice
        refreshSettings()
    }

    /// The switches in Settings as they are now.
    private func refreshSettings() {
        settings.closeSendsBack = MirrorManager.closeSendsBack
        settings.dockTiles = DockTiles.enabled
        settings.playSound = playSound
        settings.hasUpdates = updateItem.action != nil
    }

    /// What a switch in Settings does; also for tests.
    func setSetting(_ which: SettingsModel.Switch, _ on: Bool) {
        switch which {
        case .closeSendsBack: MirrorManager.closeSendsBack = on
        case .dockTiles:
            DockTiles.enabled = on
            dockTiles.show(manager?.apps ?? [], icons: picker.icons)
        case .sound: setPlaySound(on)
        case .microphone: setShareMicrophone(on)
        case .sharing: setSharing(on)
        case .handOver:
            Sharing.handOverEnabled = on
            settings.handOver = Sharing.handOverEnabled
        }
        refreshSettings()
    }

    /// Settings: one window, brought forward.
    @objc func showSettings() {
        refreshSharing()
        refreshMicrophoneSettings()
        settingsWindow.show()
    }

    /// For tests.
    var settingsWindowShown: NSWindow? { settingsWindow.shownWindow }

    /// For tests: a picture of the Settings window, to --dump as name.png.
    func shootSettings(named name: String) {
        guard let directory = options.dumpDirectory, let window = settingsWindowShown else {
            return Log.error("shot: no Settings window")
        }
        WindowShot.write(window, to: directory.appendingPathComponent("\(name).png"))
    }

    /// What the other Mac needs before its apps can hear this one.
    @objc func showMicrophoneHelp() {
        showPicker()
        guard let window = pickerWindow else { return }
        let alert = NSAlert()
        alert.messageText = L("让对方 Mac 上的 App 用这台 Mac 的麦克风", "Let apps on the other Mac use this Mac's microphone")
        alert.informativeText = L("对方 Mac 上要有一个虚拟麦克风：Ferry 把这台 Mac 的麦克风送进去，那边的 App 从它录音。\n\n在对方 Mac 上安装免费的 BlackHole（2 声道版），再在那台 Mac 的「系统设置 → 声音 → 输入」里选它，或者在那台 Mac 菜单栏的 Ferry Host 菜单里选「将 BlackHole 2ch 设为默认输入」。", "The other Mac needs a virtual microphone: Ferry plays this Mac's microphone into it, and the apps there record from it.\n\nInstall the free BlackHole (2ch) on the other Mac, then choose it in System Settings → Sound → Input on that Mac, or make it the default input from Ferry Host's menu.")
        alert.addButton(withTitle: L("打开 BlackHole 网站", "Open BlackHole Website"))
        alert.addButton(withTitle: L("好", "OK"))
        // A sheet, not a modal alert: pictures keep arriving on the main queue.
        alert.beginSheetModal(for: window) { response in
            if response == .alertFirstButtonReturn {
                NSWorkspace.shared.open(URL(string: "https://existential.audio/blackhole/")!)
            }
        }
    }

    /// Puts a window back on the other Mac, where it stays open.
    private func release(windowID: UInt32) {
        Log.info("app: sending \(windowID) back")
        pulled.remove(windowID)
        session?.send(.release(windowID: windowID))
        session?.send(.listWindows)
    }

    private func setSharing(_ on: Bool) {
        sharingFailure = nil
        Sharing.set(on) { [weak self] failure in
            self?.sharingFailure = failure
            self?.refreshSharing()
        }
        refreshSharing()
    }

    /// The menu item, the gear and the row in the list of Macs, as macOS
    /// says now. Also when Ferry comes to the front: Ferry Host's own switch
    /// or System Settings may have changed it.
    private func refreshSharing() {
        let on = Sharing.isOn
        picker.canShare = Sharing.isAvailable
        picker.sharing = on
        let ready = on ? Sharing.hostReady : nil
        if picker.sharingReady != ready { picker.sharingReady = ready }
        settings.canShare = Sharing.isAvailable
        settings.sharing = on
        if let failure = sharingFailure {
            settings.sharingStatus = failure
        } else if Sharing.needsApproval {
            settings.sharingStatus = L("需要在“系统设置”的“登录项”中允许。", "Requires approval in Login Items in System Settings.")
        } else if on {
            settings.sharingStatus = ready == true ? L("已就绪", "Ready")
                : L("Ferry Host 缺少所需权限，其他 Mac 暂时无法使用此 Mac 的窗口。", "Ferry Host is missing required permissions. Other Macs can’t use this Mac’s windows yet.")
        } else {
            settings.sharingStatus = nil
        }
        settings.sharingReady = on && ready == true && sharingFailure == nil
        settings.handOver = Sharing.handOverEnabled
        refreshSettings()
        // While sharing is on and its permissions are missing, the list
        // follows Ferry Host's setup as the permissions are allowed.
        if on && ready != true {
            if sharingTimer == nil {
                sharingTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
                    guard let self, self.pickerWindow?.isVisible == true || self.settingsWindowShown != nil else { return }
                    self.refreshSharing()
                }
            }
        } else {
            sharingTimer?.invalidate()
            sharingTimer = nil
        }
    }

    @objc private func openHostSetup() {
        Sharing.showHostSetup()
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        refreshSharing()
    }

    @objc func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(sendBack) { return NSApp.keyWindow is MirrorWindow }
        return true
    }

    /// The Dock icon is reachable whatever has the keyboard: the window list,
    /// and one entry per window that is here, to send it back.
    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let menu = NSMenu()
        menu.addItem(withTitle: L("对方 Mac 的窗口…", "Window List…"), action: #selector(showPicker), keyEquivalent: "").target = self
        let here = pulled.compactMap { manager?.window(id: $0)?.info }
            .sorted { ($0.app, $0.title) < ($1.app, $1.title) }
        if !here.isEmpty { menu.addItem(.separator()) }
        for window in here {
            let name = window.title.isEmpty ? window.app : "\(window.app) — \(window.title)"
            let item = menu.addItem(withTitle: L("送回：\(name)", "Send Back: \(name)"), action: #selector(sendBackFromDock(_:)), keyEquivalent: "")
            item.target = self
            item.tag = Int(window.id)
        }
        return menu
    }

    private func buildMenu() {
        let main = NSMenu()

        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: L("关于 Ferry", "About Ferry"), action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(updateItem)
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: L("设置…", "Settings…"), action: #selector(showSettings), keyEquivalent: ",").target = self
        appMenu.addItem(.separator())
        // These two live in the app menu because it is the one menu that stays
        // when a remote app's menus take over the menu bar.
        let list = appMenu.addItem(withTitle: L("对方 Mac 的窗口…", "Window List…"), action: #selector(showPicker), keyEquivalent: "")
        list.target = self
        let back = appMenu.addItem(withTitle: L("把当前窗口送回对方 Mac", "Send This Window Back"), action: #selector(sendBack), keyEquivalent: "")
        back.target = self
        settings.onSwitch = { [weak self] which, on in self?.setSetting(which, on) }
        settings.onMicrophoneHelp = { [weak self] in self?.showMicrophoneHelp() }
        settings.onHostSettings = { [weak self] in self?.openHostSetup() }
        settings.onCheckForUpdates = { [weak self] in self?.updates.checkNow() }
        picker.onOpenSettings = { [weak self] in self?.showSettings() }
        refreshSharing()
        refreshMicrophoneSettings()
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: L("隐藏 Ferry", "Hide Ferry"), action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(withTitle: L("退出 Ferry", "Quit Ferry"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        main.addItem(appItem)

        let editItem = NSMenuItem()
        let editMenu = NSMenu(title: L("编辑", "Edit"))
        editMenu.addItem(withTitle: L("剪切", "Cut"), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: L("拷贝", "Copy"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: L("粘贴", "Paste"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: L("全选", "Select All"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = editMenu
        main.addItem(editItem)

        let windowItem = NSMenuItem()
        let windowMenu = NSMenu(title: L("窗口", "Window"))
        windowMenu.addItem(withTitle: L("最小化", "Minimize"), action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowItem.submenu = windowMenu
        main.addItem(windowItem)
        NSApp.windowsMenu = windowMenu

        NSApp.mainMenu = main
    }

    // MARK: Inspection (for tests and debugging)

    /// `kill -USR1 <pid>` writes the current stage picture and window state
    /// into the `--dump` directory.
    private func installDumpSignal() {
        guard options.dumpDirectory != nil else { return }
        signal(SIGUSR1, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGUSR1, queue: .main)
        source.setEventHandler { [weak self] in self?.dump(name: "dump") }
        source.resume()
        signalSource = source
    }

    func dump(name: String) {
        guard let directory = options.dumpDirectory else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var state: [String: Any] = [
            "status": "\(picker.status)",
            "windows": manager?.describe() ?? [],
            "shownSeq": manager?.shownSeq ?? 0,
            "cursor": manager?.cursorDescription ?? [:],
            "active": NSApp.isActive,
            "keyWindow": NSApp.keyWindow.map { $0 is MirrorWindow ? "mirror: \($0.title)" : "own: \($0.title)" } ?? "none",
            "menuBar": NSApp.mainMenu?.items.map { $0.submenu.flatMap { $0.title.isEmpty ? nil : $0.title } ?? $0.title } ?? [],
            "appMenu": NSApp.mainMenu?.items.first?.submenu?.items.map(\.title).filter { !$0.isEmpty } ?? [],
            "dockMenu": applicationDockMenu(NSApp)?.items.map(\.title) ?? [],
            "settings": settings.summary,
            "screens": NSScreen.screens.map { [$0.frame.minX, $0.frame.minY, $0.frame.width, $0.frame.height] },
            "settingsWindow": settingsWindowShown != nil,
            "pickerTitle": pickerWindow.map { [$0.title, $0.subtitle, $0.toolbar?.isVisible == true ? "toolbar" : "no toolbar"] } ?? [],
            "listStyle": picker.listStyle.rawValue,
            "apps": picker.apps.map(\.name),
            "appIcons": picker.appIcons.count,
            "opening": picker.opening ?? "",
            "notice": picker.notice ?? "",
            "dockTiles": dockTiles.summary,
            "handle": manager?.handle.state ?? [:],
            "minimized": manager?.minimizedDescription ?? [],
            "menus": manager?.menus.summary ?? [],
            "region": manager.map { [$0.region.minX, $0.region.minY, $0.region.width, $0.region.height] } ?? [],
            "catalog": picker.windows.map { ["id": $0.id, "app": $0.app, "title": $0.title, "onStage": $0.onStage] },
            "listOrder": picker.shownWindows.map(\.id),
            "audio": audio.summary,
            "microphone": microphoneDescription,
            "pickerWindow": pickerWindow?.windowNumber ?? 0,
            "nearby": "\(picker.nearby)",
            "guide": "\(picker.guide)",
            "previews": picker.previews.count,
            "hostCards": picker.hostCards.map(\.host.name),
            "showing": ["address": picker.showingAddress, "tailscale": picker.showingTailscale,
                        "help": picker.showingHelp, "away": picker.showingAway],
        ]
        if let buffer = manager?.latestBuffer {
            let url = directory.appendingPathComponent("\(name).png")
            let image = CIImage(cvPixelBuffer: buffer)
            if let space = CGColorSpace(name: CGColorSpace.sRGB) {
                do {
                    try CIContext().writePNGRepresentation(of: image, to: url, format: .RGBA8, colorSpace: space)
                    state["picture"] = url.path
                } catch {
                    Log.error("dump: could not write picture: \(error)")
                }
            }
        }
        for (id, image) in manager?.cursorImages ?? [:] {
            if let tiff = image.tiffRepresentation,
               let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                try? png.write(to: directory.appendingPathComponent("cursor-\(id).png"))
            }
        }
        if let data = try? JSONSerialization.data(withJSONObject: state, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: directory.appendingPathComponent("\(name).json"))
        }
        Log.info("dump: wrote \(name) to \(directory.path)")
    }

    /// For tests: what was sent, what the host said, and what the menu shows.
    private var microphoneDescription: [String: Any] {
        var result = microphone.summary
        result["setting"] = shareMicrophone
        result["hostDevice"] = hostMicrophone?.device ?? ""
        result["hostRecording"] = hostMicrophone?.recording ?? []
        result["hostSaid"] = hostMicrophone != nil
        result["menu"] = ["subtitle": settings.microphoneStatus ?? "", "on": settings.shareMicrophone,
                          "helpShown": settings.microphoneNeedsHelp]
        result["note"] = picker.microphone.map { "\($0)" } ?? ""
        return result
    }

    /// For tests: Ferry's window list as it looks now, into the `--dump`
    /// directory. Drawn by the app itself, so no screen recording is needed.
    func snapshotPicker(named name: String) {
        guard let directory = options.dumpDirectory, let view = pickerWindow?.contentView,
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? rep.representation(using: .png, properties: [:])?.write(to: directory.appendingPathComponent("\(name).png"))
    }

    /// For tests: pictures of the window list, with a sheet open on it, and
    /// of a popover open on it, a window of its own, as the screen shows them.
    func shootPicker(named name: String) {
        guard let directory = options.dumpDirectory, let window = pickerWindow else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        WindowShot.write(window, to: directory.appendingPathComponent("\(name).png"))
        if let popover = NSApp.windows.first(where: { $0.isVisible && String(describing: type(of: $0)).contains("Popover") }) {
            WindowShot.write(popover, to: directory.appendingPathComponent("\(name)-popover.png"))
        }
    }

    /// For tests: a picture of one of Ferry's own windows as the screen
    /// shows it, together with the bar outside it when the bar is that
    /// window's. An app may take pictures of its own windows without the
    /// Screen Recording permission.
    func windowShot(named name: String, matching text: String) {
        guard let directory = options.dumpDirectory, let manager, let window = manager.window(matching: text) else {
            return Log.error("shot: no window matches \(text)")
        }
        let number = CGWindowID(window.windowNumber)
        let scale = window.backingScaleFactor
        let bar = manager.handle.window === window ? manager.handle.shownFrame : nil
        let barNumber = CGWindowID(manager.handle.windowNumber)
        let screen = window.screen
        SCShareableContent.getCurrentProcessShareableContent { content, error in
            guard let target = content?.windows.first(where: { $0.windowID == number }) else {
                return Log.error("shot: the window is not on offer: \(String(describing: error))")
            }
            let config = SCStreamConfiguration()
            config.showsCursor = false
            var filter = SCContentFilter(desktopIndependentWindow: target)
            var size = window.frame.size
            // With the bar: the two windows as they lie on the screen, and
            // nothing else of it.
            if let bar, let screen, let barWindow = content?.windows.first(where: { $0.windowID == barNumber }),
               let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID,
               let display = content?.displays.first(where: { $0.displayID == id }) {
                let both = window.frame.union(bar)
                filter = SCContentFilter(display: display, including: [target, barWindow])
                config.sourceRect = CGRect(x: both.minX - screen.frame.minX, y: screen.frame.maxY - both.maxY,
                                           width: both.width, height: both.height)
                size = both.size
            } else {
                config.ignoreShadowsSingleWindow = true
            }
            config.width = Int(size.width * scale)
            config.height = Int(size.height * scale)
            SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) { image, error in
                guard let image else { return Log.error("shot: \(String(describing: error))") }
                let url = directory.appendingPathComponent("\(name).png")
                try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                if let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) {
                    try? png.write(to: url)
                    Log.info("shot: wrote \(url.path)")
                }
            }
        }
    }

    /// For tests and the README's animation (Scripts/readme-demo.sh): each of
    /// Ferry's windows on the screen now, the window list, the fetched
    /// windows and the bar, as a picture of its own with its transparent
    /// corners and without its shadow, into the `--dump` directory as
    /// <name>-list.png, <name>-<remote window id>.png and <name>-bar.png;
    /// the icons of the remote apps' Dock tiles as <name>-tile-<pid>.png; and
    /// in <name>-shots.json where each window is, in points from the top left
    /// corner of the main screen, front window first.
    func shootWindows(named name: String) {
        guard let directory = options.dumpDirectory else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        var windows: [[String: Any]] = []
        func shoot(_ window: NSWindow, as file: String, _ details: [String: Any]) {
            let url = directory.appendingPathComponent("\(name)-\(file).png")
            WindowShot.write(window, to: url, childWindows: false)
            let frame = window.frame
            windows.append(details.merging(["file": url.lastPathComponent,
                                            "frame": [frame.minX, top - frame.maxY, frame.width, frame.height]]) { $1 })
        }
        if let bar = manager?.handle.shownPanel {
            shoot(bar, as: "bar", ["role": "bar", "window": manager?.handle.window.map { Int($0.remoteID) } ?? 0])
        }
        for window in manager?.shownWindows ?? [] {
            shoot(window, as: "\(window.remoteID)", ["role": "window", "id": Int(window.remoteID),
                                                    "app": window.info.app, "title": window.info.title])
        }
        if let picker = pickerWindow, picker.isVisible {
            // Its three buttons, from its top left corner.
            let buttons = [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].compactMap {
                picker.standardWindowButton($0)
            }.map { button -> [Double] in
                let rect = button.convert(button.bounds, to: nil)
                return [rect.minX, picker.frame.height - rect.maxY, rect.width, rect.height]
            }
            shoot(picker, as: "list", ["role": "list", "buttons": buttons])
        }
        var tiles: [[String: Any]] = []
        for tile in dockTiles.summary {
            guard let pid = tile["pid"] as? Int32, let bundle = tile["bundle"] as? String else { continue }
            let file = "\(name)-tile-\(pid).png"
            let target = directory.appendingPathComponent(file)
            try? FileManager.default.removeItem(at: target)
            try? FileManager.default.copyItem(at: URL(fileURLWithPath: bundle).appendingPathComponent("Contents/Resources/icon.png"),
                                              to: target)
            tiles.append(["pid": pid, "name": tile["name"] ?? "", "icon": file])
        }
        let state: [String: Any] = ["windows": windows, "tiles": tiles]
        if let data = try? JSONSerialization.data(withJSONObject: state, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: directory.appendingPathComponent("\(name)-shots.json"))
        }
    }

    func stageOrigin(ofWindowMatching text: String) -> CGPoint? {
        let needle = text.lowercased()
        return manager?.layout.first {
            $0.layer == 0 && ($0.app.lowercased().contains(needle) || $0.title.lowercased().contains(needle))
        }.map { CGPoint(x: $0.frame.x, y: $0.frame.y) }
    }

    func chooseMenu(titles: [String]) -> Bool {
        manager?.menus.choose(titles: titles) ?? false
    }

    func takeOutOfDock(matching text: String) {
        manager?.anyWindow(matching: text)?.deminiaturize(nil)
    }

    func release(matching text: String) {
        if let window = fetchedWindow(matching: text) {
            release(windowID: window.remoteID)
        }
    }

    /// For tests: the fetched window that a name stands for.
    func fetchedWindow(matching text: String) -> MirrorWindow? {
        manager?.window(matching: text).flatMap { manager?.fetchedWindow(for: $0) }
    }

    func frontWindow(at point: CGPoint) -> MirrorWindow? { manager?.frontWindow(at: point) }

    /// For tests: what a click on the footer's note does.
    func showAwayExplanation() {
        showPicker()
        picker.showingAway = true
    }

    /// For tests: the bar's "send back" button, and the bar's window number.
    func pressHandleSendBack() { manager?.handle.performSendBack() }
    func pinHandle(matching text: String) { manager?.handlePinned = fetchedWindow(matching: text)?.remoteID }
    var handleWindowNumber: Int? { manager?.handle.windowNumber }

    func mirrorWindow(matching text: String) -> MirrorWindow? {
        manager?.window(matching: text)
    }

    /// For tests: what a click on the Dock icon of a remote app does.
    func clickTile(matching text: String) {
        let needle = text.lowercased()
        if let app = manager?.apps.first(where: { $0.name.lowercased().contains(needle) }) {
            dockTiles.click(pid: app.pid)
        } else {
            Log.error("automation: no remote app here matches \(text)")
        }
    }

    var currentSession: RemoteSession? { session }
    var catalog: [WindowInfo] { picker.windows }
}
