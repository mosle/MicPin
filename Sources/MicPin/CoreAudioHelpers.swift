import AppKit
import CoreAudio
import Darwin
import Foundation

enum CA {
    static let system = AudioObjectID(kAudioObjectSystemObject)

    static func address(
        _ selector: AudioObjectPropertySelector,
        _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
        _ element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain
    ) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
    }

    static func get<T>(_ id: AudioObjectID, _ addr: AudioObjectPropertyAddress, default def: T) -> T {
        var a = addr
        var value = def
        var size = UInt32(MemoryLayout<T>.size)
        let status = withUnsafeMutablePointer(to: &value) {
            AudioObjectGetPropertyData(id, &a, 0, nil, &size, $0)
        }
        return status == noErr ? value : def
    }

    static func objectIDs(_ id: AudioObjectID, _ addr: AudioObjectPropertyAddress) -> [AudioObjectID] {
        var a = addr
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &a, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(id, &a, 0, nil, &size, &ids) == noErr else { return [] }
        return Array(ids.prefix(Int(size) / MemoryLayout<AudioObjectID>.size))
    }

    static func string(_ id: AudioObjectID, _ addr: AudioObjectPropertyAddress) -> String? {
        var a = addr
        var cf: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &a, 0, nil, &size, &cf) == noErr, let cf else { return nil }
        let s = cf.takeRetainedValue() as String
        return s.isEmpty ? nil : s
    }

    static func channelCount(_ id: AudioObjectID, scope: AudioObjectPropertyScope) -> Int {
        var a = address(kAudioDevicePropertyStreamConfiguration, scope)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &a, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(
            byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(id, &a, 0, nil, &size, raw) == noErr else { return 0 }
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return list.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    @discardableResult
    static func setDefaultDevice(_ selector: AudioObjectPropertySelector, _ device: AudioObjectID) -> Bool {
        var a = address(selector)
        var d = device
        return AudioObjectSetPropertyData(system, &a, 0, nil, UInt32(MemoryLayout<AudioObjectID>.size), &d)
            == noErr
    }
}

struct AudioDevice: Identifiable, Hashable, Sendable {
    let id: AudioObjectID
    let name: String
    let uid: String
    let transport: UInt32
    let inputChannels: Int
    let outputChannels: Int
    let sampleRate: Double

    var isBluetooth: Bool {
        transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE
    }
    var isBuiltIn: Bool { transport == kAudioDeviceTransportTypeBuiltIn }
    var hasInput: Bool { inputChannels > 0 }
    var hasOutput: Bool { outputChannels > 0 }

    // A sample rate of 0 means the device is mid-transition; don't judge it yet.
    var looksLikeHFP: Bool {
        guard isBluetooth, hasOutput, sampleRate > 0 else { return false }
        return sampleRate <= 24_000 || outputChannels == 1
    }

    var formatDescription: String {
        let khz = sampleRate / 1000
        let rate = khz == khz.rounded() ? String(format: "%.0fkHz", khz) : String(format: "%.1fkHz", khz)
        return "\(rate) \(hasOutput ? outputChannels : inputChannels)ch"
    }

    static func read(_ id: AudioObjectID) -> AudioDevice {
        AudioDevice(
            id: id,
            name: CA.string(id, CA.address(kAudioObjectPropertyName)) ?? "Device \(id)",
            uid: CA.string(id, CA.address(kAudioDevicePropertyDeviceUID)) ?? "",
            transport: CA.get(id, CA.address(kAudioDevicePropertyTransportType), default: UInt32(0)),
            inputChannels: CA.channelCount(id, scope: kAudioObjectPropertyScopeInput),
            outputChannels: CA.channelCount(id, scope: kAudioObjectPropertyScopeOutput),
            sampleRate: CA.get(id, CA.address(kAudioDevicePropertyNominalSampleRate), default: Float64(0))
        )
    }

    static func all() -> [AudioDevice] {
        CA.objectIDs(CA.system, CA.address(kAudioHardwarePropertyDevices)).map(read)
    }
}

struct MicUser: Identifiable, Hashable, Sendable {
    let pid: pid_t
    let name: String
    let bundleID: String?
    var id: pid_t { pid }

    var label: String {
        bundleID.map { "\(name) (\($0))" } ?? name
    }

    static func resolve(pid: pid_t, coreAudioBundleID: String?) -> MicUser {
        if let app = NSRunningApplication(processIdentifier: pid), let name = app.localizedName {
            return MicUser(pid: pid, name: name, bundleID: app.bundleIdentifier ?? coreAudioBundleID)
        }
        // Helper processes and daemons aren't registered apps; name them by executable
        // and the outermost .app that contains them, e.g. "Google Chrome Helper — Google Chrome".
        var buf = [CChar](repeating: 0, count: 4096)
        var name = "pid \(pid)"
        if proc_pidpath(pid, &buf, UInt32(buf.count)) > 0 {
            let path = String(decoding: buf.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            name = (path as NSString).lastPathComponent
            if let owner = path.split(separator: "/").first(where: { $0.hasSuffix(".app") }) {
                let ownerName = String(owner.dropLast(4))
                if ownerName != name { name = "\(name) — \(ownerName)" }
            }
        }
        return MicUser(pid: pid, name: name, bundleID: coreAudioBundleID)
    }
}

enum MicUsage {
    static func processObjects() -> [AudioObjectID] {
        CA.objectIDs(CA.system, CA.address(kAudioHardwarePropertyProcessObjectList))
    }

    static func isRunningInput(_ process: AudioObjectID) -> Bool {
        CA.get(process, CA.address(kAudioProcessPropertyIsRunningInput), default: UInt32(0)) != 0
    }

    static func currentUsers() -> [MicUser] {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        return processObjects()
            .filter(isRunningInput)
            .compactMap { obj -> MicUser? in
                let pid = CA.get(obj, CA.address(kAudioProcessPropertyPID), default: pid_t(-1))
                guard pid > 0, pid != ownPID else { return nil }
                return MicUser.resolve(
                    pid: pid, coreAudioBundleID: CA.string(obj, CA.address(kAudioProcessPropertyBundleID)))
            }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}

final class PropertyListener {
    private let object: AudioObjectID
    private var address: AudioObjectPropertyAddress
    private let block: AudioObjectPropertyListenerBlock

    init?(object: AudioObjectID, address: AudioObjectPropertyAddress, handler: @escaping @MainActor () -> Void) {
        self.object = object
        self.address = address
        self.block = { _, _ in
            MainActor.assumeIsolated { handler() }  // delivered on DispatchQueue.main
        }
        guard AudioObjectAddPropertyListenerBlock(object, &self.address, DispatchQueue.main, block) == noErr
        else { return nil }
    }

    func remove() {
        AudioObjectRemovePropertyListenerBlock(object, &address, DispatchQueue.main, block)
    }
}
