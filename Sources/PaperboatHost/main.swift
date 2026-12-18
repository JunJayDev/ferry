import AppKit
import PaperboatKit

// `--version` prints the version and quits before anything else runs: no
// listener, no Bonjour, no permission asked. For checking a build from a
// script. Paperboat Host has no updater: it is updated with the Paperboat it lives in.
if CommandLine.arguments.contains("--version") {
    print("Paperboat Host \(AppBundle.version), \(Bundle.main.bundleIdentifier ?? "no bundle"), "
        + (LoginItem.parent.map { "inside \($0.path)" } ?? "stand-alone"))
    exit(0)
}

// Before the log file is opened: the check must leave no trace in the log
// of a host that is running.
if CommandLine.arguments.contains("--microphone-test") {
    MicrophoneCheck.run(play: CommandLine.arguments.contains("play"))
}

// `--apps-test`: prints the apps a client could open here, and how large
// the first one's icon comes out. `--apps-test open <path>`: also opens that
// one as a client would have it opened, and prints the window found. Like
// the check above, before the log file is opened and without serving.
if let i = CommandLine.arguments.firstIndex(of: "--apps-test") {
    let apps = AppLauncher.catalog()
    for app in apps { print("\(app.name)\t\(app.path)\t\(app.bundleID ?? "")") }
    let icon = apps.first.flatMap { AppLauncher.icon(path: $0.path, side: 96) }
    print("\(apps.count) apps; icon of the first: \(icon?.count ?? 0) bytes; accessibility \(AXIsProcessTrusted())")
    guard CommandLine.arguments.count > i + 2, CommandLine.arguments[i + 1] == "open" else { exit(0) }
    let started = Date()
    AppLauncher.open(path: CommandLine.arguments[i + 2], queue: .main) { opened in
        print(String(format: "after %.1f s: window \(opened.windowID.map(String.init) ?? "none"), failure \(opened.failure ?? "none")",
                     Date().timeIntervalSince(started)))
        exit(0)
    }
    RunLoop.main.run()
}

// `--after <pid>`: opened by a Paperboat Host that is quitting to be opened
// again (RealSetup.reopen); this one goes on once that one is gone.
if let i = CommandLine.arguments.firstIndex(of: "--after"), CommandLine.arguments.count > i + 1,
   let pid = Int32(CommandLine.arguments[i + 1]) {
    for _ in 0..<150 where kill(pid, 0) == 0 { usleep(100_000) }
}

Log.configure(name: "host")
Log.echo = isatty(STDERR_FILENO) != 0
Log.info("Paperboat Host \(AppBundle.version)")
AppBundle.adoptFormerSettings()

let app = NSApplication.shared
// `--appearance light|dark`, for tests that look at both whatever this Mac uses.
if let i = CommandLine.arguments.firstIndex(of: "--appearance"), CommandLine.arguments.count > i + 1 {
    app.appearance = NSAppearance(named: CommandLine.arguments[i + 1] == "dark" ? .darkAqua : .aqua)
}
let delegate = HostApp()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
