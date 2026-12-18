#if os(macOS)
import AVFoundation
import CoreAudio

/// What Core Audio says about the devices on this Mac and the processes using
/// them. Every call asks the audio server, which can take a moment when it is
/// busy: call from a queue of its own, never the main one.
public enum AudioDevices {
    /// The object that stands for the audio system as a whole.
    public static let system = AudioObjectID(kAudioObjectSystemObject)

    public static func all() -> [AudioDeviceSummary] {
        ids(system, kAudioHardwarePropertyDevices).compactMap(summary)
    }

    public static func summary(_ id: AudioDeviceID) -> AudioDeviceSummary? {
        guard let uid = string(id, kAudioDevicePropertyDeviceUID) else { return nil }
        return AudioDeviceSummary(
            id: id, uid: uid, name: string(id, kAudioObjectPropertyName) ?? uid,
            inputChannels: channels(id, kAudioObjectPropertyScopeInput),
            outputChannels: channels(id, kAudioObjectPropertyScopeOutput),
            isVirtual: value(id, kAudioDevicePropertyTransportType, as: UInt32.self) == kAudioDeviceTransportTypeVirtual)
    }

    public static func device(uid: String) -> AudioDeviceID? {
        all().first { $0.uid == uid }?.id
    }

    public static var defaultInput: AudioDeviceID? {
        value(system, kAudioHardwarePropertyDefaultInputDevice, as: AudioDeviceID.self)
            .flatMap { $0 == AudioObjectID(kAudioObjectUnknown) ? nil : $0 }
    }

    /// Changes a system setting: only when the user asks for it.
    public static func makeDefaultInput(_ device: AudioDeviceID) -> Bool {
        var address = AudioObjectPropertyAddress(selector: kAudioHardwarePropertyDefaultInputDevice)
        var id = device
        return AudioObjectSetPropertyData(system, &address, 0, nil,
                                          UInt32(MemoryLayout<AudioDeviceID>.size), &id) == noErr
    }

    /// Every process the audio server knows about.
    public static func processes() -> [AudioProcessSummary] {
        ids(system, kAudioHardwarePropertyProcessObjectList).compactMap { object in
            guard let pid = value(object, kAudioProcessPropertyPID, as: pid_t.self) else { return nil }
            return AudioProcessSummary(
                pid: pid, bundleID: string(object, kAudioProcessPropertyBundleID),
                runningInput: value(object, kAudioProcessPropertyIsRunningInput, as: UInt32.self) == 1,
                inputDevices: ids(object, kAudioProcessPropertyDevices, scope: kAudioObjectPropertyScopeInput),
                runningOutput: value(object, kAudioProcessPropertyIsRunningOutput, as: UInt32.self) == 1,
                outputDevices: ids(object, kAudioProcessPropertyDevices, scope: kAudioObjectPropertyScopeOutput))
        }
    }

    /// The process objects themselves, for watching them.
    public static func processObjects() -> [AudioObjectID] {
        ids(system, kAudioHardwarePropertyProcessObjectList)
    }

    /// Makes `engine` play to `device` instead of the system's output. Before
    /// anything is connected to the engine's output.
    public static func setOutput(of engine: AVAudioEngine, to device: AudioDeviceID) -> Bool {
        guard let unit = engine.outputNode.audioUnit else { return false }
        var id = device
        return AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0,
                                    &id, UInt32(MemoryLayout<AudioDeviceID>.size)) == noErr
    }

    // MARK: Reading properties

    private static func ids(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                            scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> [AudioObjectID] {
        var address = AudioObjectPropertyAddress(selector: selector, scope: scope)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(object, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var result = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &result) == noErr else { return [] }
        return Array(result.prefix(Int(size) / MemoryLayout<AudioObjectID>.size))
    }

    private static func value<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, as type: T.Type,
                                 scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> T? {
        var address = AudioObjectPropertyAddress(selector: selector, scope: scope)
        var size = UInt32(MemoryLayout<T>.size)
        let result = UnsafeMutableRawPointer.allocate(byteCount: MemoryLayout<T>.size, alignment: MemoryLayout<T>.alignment)
        defer { result.deallocate() }
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, result) == noErr,
              size == MemoryLayout<T>.size else { return nil }
        return result.load(as: T.self)
    }

    private static func string(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var address = AudioObjectPropertyAddress(selector: selector)
        var size = UInt32(MemoryLayout<CFString?>.size)
        var text: Unmanaged<CFString>?
        let status = withUnsafeMutablePointer(to: &text) {
            AudioObjectGetPropertyData(object, &address, 0, nil, &size, $0)
        }
        guard status == noErr, let text else { return nil }
        let string = text.takeRetainedValue() as String
        return string.isEmpty ? nil : string
    }

    private static func channels(_ device: AudioDeviceID, _ scope: AudioObjectPropertyScope) -> Int {
        var address = AudioObjectPropertyAddress(selector: kAudioDevicePropertyStreamConfiguration, scope: scope)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(device, &address, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, raw) == noErr else { return 0 }
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return list.reduce(0) { $0 + Int($1.mNumberChannels) }
    }
}

/// Calls back on `queue` when any of a set of Core Audio properties changes.
/// What is watched can change; everything is let go on `stop` or deinit.
public final class AudioPropertyWatch {
    private let queue: DispatchQueue
    private let changed: () -> Void
    private var watched: [(AudioObjectID, AudioObjectPropertyAddress, AudioObjectPropertyListenerBlock)] = []

    public init(queue: DispatchQueue, changed: @escaping () -> Void) {
        self.queue = queue
        self.changed = changed
    }

    deinit { stop() }

    public func watch(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                      scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) {
        var address = AudioObjectPropertyAddress(selector: selector, scope: scope)
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.changed() }
        guard AudioObjectAddPropertyListenerBlock(object, &address, queue, block) == noErr else { return }
        watched.append((object, address, block))
    }

    /// Stops watching every property of these objects.
    public func forget(_ objects: Set<AudioObjectID>) {
        watched.removeAll { object, address, block in
            guard objects.contains(object) else { return false }
            var address = address
            AudioObjectRemovePropertyListenerBlock(object, &address, queue, block)
            return true
        }
    }

    public func stop() {
        forget(Set(watched.map(\.0)))
    }
}

extension AudioObjectPropertyAddress {
    init(selector: AudioObjectPropertySelector, scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) {
        self.init(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }
}
#endif
