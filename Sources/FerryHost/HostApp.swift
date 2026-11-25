import AppKit
import FerryKit

final class HostApp: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem?
    private var setupShownForRefusal = Date.distantPast
    private var statusTimer: Timer?
    private var permissionLine = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private var sessionLine = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private var loginLine = NSMenuItem(title: L("登录时启动", "Open at Login"), action: nil, keyEquivalent: "")
    private var server: Server?
    private var debugStage: Stage?
    private var remoteLine = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private var remoteButton = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    /// The client's microphone reaches this Mac's apps through a loopback
    /// device; the menu says whether there is one and whether apps that
    /// record from the default input get it.
    private let microphone = VirtualMicrophone()
    private var microphoneFacts = VirtualMicrophone.Facts()
    private var microphoneLine = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private var microphoneButton = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    /// What Tailscale on this Mac says: the way here from another network.
    private var tailscale: TailscaleStatus?
    private var remoteAccess = RemoteAccess(nil, hasApp: true)
    private var tailscaleTimer: Timer?
    /// The pairing question, while it is on screen.
    fileprivate var pairingPrompt: PairingPrompt?
    fileprivate var pairingSignal: DispatchSourceSignal?
    private var terminationSignal: DispatchSourceSignal?
    /// The first-use checklist: permissions, starting at login, the other Mac.
    private var setup: SetupWindow?
    private var setupCommands: Timer?
    /// Ferry looks for updates for this Mac too, where nobody may open it.
    private var backgroundUpdates: BackgroundUpdates?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // `--pairing-prompt-test [picture.png]` shows the pairing question
        // with made-up values and does nothing else. For looking at it; with
        // a path, it writes a picture of the question there and quits.
        if let i = CommandLine.arguments.firstIndex(of: "--pairing-prompt-test") {
            let prompt = PairingPrompt(clientName: "MacBook Pro", code: "123456") { allow in
                Log.info("pairing-prompt-test: \(allow ? "allowed" : "refused")")
                NSApp.terminate(nil)
            }
            pairingPrompt = prompt
            prompt.show()
            if CommandLine.arguments.count > i + 1, CommandLine.arguments[i + 1].hasSuffix(".png") {
                let url = URL(fileURLWithPath: CommandLine.arguments[i + 1])
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                    prompt.shot(to: url) { _ in DispatchQueue.main.async { NSApp.terminate(nil) } }
                }
            }
            return
        }
        // `--setup-test <dir>` shows the setup window with made-up facts
        // (see `MadeUpSetup`) and does nothing else: no menu bar item, no
        // listener, nothing asked of the system.
        if let i = CommandLine.arguments.firstIndex(of: "--setup-test"), CommandLine.arguments.count > i + 1 {
            let system = MadeUpSetup(directory: URL(fileURLWithPath: CommandLine.arguments[i + 1]))
            let setup = SetupWindow(system: system, quiet: true)
            self.setup = setup
            setupCommands = system.watchCommands(window: setup) { [weak self] in self?.showSetup() }
            setup.launch()
            return
        }
        // `--tailscale-test` prints what the menu would say about reaching
        // this Mac from another network, and does nothing else.
        if CommandLine.arguments.contains("--tailscale-test") {
            let status = Tailscale.read()
            let access = RemoteAccess(status, hasApp: FileManager.default.fileExists(atPath: Tailscale.app.path))
            print("state: \(status.state.rawValue)")
            print("menu: \(access.title)")
            print("button: \(access.action?.title ?? "none")")
            exit(0)
        }
        // One Ferry Host from one place: macOS starts the login item when
        // Ferry registers it, also while one opened otherwise runs already.
        let me = ProcessInfo.processInfo.processIdentifier
        let here = Bundle.main.bundleURL.resolvingSymlinksInPath().standardizedFileURL
        if let id = Bundle.main.bundleIdentifier,
           let other = NSRunningApplication.runningApplications(withBundleIdentifier: id).first(where: {
               $0.processIdentifier != me && $0.bundleURL?.resolvingSymlinksInPath().standardizedFileURL == here
           }) {
            Log.info("another Ferry Host from here runs already (pid \(other.processIdentifier)); quitting")
            Log.flush()
            exit(0)
        }
        Log.info("displays: \(Stage.describeDisplays())")
        Log.info("permissions: screen recording \(Permissions.screenRecording), accessibility \(Permissions.accessibility)")
        let args = CommandLine.arguments
        // Before this run writes its status file, which tells an earlier
        // host's Mac from a new one.
        let setup = SetupWindow(system: RealSetup())
        self.setup = setup
        installStatusItem()
        installPairingSignal()
        installTerminationSignal()
        // Asks for nothing by itself: its buttons ask the system, so the
        // system's questions come while the user reads what they are for.
        if !args.contains("--stage-test") {
            setup.launch()
        }

        microphone.onChange = { [weak self] facts in
            guard let self else { return }
            self.microphoneFacts = facts
            self.showMicrophone()
            self.server?.microphoneChanged(facts.state)
            self.refreshStatus()
        }
        microphone.start()

        do {
            let server = try Server(microphone: microphone)
            server.onSessionChange = { [weak self] in self?.refreshStatus() }
            // Someone tries to connect while the permissions are missing:
            // say so here too, at most once a minute.
            NotificationCenter.default.addObserver(forName: Session.turnedAwayForPermissions, object: nil, queue: .main) { [weak self] _ in
                guard let self, Date().timeIntervalSince(self.setupShownForRefusal) > 60 else { return }
                self.setupShownForRefusal = Date()
                Log.info("setup: shown because a device was turned away for missing permissions")
                self.setup?.show()
            }
            server.onPairingRequest = { [weak self] request in self?.ask(request) }
            server.start()
            self.server = server
        } catch {
            Log.error("server: could not start: \(error)")
        }

        if let updates = BackgroundUpdates() {
            updates.isBusy = { [weak self] in self?.server?.hasSession ?? false }
            updates.start()
            backgroundUpdates = updates
        }

        refreshStatus()
        statusTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            self?.refreshStatus()
        }
        refreshTailscale()
        tailscaleTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            self?.refreshTailscale()
        }

        // `--login-item on|off` sets whether the host starts at login; the
        // deploy script uses it so a restarted Mac is ready without a visit.
        if let i = args.firstIndex(of: "--login-item"), args.count > i + 1 {
            let wanted = args[i + 1] == "on"
            if LoginItem.isOn != wanted { LoginItem.set(wanted) }
        }

        // `--stage-test W H` brings a stage up for a few seconds and logs what
        // the system made of it. For checking virtual display behaviour.
        if let i = args.firstIndex(of: "--stage-test"), args.count > i + 2,
           let w = Double(args[i + 1]), let h = Double(args[i + 2]) {
            let hz = args.firstIndex(of: "--hz").flatMap { args.count > $0 + 1 ? Double(args[$0 + 1]) : nil } ?? 60
            Stage.create(visibleSize: CGSize(width: w, height: h), scale: 2, refreshRate: hz) { stage in
                self.debugStage = stage
                Log.info("stage-test: \(w)x\(h) at \(hz) Hz \(stage == nil ? "failed" : "ok"); displays: \(Stage.describeDisplays())")
                DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                    Log.info("stage-test: \(w)x\(h) at \(hz) Hz, 3 s later: \(Stage.describeDisplays())")
                    guard let stage else { return }
                    // Still its own picture after everything has settled?
                    StageCheck.run(stage: stage) { captured in
                        Log.info("stage-test: second capture check \(captured ? "ok" : "FAILED")")
                        stage.destroy()
                        self.debugStage = nil
                    }
                }
            }
        }
    }

    /// `kill` and `pkill` (the deploy script's way of replacing the host)
    /// end it like Quit in its menu does: the client is told, and every
    /// window goes back to where it came from before the stage disappears
    /// from under it.
    private func installTerminationSignal() {
        signal(SIGTERM, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .global())
        // Not from a block of the main queue: `terminate` waits, inside,
        // for an answer that arrives on the main queue, and that queue runs
        // no second block while the first has not returned.
        source.setEventHandler {
            RunLoop.main.perform(inModes: [.common]) { NSApp.terminate(nil) }
            CFRunLoopWakeUp(CFRunLoopGetMain())
        }
        source.resume()
        terminationSignal = source
    }

    /// Quitting waits until the windows that are over have been put back:
    /// that takes a moment, and a stage that vanishes first leaves them
    /// wherever the system then drops them.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let server, server.hasSession else { return .terminateNow }
        var answered = false
        let finish = {
            guard !answered else { return }
            answered = true
            sender.reply(toApplicationShouldTerminate: true)
        }
        server.stop(completion: finish)
        // A window whose app does not answer must not keep the host alive.
        DispatchQueue.main.asyncAfter(deadline: .now() + 4, execute: finish)
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        server?.stop()
        Log.info("host quitting")
        Log.flush()
    }

    private func installStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = FerryGlyph.menuBar()
        let menu = NSMenu()
        menu.addItem(NSMenuItem(title: "Ferry Host", action: nil, keyEquivalent: ""))
        menu.addItem(sessionLine)
        permissionLine.target = self
        menu.addItem(permissionLine)
        menu.addItem(.separator())
        let paired = NSMenuItem(title: L("已配对的 Mac", "Paired Macs"), action: nil, keyEquivalent: "")
        paired.submenu = NSMenu()
        paired.submenu?.delegate = self
        menu.addItem(paired)
        menu.addItem(remoteLine)
        remoteButton.target = self
        remoteButton.action = #selector(remoteAction)
        menu.addItem(remoteButton)
        menu.addItem(microphoneLine)
        microphoneButton.target = self
        microphoneButton.action = #selector(makeMicrophoneDefault)
        menu.addItem(microphoneButton)
        menu.addItem(.separator())
        // Opening the menu asks Tailscale again.
        menu.delegate = self
        let settings = NSMenuItem(title: L("设置 Ferry Host…", "Set Up Ferry Host…"), action: #selector(showSetup), keyEquivalent: "")
        settings.target = self
        menu.addItem(settings)
        loginLine.target = self
        loginLine.action = #selector(toggleLoginItem)
        menu.addItem(loginLine)
        let quit = NSMenuItem(title: L("退出 Ferry Host", "Quit Ferry Host"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(quit)
        item.menu = menu
        statusItem = item
        showRemoteAccess()
        showMicrophone()
    }

    private func showMicrophone() {
        let menu = VirtualMicrophone.MenuText(microphoneFacts)
        microphoneLine.title = menu.line
        microphoneLine.toolTip = menu.help
        microphoneButton.title = menu.button ?? ""
        microphoneButton.isHidden = menu.button == nil
    }

    @objc private func makeMicrophoneDefault() {
        microphone.makeDefaultInput()
    }

    @objc private func toggleLoginItem() {
        LoginItem.set(!LoginItem.isOn)
        refreshStatus()
    }

    /// The setup window, from the menu: the permissions' state and the way
    /// to System Settings, starting at login, and what to do on the other Mac.
    @objc private func showSetup() {
        Log.info("setup: opened from the menu")
        setup?.show()
    }

    /// Reaching this Mac from another network goes over Tailscale; the menu
    /// says whether that is set up here and gives the address to use.
    private func refreshTailscale() {
        Tailscale.status { [weak self] status in
            guard let self else { return }
            self.tailscale = status
            RemoteAccess.tailscaleAddress = status.state == .running ? status.own?.address : nil
            let access = RemoteAccess(status, hasApp: FileManager.default.fileExists(atPath: Tailscale.app.path))
            if access != self.remoteAccess { Log.info("tailscale: \(status.state.rawValue)\(status.own.map { ", this Mac is \($0.address)" } ?? "")") }
            self.remoteAccess = access
            self.showRemoteAccess()
        }
    }

    private func showRemoteAccess() {
        remoteLine.title = remoteAccess.title
        remoteButton.title = remoteAccess.action?.title ?? ""
        remoteButton.isHidden = remoteAccess.action == nil
    }

    @objc private func remoteAction() {
        switch remoteAccess.action {
        case .copyAddress(let address):
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(address, forType: .string)
        case .openTailscale:
            NSWorkspace.shared.open(Tailscale.app)
        case .download:
            NSWorkspace.shared.open(Tailscale.downloadPage)
        case nil:
            break
        }
    }

    private func refreshStatus() {
        Permissions.refreshScreenRecording { [weak self] screen in
            guard let self else { return }
            let accessibility = Permissions.accessibility
            var missing: [String] = []
            if !screen { missing.append(L("屏幕录制", "Screen Recording")) }
            if !accessibility { missing.append(L("辅助功能", "Accessibility")) }
            self.permissionLine.title = missing.isEmpty
                ? L("权限：都已允许", "Permissions: all allowed")
                : L("缺少权限：", "Missing permissions: ") + missing.joined(separator: L("、", ", "))
            // What is missing is dealt with in the setup window.
            self.permissionLine.action = missing.isEmpty ? nil : #selector(self.showSetup)
            self.sessionLine.title = self.server?.statusText ?? L("没有在监听", "Not listening")
            self.loginLine.state = LoginItem.lastKnown ? .on : .off
            self.writeStatus(screen: screen, accessibility: accessibility)
        }
    }

    private var lastStatus = ""

    /// A small file other tools (the deploy script, tests) read to learn
    /// whether the host is up and permitted.
    private func writeStatus(screen: Bool, accessibility: Bool) {
        let status: [String: Any] = [
            "pid": ProcessInfo.processInfo.processIdentifier,
            // Ferry starts an older one again after an update (Sharing in Ferry).
            "version": AppBundle.version,
            "screenRecording": screen,
            "accessibility": accessibility,
            "port": server?.port ?? 0,
            "client": server?.clientName ?? "",
            "tailscale": tailscale?.state.rawValue ?? "",
            "tailscaleAddress": tailscale?.own?.address ?? "",
            "microphone": [
                "device": microphoneFacts.device?.name ?? "",
                "defaultInput": microphoneFacts.isDefaultInput,
                "recording": microphoneFacts.recording,
            ] as [String: Any],
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: status, options: [.sortedKeys]),
              let text = String(data: data, encoding: .utf8) else { return }
        if text != lastStatus {
            lastStatus = text
            Log.info("status: \(text)")
        }
        try? data.write(to: FerryPaths.support.appendingPathComponent("host-status.json"), options: .atomic)
    }
}

// MARK: - Pairing

extension HostApp {
    /// For tests, which have nobody at this Mac to press the button: started
    /// with `--pairing-signal`, the host takes SIGUSR2 as "allow" for the
    /// pairing question on screen. Never on otherwise.
    func installPairingSignal() {
        guard CommandLine.arguments.contains("--pairing-signal") else { return }
        signal(SIGUSR2, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGUSR2, queue: .main)
        source.setEventHandler { [weak self] in
            guard let prompt = self?.pairingPrompt else { return }
            Log.info("pairing: allowed by signal")
            prompt.choose(true)
        }
        source.resume()
        pairingSignal = source
    }
}

extension HostApp: NSMenuDelegate {
    func menuWillOpen(_ menu: NSMenu) {
        guard menu === statusItem?.menu else { return }
        refreshTailscale()
        // Ferry or System Settings may have switched it.
        LoginItem.refresh { [weak self] on in self?.loginLine.state = on ? .on : .off }
    }

    /// The paired Macs, read afresh each time the submenu opens.
    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu !== statusItem?.menu else { return }
        menu.removeAllItems()
        let devices = server?.pairedDevices ?? []
        if devices.isEmpty {
            menu.addItem(NSMenuItem(title: L("还没有配对的 Mac", "No Paired Macs Yet"), action: nil, keyEquivalent: ""))
        }
        for device in devices {
            let actions = NSMenu()
            let added = device.added.formatted(date: .abbreviated, time: .shortened)
            actions.addItem(NSMenuItem(title: L("配对于 \(added)", "Paired \(added)"), action: nil, keyEquivalent: ""))
            let remove = actions.addItem(withTitle: L("移除配对", "Remove Pairing"), action: #selector(unpair(_:)), keyEquivalent: "")
            remove.target = self
            remove.representedObject = device.id
            let item = menu.addItem(withTitle: device.name, action: nil, keyEquivalent: "")
            item.submenu = actions
        }
    }

    @objc private func unpair(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String,
              let device = server?.pairedDevices.first(where: { $0.id == id }) else { return }
        server?.unpair(device)
    }

    /// Asked in front of everything: the host has no window of its own, and
    /// only someone at this Mac can compare the numbers.
    private func ask(_ request: PairingRequest) {
        pairingPrompt?.close()
        Log.info("pairing: asking the user about \(request.clientName), number \(request.code)")
        let prompt = PairingPrompt(clientName: request.clientName, code: request.code) { [weak self] allow in
            self?.pairingPrompt = nil
            request.answer(allow)
        }
        // The client gives up after a while; the question goes with it.
        request.onCancel = { [weak self, weak prompt] in
            guard let self, let prompt, self.pairingPrompt === prompt else { return }
            Log.info("pairing: the other Mac gave up; the question is taken down")
            self.pairingPrompt = nil
            prompt.close()
        }
        pairingPrompt = prompt
        prompt.show()
    }
}
