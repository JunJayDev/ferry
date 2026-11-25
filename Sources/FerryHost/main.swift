import AppKit
import FerryKit

// `--version` prints the version and quits before anything else runs: no
// listener, no Bonjour, no permission asked. For checking a build from a
// script. Ferry Host has no updater: it is updated with the Ferry it lives in.
if CommandLine.arguments.contains("--version") {
    print("Ferry Host \(AppBundle.version), \(Bundle.main.bundleIdentifier ?? "no bundle"), "
        + (LoginItem.parent.map { "inside \($0.path)" } ?? "stand-alone"))
    exit(0)
}

// Before the log file is opened: the check must leave no trace in the log
// of a host that is running.
if CommandLine.arguments.contains("--microphone-test") {
    MicrophoneCheck.run(play: CommandLine.arguments.contains("play"))
}

// `--after <pid>`: opened by a Ferry Host that is quitting to be opened
// again (RealSetup.reopen); this one goes on once that one is gone.
if let i = CommandLine.arguments.firstIndex(of: "--after"), CommandLine.arguments.count > i + 1,
   let pid = Int32(CommandLine.arguments[i + 1]) {
    for _ in 0..<150 where kill(pid, 0) == 0 { usleep(100_000) }
}

Log.configure(name: "host")
Log.echo = isatty(STDERR_FILENO) != 0
Log.info("Ferry Host \(AppBundle.version)")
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
