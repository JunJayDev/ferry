import AVFoundation
import AppKit
import PaperboatKit

// A window with known contents that writes down every event it receives.
// Tests pull this window through Paperboat, drive it, and compare.
//
// Events go to ~/Library/Logs/Paperboat/probe-events.jsonl, one JSON object per
// line. The text typed into the editor goes to probe-text.txt next to it.

final class Swatches: NSView {
    static let colors: [NSColor] = [
        NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1), NSColor(srgbRed: 0, green: 1, blue: 0, alpha: 1),
        NSColor(srgbRed: 0, green: 0, blue: 1, alpha: 1), NSColor(srgbRed: 0, green: 1, blue: 1, alpha: 1),
        NSColor(srgbRed: 1, green: 0, blue: 1, alpha: 1), NSColor(srgbRed: 1, green: 1, blue: 0, alpha: 1),
        NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1), NSColor(srgbRed: 0.5, green: 0.5, blue: 0.5, alpha: 1),
        NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 1), NSColor(srgbRed: 0.2, green: 0.4, blue: 0.8, alpha: 1),
    ]

    /// The strip also moves the window when dragged, the way apps that draw
    /// their own title bar do it (Chromium and everything built on it): not
    /// as a part of the window the system may drag by itself, but by asking
    /// the system to start a drag once the mouse-down has arrived.
    override func mouseDown(with event: NSEvent) {
        window?.performDrag(with: event)
    }

    /// Files dropped on the strip are written down: their names, sizes, and
    /// where they were let go (top-left based, in the window).
    var onFiles: (([URL], CGPoint) -> Void)?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        registerForDraggedTypes([.fileURL])
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { .copy }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self],
                                                         options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        guard !urls.isEmpty, let content = window?.contentView else { return false }
        let location = sender.draggingLocation
        onFiles?(urls, CGPoint(x: location.x, y: content.bounds.height - location.y))
        return true
    }

    override func draw(_ dirtyRect: NSRect) {
        let width = bounds.width / CGFloat(Self.colors.count)
        for (index, color) in Self.colors.enumerated() {
            color.setFill()
            NSRect(x: CGFloat(index) * width, y: 0, width: width.rounded(.up), height: bounds.height).fill()
        }
    }
}

/// A picture that is different all over, every display refresh: much harder
/// to compress than a window usually is, though not noise, which no bit rate
/// can carry. For seeing what the link does under load.
final class BusyPicture: NSView {
    private var link: CADisplayLink?
    private var generator = SystemRandomNumberGenerator()

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        link?.invalidate()
        link = nil
        guard window != nil else { return }
        link = displayLink(target: self, selector: #selector(step))
        link?.add(to: .main, forMode: .common)
    }

    @objc private func step() { needsDisplay = true }

    override func draw(_ dirtyRect: NSRect) {
        let tile: CGFloat = 24
        var y: CGFloat = 0
        while y < bounds.height {
            var x: CGFloat = 0
            while x < bounds.width {
                let value = generator.next()
                NSColor(srgbRed: CGFloat(value & 0xFF) / 255, green: CGFloat((value >> 8) & 0xFF) / 255,
                        blue: CGFloat((value >> 16) & 0xFF) / 255, alpha: 1).setFill()
                NSRect(x: x, y: y, width: tile, height: tile).fill()
                x += tile
            }
            y += tile
        }
    }
}

/// A bar that moves every display refresh, with the time written on it: shows
/// how smooth and how late the picture is.
final class Ticker: NSView {
    private var link: CADisplayLink?
    private var frame0 = 0
    var running = false {
        didSet {
            if running, link == nil {
                link = displayLink(target: self, selector: #selector(step))
                link?.add(to: .main, forMode: .common)
            } else if !running {
                link?.invalidate()
                link = nil
            }
        }
    }

    @objc private func step() {
        frame0 += 1
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor(white: 0.12, alpha: 1).setFill()
        bounds.fill()
        let x = CGFloat(frame0 * 6 % max(Int(bounds.width - 40), 1))
        NSColor.systemOrange.setFill()
        NSRect(x: x, y: 4, width: 40, height: bounds.height - 8).fill()
        let text = String(format: "frame %d   %.3f s", frame0, uptime())
        text.draw(at: NSPoint(x: 10, y: (bounds.height - 16) / 2),
                  withAttributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .medium),
                                   .foregroundColor: NSColor.white])
    }
}

/// Scrolls a view the way a hand on a trackpad does: a few seconds one way,
/// a pause, back again. A window that is read is scrolled and then stands
/// still, over and over; this is that, with nobody at the trackpad.
final class AutoScroll: NSObject {
    private let scroll: NSScrollView
    private var link: CADisplayLink?
    private var started = uptime()
    /// Points per second while moving.
    private let speed: CGFloat = 1400
    private static let moving = 2.5, resting = 2.0

    init(_ scroll: NSScrollView) {
        self.scroll = scroll
        super.init()
        link = scroll.displayLink(target: self, selector: #selector(step))
        link?.add(to: .main, forMode: .common)
    }

    @objc private func step() {
        guard let document = scroll.documentView else { return }
        let period = Self.moving + Self.resting
        let elapsed = uptime() - started
        let phase = elapsed.truncatingRemainder(dividingBy: period)
        let down = Int(elapsed / period) % 2 == 0
        let travelled = CGFloat(min(phase, Self.moving)) * speed
        let range = max(0, document.frame.height - scroll.contentView.bounds.height)
        let y = min(range, down ? travelled : max(0, CGFloat(Self.moving) * speed - travelled))
        guard abs(scroll.contentView.bounds.origin.y - y) > 0.01 else { return }
        scroll.contentView.scroll(to: NSPoint(x: 0, y: y.rounded()))
        scroll.reflectScrolledClipView(scroll.contentView)
    }
}

final class Probe: NSObject, NSApplicationDelegate, NSTextViewDelegate {
    private var window: NSWindow!
    private var linesScroll: NSScrollView?
    private var autoScroll: AutoScroll?
    private let counterLabel = NSTextField(labelWithString: "clicks: 0")
    private let lastLabel = NSTextField(labelWithString: "no events yet")
    private let editor = NSTextView()
    private let ticker = Ticker()
    private var clicks = 0
    private var log: FileHandle?
    private let textURL = Log.directory.appendingPathComponent("probe-text.txt")
    private var tone: AVAudioEngine?
    private var recorder: AVAudioEngine?

    func applicationDidFinishLaunching(_ notification: Notification) {
        try? FileManager.default.createDirectory(at: Log.directory, withIntermediateDirectories: true)
        let logURL = Log.directory.appendingPathComponent("probe-events.jsonl")
        FileManager.default.createFile(atPath: logURL.path, contents: nil)
        log = try? FileHandle(forWritingTo: logURL)
        try? "".write(to: textURL, atomically: true, encoding: .utf8)

        var frame = NSRect(x: 80, y: 120, width: 760, height: 520)
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--frame"), args.count > i + 1 {
            let parts = args[i + 1].split(separator: ",").compactMap { Double($0) }
            if parts.count == 4 { frame = NSRect(x: parts[0], y: parts[1], width: parts[2], height: parts[3]) }
        }
        window = NSWindow(contentRect: frame, styleMask: [.titled, .closable, .miniaturizable, .resizable],
                          backing: .buffered, defer: false)
        window.title = "Paperboat Probe"
        window.contentView = buildContent()
        buildMenu()
        window.makeFirstResponder(editor)
        ticker.running = args.contains("--animate")
        // `--scroll`: the list of lines scrolls by itself, with pauses.
        if args.contains("--scroll"), let linesScroll { autoScroll = AutoScroll(linesScroll) }
        // `--quiet`: appear without taking the keyboard from whoever is
        // working on this Mac.
        if args.contains("--quiet") {
            window.orderFrontRegardless()
        } else {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate()
        }

        NSEvent.addLocalMonitorForEvents(matching: .any) { [weak self] event in
            self?.record(event)
            return event
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    /// A small but real menu bar: standard editing commands (which also give
    /// the editor its ⌘C/⌘V/⌘A shortcuts) and a Test menu whose items leave a
    /// trace in the event log.
    private func buildMenu() {
        let main = NSMenu()

        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Quit Paperboat Probe", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        main.addItem(appItem)

        let editItem = NSMenuItem()
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit
        main.addItem(editItem)

        let testItem = NSMenuItem()
        let test = NSMenu(title: "Test")
        test.addItem(withTitle: "Count Up", action: #selector(clicked), keyEquivalent: "i").target = self
        let checked = test.addItem(withTitle: "Checked Item", action: #selector(toggleCheck(_:)), keyEquivalent: "")
        checked.target = self
        checked.state = .on
        let disabled = test.addItem(withTitle: "Disabled Item", action: nil, keyEquivalent: "")
        disabled.isEnabled = false
        test.addItem(.separator())
        let moreItem = test.addItem(withTitle: "More", action: nil, keyEquivalent: "")
        let more = NSMenu(title: "More")
        more.addItem(withTitle: "Deep Item", action: #selector(deepItem), keyEquivalent: "D").target = self
        moreItem.submenu = more
        test.addItem(.separator())
        test.addItem(withTitle: "Open Sheet…", action: #selector(openSheet), keyEquivalent: "").target = self
        test.addItem(withTitle: "Open Panel…", action: #selector(openPanel), keyEquivalent: "").target = self
        test.addItem(withTitle: "Second Window", action: #selector(openSecondWindow), keyEquivalent: "").target = self
        test.addItem(withTitle: "Play Tone", action: #selector(playTone), keyEquivalent: "").target = self
        test.addItem(withTitle: "Record", action: #selector(recordInput), keyEquivalent: "").target = self
        test.addItem(withTitle: "Busy Picture", action: #selector(toggleBusyPicture), keyEquivalent: "").target = self
        testItem.submenu = test
        main.addItem(testItem)

        NSApp.mainMenu = main
    }

    @objc private func toggleCheck(_ sender: NSMenuItem) {
        sender.state = sender.state == .on ? .off : .on
        write(["type": "menuAction", "item": "Checked Item", "state": sender.state == .on, "t": uptime()])
    }

    /// The system's file dialog, attached to the window as a sheet or on its
    /// own: windows that the app does not draw itself and that resize freely.
    @objc private func openSheet() {
        let panel = NSOpenPanel()
        write(["type": "menuAction", "item": "Open Sheet…", "t": uptime()])
        panel.beginSheetModal(for: window) { [weak self] response in
            self?.write(["type": "panelClosed", "ok": response == .OK, "t": uptime()])
        }
    }

    private var secondWindow: NSWindow?

    /// A window the app opens by itself, with a title bar of its own: what
    /// a settings window is to a client.
    @objc private func openSecondWindow() {
        write(["type": "menuAction", "item": "Second Window", "t": uptime()])
        let second = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 360, height: 200),
                              styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
        second.title = "Probe Second"
        second.isReleasedWhenClosed = false
        if let frame = window?.frame {
            second.setFrameTopLeftPoint(NSPoint(x: frame.minX + 60, y: frame.maxY - 80))
        }
        second.orderFront(nil)
        secondWindow = second
    }

    @objc private func openPanel() {
        let panel = NSOpenPanel()
        write(["type": "menuAction", "item": "Open Panel…", "t": uptime()])
        panel.begin { [weak self] response in
            self?.write(["type": "panelClosed", "ok": response == .OK, "t": uptime()])
        }
    }

    /// A quiet 440 Hz sine for 6 seconds: a sound the audio tests can recognize
    /// on the other end by its level and pitch.
    @objc private func playTone() {
        let rate = 48000.0, frequency = 440.0, seconds = 6.0, amplitude = 0.05
        write(["type": "menuAction", "item": "Play Tone", "frequency": frequency, "seconds": seconds,
               "amplitude": amplitude, "t": uptime()])
        tone?.stop()
        tone = nil
        let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2)!
        let frames = AVAudioFrameCount(rate * seconds)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames),
              let channels = buffer.floatChannelData else { return }
        buffer.frameLength = frames
        for index in 0..<Int(frames) {
            let value = Float(amplitude * sin(2 * Double.pi * frequency * Double(index) / rate))
            channels[0][index] = value
            channels[1][index] = value
        }
        let engine = AVAudioEngine()
        let player = AVAudioPlayerNode()
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: format)
        do {
            try engine.start()
        } catch {
            write(["type": "toneFailed", "error": "\(error)", "t": uptime()])
            return
        }
        player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            DispatchQueue.main.async {
                // A newer tone may have replaced this one.
                guard let self, self.tone === engine else { return }
                engine.stop()
                self.tone = nil
                self.write(["type": "toneEnded", "t": uptime()])
            }
        }
        player.play()
        tone = engine
    }

    /// Records the default input for 5 seconds and writes down how loud it
    /// was and at what pitch: on the host, what the client's microphone
    /// sounds like to an app. The first time, macOS asks whether the probe
    /// may use the microphone.
    @objc private func recordInput() {
        let seconds = 5.0
        let device = AudioDevices.defaultInput.flatMap(AudioDevices.summary)?.name ?? "none"
        write(["type": "menuAction", "item": "Record", "seconds": seconds, "device": device, "t": uptime()])
        AVCaptureDevice.requestAccess(for: .audio) { granted in
            DispatchQueue.main.async { self.startRecording(seconds: seconds, device: device, granted: granted) }
        }
    }

    private func startRecording(seconds: Double, device: String, granted: Bool) {
        recorder?.stop()
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard granted, format.sampleRate > 0, format.channelCount > 0 else {
            write(["type": "recordFailed", "access": granted, "sampleRate": format.sampleRate, "t": uptime()])
            return
        }
        // The tap's thread only; read once the engine has stopped.
        var meter = AudioMeter()
        input.installTap(onBus: 0, bufferSize: 4800, format: format) { buffer, _ in
            guard let channels = buffer.floatChannelData else { return }
            let count = Int(format.channelCount), frames = Int(buffer.frameLength)
            let planes = format.isInterleaved
                ? [UnsafeBufferPointer(start: channels[0], count: frames * count)]
                : (0..<count).map { UnsafeBufferPointer(start: channels[$0], count: frames) }
            if let samples = PCM.s16(from: planes, channels: count) {
                meter.add(s16: samples, channels: count, sampleRate: format.sampleRate)
            }
        }
        do {
            try engine.start()
        } catch {
            write(["type": "recordFailed", "error": "\(error)", "t": uptime()])
            return
        }
        recorder = engine
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
            guard let self, self.recorder === engine else { return }
            input.removeTap(onBus: 0)
            engine.stop()
            self.recorder = nil
            // Level and pitch of the last second, as `AudioMeter` measures.
            self.write(["type": "recorded", "device": device, "seconds": meter.seconds, "rms": meter.rms,
                        "frequency": meter.frequency, "sampleRate": format.sampleRate,
                        "channels": Int(format.channelCount), "t": uptime()])
        }
    }

    private var busyPicture: BusyPicture?

    /// Covers the window's contents with the busy picture, or takes it away.
    @objc private func toggleBusyPicture() {
        if let busyPicture {
            busyPicture.removeFromSuperview()
            self.busyPicture = nil
        } else if let content = window.contentView {
            let picture = BusyPicture(frame: content.bounds.insetBy(dx: 12, dy: 40))
            picture.autoresizingMask = [.width, .height]
            content.addSubview(picture)
            busyPicture = picture
        }
        write(["type": "menuAction", "item": "Busy Picture", "on": busyPicture != nil, "t": uptime()])
    }

    @objc private func deepItem() {
        write(["type": "menuAction", "item": "Deep Item", "t": uptime()])
    }

    private func buildContent() -> NSView {
        let root = NSView()

        let swatches = Swatches()
        swatches.onFiles = { [weak self] urls, point in
            let sizes = urls.map { (try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? -1 }
            self?.write(["type": "filesDropped", "names": urls.map(\.lastPathComponent), "paths": urls.map(\.path),
                         "sizes": sizes, "x": point.x, "y": point.y, "t": uptime()])
            self?.lastLabel.stringValue = "filesDropped " + urls.map(\.lastPathComponent).joined(separator: ", ")
        }
        let button = NSButton(title: "Click me", target: self, action: #selector(clicked))
        button.bezelStyle = .rounded
        let animate = NSButton(checkboxWithTitle: "Animate", target: self, action: #selector(toggleAnimation(_:)))
        animate.state = CommandLine.arguments.contains("--animate") ? .on : .off

        let sample = NSTextField(wrappingLabelWithString:
            "The quick brown fox jumps over the lazy dog 0123456789\n敏捷的棕色狐狸跳过了懒狗。细字清晰度测试：鑫麤龘\nilI1| O0o rn m — hairlines and small type")
        sample.font = .systemFont(ofSize: 11)

        lastLabel.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        lastLabel.lineBreakMode = .byTruncatingTail
        // A long line is cut off; it must not push the window wider.
        lastLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        counterLabel.font = .monospacedDigitSystemFont(ofSize: 13, weight: .semibold)

        editor.isRichText = false
        editor.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        editor.delegate = self
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.isAutomaticTextReplacementEnabled = false
        editor.isAutomaticSpellingCorrectionEnabled = false
        editor.autoresizingMask = [.width]
        let editorScroll = NSScrollView()
        editorScroll.documentView = editor
        editorScroll.hasVerticalScroller = true
        editorScroll.borderType = .bezelBorder

        let lines = NSTextView()
        lines.isEditable = false
        lines.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        lines.string = (1...4000).map {
            String(format: "line %04d  ──── The quick brown fox jumps over the lazy dog 敏捷的棕色狐狸 0123456789", $0)
        }.joined(separator: "\n")
        lines.autoresizingMask = [.width]
        let linesScroll = NSScrollView()
        linesScroll.documentView = lines
        linesScroll.hasVerticalScroller = true
        linesScroll.borderType = .bezelBorder
        self.linesScroll = linesScroll

        let left = NSStackView(views: [NSStackView(views: [button, counterLabel, animate]), sample, editorScroll])
        left.orientation = .vertical
        left.alignment = .leading
        left.spacing = 10
        let columns = NSStackView(views: [left, linesScroll])
        columns.orientation = .horizontal
        columns.distribution = .fillEqually
        columns.spacing = 12
        columns.alignment = .top

        let stack = NSStackView(views: [swatches, columns, lastLabel, ticker])
        stack.orientation = .vertical
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 0, left: 12, bottom: 10, right: 12)
        stack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: root.topAnchor),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            swatches.heightAnchor.constraint(equalToConstant: 36),
            swatches.widthAnchor.constraint(equalTo: stack.widthAnchor),
            ticker.heightAnchor.constraint(equalToConstant: 30),
            ticker.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -24),
            columns.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -24),
            editorScroll.widthAnchor.constraint(equalTo: left.widthAnchor),
            editorScroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 120),
            linesScroll.heightAnchor.constraint(equalTo: columns.heightAnchor),
            lastLabel.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -24),
        ])
        return root
    }

    @objc private func clicked() {
        clicks += 1
        counterLabel.stringValue = "clicks: \(clicks)"
        write(["type": "buttonAction", "clicks": clicks, "t": uptime()])
    }

    @objc private func toggleAnimation(_ sender: NSButton) {
        ticker.running = sender.state == .on
    }

    func textDidChange(_ notification: Notification) {
        try? editor.string.write(to: textURL, atomically: true, encoding: .utf8)
    }

    private static let names: [NSEvent.EventType: String] = [
        .leftMouseDown: "leftMouseDown", .leftMouseUp: "leftMouseUp", .rightMouseDown: "rightMouseDown",
        .rightMouseUp: "rightMouseUp", .mouseMoved: "mouseMoved", .leftMouseDragged: "leftMouseDragged",
        .rightMouseDragged: "rightMouseDragged", .mouseEntered: "mouseEntered", .mouseExited: "mouseExited",
        .keyDown: "keyDown", .keyUp: "keyUp", .flagsChanged: "flagsChanged", .scrollWheel: "scrollWheel",
        .otherMouseDown: "otherMouseDown", .otherMouseUp: "otherMouseUp", .otherMouseDragged: "otherMouseDragged",
        .gesture: "gesture", .magnify: "magnify", .swipe: "swipe", .rotate: "rotate",
        .beginGesture: "beginGesture", .endGesture: "endGesture", .smartMagnify: "smartMagnify",
        .pressure: "pressure", .quickLook: "quickLook",
    ]

    private func record(_ event: NSEvent) {
        guard let name = Self.names[event.type] else { return }
        var entry: [String: Any] = ["type": name, "t": uptime(), "flags": event.modifierFlags.rawValue & 0xFFFF0000]
        let location = event.locationInWindow
        if let content = event.window?.contentView {
            // Top-left based, like the stage coordinates tests work in.
            entry["x"] = location.x
            entry["y"] = content.bounds.height - location.y
        }
        switch event.type {
        case .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp, .otherMouseDown, .otherMouseUp:
            entry["clickCount"] = event.clickCount
            entry["button"] = event.buttonNumber
            entry["pressure"] = event.pressure
            // What the system knows about the press, beyond the event.
            entry["eventNumber"] = event.eventNumber
            entry["eventTime"] = event.timestamp
            entry["pressedButtons"] = NSEvent.pressedMouseButtons
            entry["hidButtonDown"] = CGEventSource.buttonState(.hidSystemState, button: .left)
            entry["sessionButtonDown"] = CGEventSource.buttonState(.combinedSessionState, button: .left)
            entry["sourceState"] = event.cgEvent?.getIntegerValueField(.eventSourceStateID) ?? -1
            entry["sourcePID"] = event.cgEvent?.getIntegerValueField(.eventSourceUnixProcessID) ?? -1
        case .leftMouseDragged, .rightMouseDragged, .otherMouseDragged, .mouseMoved:
            entry["dx"] = event.deltaX
            entry["dy"] = event.deltaY
        case .keyDown, .keyUp:
            entry["keyCode"] = event.keyCode
            entry["characters"] = event.characters ?? ""
            entry["repeat"] = event.isARepeat
        case .flagsChanged:
            entry["keyCode"] = event.keyCode
        case .scrollWheel:
            entry["dx"] = event.scrollingDeltaX
            entry["dy"] = event.scrollingDeltaY
            entry["precise"] = event.hasPreciseScrollingDeltas
            entry["phase"] = event.phase.rawValue
            entry["momentum"] = event.momentumPhase.rawValue
        case .magnify:
            entry["magnification"] = event.magnification
            entry["phase"] = event.phase.rawValue
        case .rotate:
            entry["rotation"] = event.rotation
            entry["phase"] = event.phase.rawValue
        case .swipe:
            entry["dx"] = event.deltaX
            entry["dy"] = event.deltaY
        case .pressure:
            entry["pressure"] = event.pressure
            entry["stage"] = event.stage
        default:
            break
        }
        if event.type != .mouseMoved {
            lastLabel.stringValue = "\(name) " + entry.filter { $0.key != "type" && $0.key != "t" }
                .sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " ")
        }
        write(entry)
    }

    private func write(_ entry: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: entry, options: [.sortedKeys]) else { return }
        log?.write(data)
        log?.write(Data("\n".utf8))
    }
}

let app = NSApplication.shared
let delegate = Probe()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
