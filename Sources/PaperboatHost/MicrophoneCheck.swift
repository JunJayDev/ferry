import CoreAudio
import PaperboatKit
import Foundation

/// `--microphone-test` prints what the host sees of audio devices and of the
/// processes using them, and which device it would play the client's
/// microphone into; `--microphone-test play` then also plays 2.5 seconds of a
/// quiet tone into that device, the way the client's microphone is played,
/// and prints whether the device takes it. It plays only when nobody records
/// from the device, so no app hears it. It opens no session, writes no log
/// file, touches no setting, and quits.
enum MicrophoneCheck {
    static func run(play: Bool) -> Never {
        let devices = AudioDevices.all()
        let defaultInput = AudioDevices.defaultInput
        print("devices:")
        for device in devices {
            print("  \(device.id) \(device.name) [\(device.uid)] in \(device.inputChannels) out \(device.outputChannels)"
                  + (device.isVirtual ? " virtual" : "") + (device.id == defaultInput ? " DEFAULT INPUT" : ""))
        }
        let preferred = UserDefaults.standard.string(forKey: VirtualMicrophone.deviceDefaultsKey)
        let chosen = LoopbackDevice.pick(from: devices, preferred: preferred)
        print("chosen: \(chosen.map { "\($0.name) [\($0.uid)]" } ?? "none")\(preferred.map { " (named: \($0))" } ?? "")")
        let processes = AudioDevices.processes()
        printProcesses(processes, devices: devices)
        let recorders = chosen.map { LoopbackDevice.recorders(of: $0.id, among: processes, excluding: getpid()) } ?? []
        print("recording from it: " + (recorders.isEmpty ? "nobody"
            : recorders.map { "\(VirtualMicrophone.appName(pid: $0.pid, bundleID: $0.bundleID)) (\($0.pid))" }.joined(separator: ", ")))
        let menu = VirtualMicrophone.MenuText(VirtualMicrophone.Facts(
            device: chosen, isDefaultInput: chosen != nil && chosen?.id == defaultInput,
            recording: recorders.map { VirtualMicrophone.appName(pid: $0.pid, bundleID: $0.bundleID) }))
        print("menu: \(menu.line)")
        print("menu button: \(menu.button ?? "none")")
        guard play, let chosen else { exit(0) }
        guard recorders.isEmpty else {
            print("play: not playing, someone records from \(chosen.name)")
            exit(1)
        }

        let player = AudioPlayer(name: "microphone", deviceUID: chosen.uid)
        var tone = ToneGenerator(frequency: 440, amplitude: 0.01)
        let start = uptime()
        var sent = 0
        var seq: UInt32 = 0
        let pieceSeconds = Double(MicrophoneFormat.pieceFrames) / MicrophoneFormat.sampleRate
        print("play: 2.5 s of 440 Hz at -40 dBFS into \(chosen.name)")
        while uptime() - start < 3.5 {
            // Paced as the client sends: a piece as soon as it would be recorded.
            while sent < 125, Double(sent) * pieceSeconds <= uptime() - start {
                seq += 1
                let samples = tone.next(MicrophoneFormat.pieceFrames).withUnsafeBufferPointer {
                    PCM.s16(from: [$0], channels: 1)
                }!
                player.receive(AudioFrameHeader(seq: seq, captureTime: UInt64(uptime() * 1e9),
                                                sampleRate: UInt32(MicrophoneFormat.sampleRate), channels: 1,
                                                codec: .pcm16), samples)
                sent += 1
            }
            if Int((uptime() - start) * 1000) % 500 < 20 {
                let summary = player.summary
                let played = summary["playedSeconds"] as? Double
                print(String(format: "  %.1f s: sent %d pieces, engine running %@, played %@ s, underruns %@",
                             uptime() - start, sent, "\(summary["engineRunning"] ?? false)",
                             played.map { String(format: "%.2f", $0) } ?? "-", "\(summary["underruns"] ?? 0)"))
                if Int((uptime() - start) * 2) == 3 {
                    let mine = AudioDevices.processes().first { $0.pid == getpid() }
                    print("  this process as the audio server sees it: " + (mine.map {
                        "running input \($0.runningInput), running output \($0.runningOutput) to \($0.outputDevices.map { id in devices.first { $0.id == id }?.name ?? "\(id)" })"
                    } ?? "not listed"))
                }
                Thread.sleep(forTimeInterval: 0.02)
            }
            Thread.sleep(forTimeInterval: 0.005)
        }
        exit(0)
    }

    private static func printProcesses(_ processes: [AudioProcessSummary], devices: [AudioDeviceSummary]) {
        let names = Dictionary(devices.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        print("processes the audio server knows: \(processes.count)")
        for process in processes.sorted(by: { $0.pid < $1.pid }) {
            let inputs = process.inputDevices.map { names[$0] ?? "\($0)" }
            let outputs = process.outputDevices.map { names[$0] ?? "\($0)" }
            guard process.runningInput || process.runningOutput || !inputs.isEmpty || !outputs.isEmpty else { continue }
            print("  \(process.pid) \(VirtualMicrophone.appName(pid: process.pid, bundleID: process.bundleID))"
                  + " [\(process.bundleID ?? "-")] running input \(process.runningInput) \(inputs),"
                  + " running output \(process.runningOutput) \(outputs)")
        }
        print("  (the others use no device)")
    }
}
