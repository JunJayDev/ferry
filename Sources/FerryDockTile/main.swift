import AppKit

// One icon in this Mac's Dock for one app on the other Mac.
//
// A process has one Dock icon, so Ferry starts one of these for every remote
// app that has a window here. It shows that app's name and icon, has no
// window of its own, and does nothing by itself: a click on it (or ⌘-Tab to
// it) is passed to Ferry, which brings that app's windows forward. Ferry
// writes to its standard input and reads its standard output, one JSON object
// per line:
//
//     Ferry → tile   {"icon": "/path/icon.png"}
//                    {"windows": [{"id": 7, "title": "notes.txt"}]}
//                    {"quit": true}
//     tile → Ferry   {"event": "activate"}
//                    {"event": "window", "id": 7}
//                    {"event": "sendBack"}
//
// When Ferry goes away, so does the tile: its input ends. Started by anything
// else (a click on it among the Dock's recent apps), it opens Ferry and quits.

final class Tile: NSObject, NSApplicationDelegate {
    private var windows: [(id: Int, title: String)] = []
    private let ferry: NSRunningApplication?
    private let output = FileHandle.standardOutput

    override init() {
        let arguments = CommandLine.arguments
        let pid = arguments.firstIndex(of: "--ferry").flatMap { arguments.count > $0 + 1 ? Int32(arguments[$0 + 1]) : nil }
        ferry = pid.flatMap { NSRunningApplication(processIdentifier: $0) }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard ferry != nil else {
            // Not started by Ferry: all there is to do is to open it.
            if let path = Bundle.main.object(forInfoDictionaryKey: "FerryApp") as? String {
                NSWorkspace.shared.open(URL(fileURLWithPath: path))
            }
            exit(0)
        }
        let input = FileHandle.standardInput
        Thread.detachNewThread { [weak self] in
            var pending = Data()
            while true {
                let data = input.availableData
                if data.isEmpty { exit(0) }
                pending.append(data)
                while let end = pending.firstIndex(of: 0x0A) {
                    let line = pending.subdata(in: pending.startIndex..<end)
                    pending.removeSubrange(pending.startIndex...end)
                    guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { continue }
                    DispatchQueue.main.async { self?.receive(object) }
                }
            }
        }
    }

    private func receive(_ message: [String: Any]) {
        if let path = message["icon"] as? String, let image = NSImage(contentsOfFile: path) {
            NSApp.applicationIconImage = image
        }
        if let list = message["windows"] as? [[String: Any]] {
            windows = list.compactMap { entry in
                guard let id = entry["id"] as? Int else { return nil }
                return (id, entry["title"] as? String ?? "")
            }
        }
        if message["quit"] != nil { exit(0) }
    }

    private func send(_ message: [String: Any]) {
        guard var data = try? JSONSerialization.data(withJSONObject: message) else { return }
        data.append(0x0A)
        try? output.write(contentsOf: data)
    }

    /// A click on the icon, or ⌘-Tab to it: the app's windows are Ferry's.
    func applicationDidBecomeActive(_ notification: Notification) {
        handOver(["event": "activate"])
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        handOver(["event": "activate"])
        return false
    }

    /// macOS lets the app in front pass its place on; Ferry could not take
    /// it by itself.
    private func handOver(_ message: [String: Any]) {
        if let ferry {
            NSApp.yieldActivation(to: ferry)
            ferry.activate(from: .current, options: [])
        }
        send(message)
    }

    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let menu = NSMenu()
        for window in windows {
            let item = menu.addItem(withTitle: window.title.isEmpty ? L("窗口", "Window") : window.title,
                                    action: #selector(chooseWindow(_:)), keyEquivalent: "")
            item.target = self
            item.tag = window.id
        }
        if !windows.isEmpty { menu.addItem(.separator()) }
        menu.addItem(withTitle: L("送回对方 Mac", "Send Back to the Other Mac"), action: #selector(sendBack), keyEquivalent: "").target = self
        return menu
    }

    @objc private func chooseWindow(_ sender: NSMenuItem) {
        handOver(["event": "window", "id": sender.tag])
    }

    @objc private func sendBack() {
        send(["event": "sendBack"])
    }

    /// Quit in the Dock menu: the app's windows go back to the other Mac,
    /// where they stay open, and Ferry then ends this tile. Should Ferry not
    /// answer, the tile goes by itself.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        send(["event": "sendBack"])
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { exit(0) }
        return .terminateCancel
    }
}

let app = NSApplication.shared
let tile = Tile()
app.delegate = tile
app.setActivationPolicy(.regular)
app.run()

/// The Chinese or the English text, as Ferry picks them (`Language` in
/// FerryKit, which this small program does not link): Ferry starts the tile
/// with its own choice in `-AppleLanguages`.
func L(_ zh: String, _ en: String) -> String {
    let pick = Bundle.preferredLocalizations(from: ["en", "zh-Hans", "zh-Hant"], forPreferences: Locale.preferredLanguages).first
    return pick?.hasPrefix("zh") == true ? zh : en
}
