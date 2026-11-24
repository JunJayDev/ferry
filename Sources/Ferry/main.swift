import AppKit
import FerryClientKit
import FerryKit

// `--version` prints the version and quits before anything else runs: for
// checking a build from a script. Sparkle is loaded by then.
if CommandLine.arguments.contains("--version") {
    print(Updates.summary)
    exit(0)
}

Log.configure(name: "client")
Log.echo = isatty(STDERR_FILENO) != 0
Log.info("Ferry \(AppBundle.version)")
AppBundle.adoptFormerSettings()
// An update test's check is the one its menu click starts: as if the daily
// check had just run, Sparkle does not check by itself at launch.
if CommandLine.arguments.contains("--update-test") {
    UserDefaults.standard.set(Date(), forKey: "SULastCheckTime")
}

let app = NSApplication.shared
// `--appearance light|dark`, for tests that look at both whatever this Mac uses.
if let i = CommandLine.arguments.firstIndex(of: "--appearance"), CommandLine.arguments.count > i + 1 {
    app.appearance = NSAppearance(named: CommandLine.arguments[i + 1] == "dark" ? .darkAqua : .aqua)
}
let delegate = ClientApp()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
