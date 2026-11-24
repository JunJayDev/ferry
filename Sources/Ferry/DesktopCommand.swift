import Foundation
import FerryKit

/// Runs a command of the user's whenever the shape of the host's desktop
/// changes: a stage came or went, and with it the part of the host's desktop
/// that its own screen takes up.
///
/// It exists for programs that share one mouse between this Mac and the host
/// (Deskflow, Synergy, Barrier). They place the edge where the pointer
/// crosses over by percentages of the host's whole desktop, and Ferry's
/// stage is part of that desktop while it exists. The command can write the
/// percentages of the moment into that program's settings; see
/// `Scripts/deskflow-follow.py`.
///
///     defaults write com.whyeung.ferry hostDesktopCommand "<command>"
///
/// The command runs through `/bin/sh -c` with these in its environment:
///
///     FERRY_HOST_NAME            the host's name
///     FERRY_DESKTOP_BOX          "x y width height" of the box around all the host's displays
///     FERRY_DESKTOP_OWN          the same for the host's own displays, Ferry's left out
///     FERRY_ACROSS_FROM, _TO     the part of the box's top and bottom edge the own displays span, in percent
///     FERRY_DOWN_FROM, _TO       the same for its left and right edge, from the top
final class DesktopCommand {
    private let command: String?
    /// What the host said last, and what the command last ran for.
    private var heard: HostDesktop?
    private var applied: HostDesktop?
    private var timer: Timer?
    private let queue = DispatchQueue(label: "ferry.desktop-command", qos: .utility)
    var hostName = ""

    /// A stage that comes or goes changes the displays several times, and a
    /// window sent back just before another is fetched takes the stage down
    /// and up again: the command runs for what holds after this long.
    private static let rest = 1.5

    /// `override`: a command given for this run. A scripted run (a test)
    /// never uses the stored one.
    init(override: String?, scripted: Bool) {
        let stored = UserDefaults.standard.string(forKey: "hostDesktopCommand")
        let chosen = override ?? (scripted ? nil : stored)
        command = chosen.flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 }
    }

    var isSet: Bool { command != nil }

    /// The host told its desktop's shape.
    func heard(_ desktop: HostDesktop) {
        heard = desktop
        settle(on: desktop)
    }

    /// The session is over: the host takes its stage down, and nobody says so.
    func sessionEnded() {
        guard let heard else { return }
        settle(on: heard.withoutFerry)
    }

    /// Ferry is quitting. Runs the command for a host without a stage and
    /// waits for it, briefly.
    func quit() {
        timer?.invalidate()
        guard let heard, heard.withoutFerry != applied else { return }
        run(for: heard.withoutFerry)
        queue.sync {}
    }

    private func settle(on desktop: HostDesktop) {
        timer?.invalidate()
        guard command != nil, desktop != applied else { return }
        timer = Timer.scheduledTimer(withTimeInterval: Self.rest, repeats: false) { [weak self] _ in
            self?.run(for: desktop)
        }
    }

    private func run(for desktop: HostDesktop) {
        guard let command, desktop != applied else { return }
        applied = desktop
        var environment = ProcessInfo.processInfo.environment
        func rect(_ r: StageRect) -> String { "\(Int(r.x)) \(Int(r.y)) \(Int(r.width)) \(Int(r.height))" }
        func number(_ value: Double) -> String { String(format: "%.2f", value) }
        environment["FERRY_HOST_NAME"] = hostName
        environment["FERRY_DESKTOP_BOX"] = rect(desktop.box)
        environment["FERRY_DESKTOP_OWN"] = rect(desktop.own)
        environment["FERRY_ACROSS_FROM"] = number(desktop.acrossPercent.lowerBound)
        environment["FERRY_ACROSS_TO"] = number(desktop.acrossPercent.upperBound)
        environment["FERRY_DOWN_FROM"] = number(desktop.downPercent.lowerBound)
        environment["FERRY_DOWN_TO"] = number(desktop.downPercent.upperBound)
        Log.info("desktop: the host's own screen spans \(number(desktop.acrossPercent.lowerBound))–\(number(desktop.acrossPercent.upperBound)) % across, \(number(desktop.downPercent.lowerBound))–\(number(desktop.downPercent.upperBound)) % down; running the command")
        queue.async {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/sh")
            process.arguments = ["-c", command]
            process.environment = environment
            let output = Pipe()
            process.standardOutput = output
            process.standardError = output
            process.standardInput = FileHandle.nullDevice
            do { try process.run() } catch {
                return Log.error("desktop: the command did not start: \(error)")
            }
            // A command that hangs must not hold Ferry's quitting.
            let stuck = DispatchWorkItem { if process.isRunning { process.terminate() } }
            DispatchQueue.global().asyncAfter(deadline: .now() + 20, execute: stuck)
            let said = String(data: output.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            process.waitUntilExit()
            stuck.cancel()
            let text = said.trimmingCharacters(in: .whitespacesAndNewlines)
            Log.info("desktop: the command ended with \(process.terminationStatus)\(text.isEmpty ? "" : ": \(text.prefix(400))")")
        }
    }
}
