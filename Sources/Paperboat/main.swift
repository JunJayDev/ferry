import AppKit
import PaperboatClientKit
import PaperboatKit

// `--version` prints the version and quits before anything else runs: for
// checking a build from a script. Sparkle is loaded by then.
if CommandLine.arguments.contains("--version") {
    print(Updates.summary)
    exit(0)
}

// `--sharing on|off|status`: Paperboat Host's login item, then quit
// (`Sharing.command`). Paperboat Host asks for the status often; only a change
// goes into the log.
if let i = CommandLine.arguments.firstIndex(of: "--sharing") {
    let argument = CommandLine.arguments.count > i + 1 ? CommandLine.arguments[i + 1] : ""
    Log.echo = false
    if argument != "status" { Log.configure(name: "client") }
    Sharing.command(argument)
}

Log.configure(name: "client")
Log.echo = isatty(STDERR_FILENO) != 0
Log.info("Paperboat \(AppBundle.version)")
AppBundle.adoptFormerSettings()
// An update test's check is the one its menu click starts: as if the daily
// check had just run, Sparkle does not check by itself at launch.
if CommandLine.arguments.contains("--update-test") {
    UserDefaults.standard.set(Date(), forKey: "SULastCheckTime")
}

let app = NSApplication.shared
// `--update-in-background`: Sparkle alone, with no window and no Dock icon
// (`QuietUpdate`); what Paperboat Host runs on a Mac that only shares its windows.
if CommandLine.arguments.contains("--update-in-background") {
    app.setActivationPolicy(.accessory)
    let quiet = QuietUpdate()
    app.delegate = quiet
    app.run()
    exit(0)
}
// `--appearance light|dark`, for tests that look at both whatever this Mac uses.
if let i = CommandLine.arguments.firstIndex(of: "--appearance"), CommandLine.arguments.count > i + 1 {
    app.appearance = NSAppearance(named: CommandLine.arguments[i + 1] == "dark" ? .darkAqua : .aqua)
}
// A copy updated from Ferry, the name before 0.5.1, renames itself first.
FormerName.moveAndRelaunchIfNeeded()
let delegate = ClientApp()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
