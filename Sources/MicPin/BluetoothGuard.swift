import AppKit
import CoreBluetooth
import Foundation
import IOBluetooth
import Observation
import os

/// What a guarded device may not take on this Mac.
enum GuardMode: String, CaseIterable, Sendable {
    case off
    /// Default output is moved away from the device; the link stays up.
    case output
    /// Default input is moved to another mic; the link stays up.
    case input
    /// The Bluetooth link itself is closed, so the device stays with the other host.
    case both

    var blocksOutput: Bool { self == .output || self == .both }
    var blocksInput: Bool { self == .input || self == .both }

    /// The mode left after the user picks this device as input: its mic is allowed, the rest kept.
    var allowingInput: GuardMode { self == .both ? .output : (self == .input ? .off : self) }
    /// The mode left after the user picks this device as output.
    var allowingOutput: GuardMode { self == .both ? .input : (self == .output ? .off : self) }

    var title: String {
        switch self {
        case .off: "Allow on This Mac"
        case .output: "Keep Sound Off (output)"
        case .input: "Keep Mic Off (input)"
        case .both: "Keep Both Off (disconnect)"
        }
    }

    /// Disconnecting is per device only: as a default it would cut every headset that
    /// connects, including one just paired, leaving no way to use one on this Mac.
    static let defaultChoices: [GuardMode] = [.off, .output, .input]

    var shortTitle: String {
        switch self {
        case .off: "Allow"
        case .output: "Sound Off"
        case .input: "Mic Off"
        case .both: "Both Off"
        }
    }
}

struct BluetoothAudioDevice: Identifiable, Sendable {
    let address: String
    let name: String
    /// Every name the device's records carry; used to match a CoreAudio device by name.
    let names: Set<String>
    let isConnected: Bool
    var id: String { address }
}

/// A device that keeps coming back right after being disconnected.
struct ReconnectLoop: Identifiable, Sendable {
    let address: String
    let name: String
    let count: Int
    let retryInterval: TimeInterval
    var id: String { address }
    var intervalText: String {
        retryInterval >= 60 ? "\(Int(retryInterval / 60)) min" : "\(Int(retryInterval)) s"
    }
}

/// What the disconnect worker may act on, copied from the main actor.
private struct ArmedState: Sendable {
    var denied = false
    var both: Set<String> = []

    func allows(_ address: String) -> Bool { !denied && both.contains(address) }
}

/// Drops the Bluetooth link of chosen headphones whenever they connect to this Mac,
/// so they stay with the phone they were in use on. A connect notification triggers a
/// scan at once; a short poll catches anything the notification misses (wake, launch).
@MainActor
@Observable
final class BluetoothGuard: NSObject {
    private(set) var devices: [BluetoothAudioDevice] = []
    /// Per-device settings; a device without one follows defaultMode.
    private(set) var modes: [String: GuardMode]
    /// What applies to a Bluetooth device with no setting of its own, including ones paired later.
    private(set) var defaultMode: GuardMode
    /// Called after the user changes a mode: the audio side retries at once.
    @ObservationIgnored var onModesChanged: (() -> Void)?
    /// Called after the device list changes (it feeds mode(for:) by name): the audio side
    /// re-evaluates but keeps its one-attempt limits.
    @ObservationIgnored var onDevicesChanged: (() -> Void)?
    private(set) var lastNotice: String?
    private(set) var accessDenied = false
    /// Devices currently in a reconnect loop, shown in the menu and on the menu bar icon.
    private(set) var loops: [String: ReconnectLoop] = [:]

    private static let modesKey = "bluetoothGuardModes"
    private static let defaultModeKey = "bluetoothGuardDefault"
    /// The earlier on/off "pin input" switch; registered as on by default, so unset means on.
    private static let legacyPinKey = "pinInputToBuiltIn"
    /// Before per-device modes, a checked device was always disconnected.
    private static let legacyBlockedKey = "blockedBluetoothDevices"
    private static let pollInterval: TimeInterval = 2
    /// Least time between two disconnects of the same device, by backoff level. Level 0 is
    /// normal; each disconnect during a loop moves one step up, so a device that keeps
    /// returning is cut less often instead of being fought every 2 s forever.
    private static let backoff: [TimeInterval] = [2, 10, 30, 60]
    /// This many disconnects within loopWindow make a loop.
    private static let loopThreshold = 3
    private static let loopWindow: TimeInterval = 60
    /// A looping device that stays off this Mac this long goes back to normal.
    private static let loopQuiet: TimeInterval = 300

    /// closeConnection() blocks until the link is down, so it never runs on the main thread.
    @ObservationIgnored private let worker = DispatchQueue(label: "MicPin.BluetoothGuard")
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var connectNote: IOBluetoothUserNotification?
    @ObservationIgnored private var lastAttempt: [String: Date] = [:]
    @ObservationIgnored private var inFlight: Set<String> = []
    @ObservationIgnored private var recentCuts: [String: [Date]] = [:]
    @ObservationIgnored private var level: [String: Int] = [:]
    /// When a looping device was first seen off this Mac since it last connected.
    @ObservationIgnored private var offSince: [String: Date] = [:]
    /// What the worker may still disconnect; checked right before each close, so
    /// unchecking a device (or losing access) cancels a request that is still queued.
    @ObservationIgnored private let armed = OSAllocatedUnfairLock(initialState: ArmedState())

    override init() {
        let defaults = UserDefaults.standard
        var modes = (defaults.dictionary(forKey: Self.modesKey) as? [String: String] ?? [:])
            .compactMapValues(GuardMode.init(rawValue:))
        for address in defaults.stringArray(forKey: Self.legacyBlockedKey) ?? [] where modes[address] == nil {
            modes[address] = .both
        }
        self.modes = modes
        // The pin switch becomes the default: on kept every Bluetooth mic off input.
        if let raw = defaults.string(forKey: Self.defaultModeKey), let mode = GuardMode(rawValue: raw),
            GuardMode.defaultChoices.contains(mode) {
            defaultMode = mode
        } else {
            let pinned = defaults.object(forKey: Self.legacyPinKey) as? Bool ?? true
            defaultMode = pinned ? .input : .off
        }
        super.init()
        persistModes()
        defaults.set(defaultMode.rawValue, forKey: Self.defaultModeKey)
        defaults.removeObject(forKey: Self.legacyBlockedKey)
        defaults.removeObject(forKey: Self.legacyPinKey)
    }

    private func syncArmed() {
        let state = ArmedState(denied: accessDenied, both: Set(modes.filter { $0.value == .both }.keys))
        armed.withLock { $0 = state }
    }

    /// Reads the paired devices without acting on them, so the audio side can match
    /// devices by name (and log any HFP already in place) before anything is disconnected.
    func prepare() {
        poll(disconnecting: false)
    }

    func start() {
        guard timer == nil else { return }
        let timer = Timer(timeInterval: Self.pollInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
        // Common modes keep polling while the menu is open.
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        poll()
    }

    /// The device's own setting; nil when it follows the default.
    func setting(_ address: String) -> GuardMode? { modes[address] }

    func mode(_ address: String) -> GuardMode { modes[address] ?? defaultMode }

    /// nil puts the device back on the default.
    func setMode(_ address: String, _ mode: GuardMode?) {
        modes[address] = mode
        persistModes()
        lastAttempt[address] = nil
        endLoop(address, name: nil, reason: nil)
        applyChange()
    }

    func setDefaultMode(_ mode: GuardMode) {
        guard GuardMode.defaultChoices.contains(mode) else { return }
        defaultMode = mode
        UserDefaults.standard.set(mode.rawValue, forKey: Self.defaultModeKey)
        applyChange()
    }

    /// Lets the user's own pick of a device in the Input or Output menu stand: only that
    /// device's guard for that direction is lifted. False when the device can't be identified.
    @discardableResult
    func allow(_ device: AudioDevice, input: Bool) -> Bool {
        guard let address = address(for: device) else { return false }
        let current = mode(address)
        let next = input ? current.allowingInput : current.allowingOutput
        guard next != current else { return true }
        setMode(address, next)
        lastNotice = "\(device.name): \(input ? "mic" : "sound") allowed on this Mac (change under Keep Off This Mac)"
        return true
    }

    private func applyChange() {
        syncArmed()
        poll()
        onModesChanged?()
    }

    /// The guard mode of a CoreAudio device. Bluetooth device UIDs begin with the
    /// device address (e.g. "9c-cd-42-87-9d-2c:output"); the name is a fallback.
    /// A Bluetooth device that can't be identified gets the default, which needs no matching.
    func mode(for device: AudioDevice) -> GuardMode {
        guard device.isBluetooth else { return .off }
        return address(for: device).map(mode) ?? defaultMode
    }

    private func address(for device: AudioDevice) -> String? {
        guard device.isBluetooth else { return nil }
        if let address = Self.address(fromUID: device.uid) { return address }
        // Name only when it names exactly one paired device, so a twin can't borrow a setting.
        let named = devices.filter { $0.names.contains(device.name) }
        return named.count == 1 ? named[0].address : nil
    }

    /// "9C-CD-42-87-9D-2C:output" or "9c:cd:42:87:9d:2c" -> "9c-cd-42-87-9d-2c".
    nonisolated static func address(fromUID uid: String) -> String? {
        let hex = uid.lowercased().replacingOccurrences(of: ":", with: "-")
        let head = String(hex.prefix(17))
        let parts = head.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 6, parts.allSatisfy({ $0.count == 2 && $0.allSatisfy(\.isHexDigit) }) else {
            return nil
        }
        return head
    }

    private func persistModes() {
        UserDefaults.standard.set(modes.mapValues(\.rawValue), forKey: Self.modesKey)
    }

    func openSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Bluetooth") {
            NSWorkspace.shared.open(url)
        }
    }

    /// Delivery thread isn't documented, so this only schedules a scan on the main actor.
    @objc nonisolated private func deviceConnected(_ note: IOBluetoothUserNotification, device: IOBluetoothDevice) {
        Task { @MainActor [weak self] in self?.poll() }
    }

    private func poll(disconnecting: Bool = true) {
        let auth = CBManager.authorization
        accessDenied = auth == .denied || auth == .restricted
        syncArmed()
        if accessDenied {
            if !devices.isEmpty {
                devices = []
                onDevicesChanged?()
            }
            lastNotice = nil
            for address in loops.keys { endLoop(address, name: nil, reason: nil) }
            return
        }

        if connectNote == nil {
            connectNote = IOBluetoothDevice.register(
                forConnectNotifications: self, selector: #selector(deviceConnected(_:device:)))
        }

        let paired = (IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice] ?? [])
            .filter { $0.deviceClassMajor == kBluetoothDeviceClassMajorAudio }
        let now = Date()
        // pairedDevices() can list one device twice under the same address (seen with an
        // LE Audio headset); merge them into one row, connected if any record is.
        var merged: [(address: String, names: [String], connected: Bool)] = []
        for device in paired {
            guard let address = device.addressString?.lowercased() else { continue }
            let connected = device.isConnected()
            let names = [device.name].compactMap { $0 }.filter { !$0.isEmpty }
            if let i = merged.firstIndex(where: { $0.address == address }) {
                merged[i].connected = merged[i].connected || connected
                merged[i].names += names.filter { !merged[i].names.contains($0) }
            } else {
                merged.append((address, names, connected))
            }
        }
        var list: [BluetoothAudioDevice] = []
        for (address, names, connected) in merged {
            let name = names.first ?? address
            if disconnecting, connected, mode(address) == .both { disconnect(address: address, name: name) }
            if loops[address] != nil {
                if connected || inFlight.contains(address) {
                    offSince[address] = nil
                } else if let since = offSince[address] {
                    if now.timeIntervalSince(since) >= Self.loopQuiet {
                        endLoop(address, name: name,
                                reason: "stayed off this Mac for \(Int(Self.loopQuiet / 60)) min; back to normal")
                    }
                } else {
                    offSince[address] = now
                }
            }
            list.append(BluetoothAudioDevice(
                address: address, name: name, names: Set(names), isConnected: connected))
        }
        // A looping device that was unpaired can't come back; drop its warning.
        let present = Set(list.map(\.address))
        for (address, loop) in loops where !present.contains(address) {
            endLoop(address, name: loop.name, reason: "unpaired")
        }
        list.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        let key = { (d: BluetoothAudioDevice) in
            "\(d.address)\t\(d.name)\t\(d.names.sorted())\t\(d.isConnected)"
        }
        if list.map(key) != devices.map(key) {
            devices = list
            onDevicesChanged?()
        }
    }

    private func disconnect(address: String, name: String) {
        let now = Date()
        guard !inFlight.contains(address) else { return }
        let wait = Self.backoff[level[address] ?? 0]
        if let last = lastAttempt[address], now.timeIntervalSince(last) < wait { return }
        lastAttempt[address] = now
        inFlight.insert(address)
        let armed = armed
        worker.async { [weak self] in
            // nil = nothing done: cancelled while queued, or already off this Mac.
            // Records are looked up here by address rather than passed in from the main actor.
            let result: IOReturn? = armed.withLock { $0.allows(address) }
                ? Self.closeAll(address: address)
                : nil
            Task { @MainActor [weak self] in
                self?.finishDisconnect(address: address, name: name, result: result, date: now)
            }
        }
    }

    /// Closes every connected record with this address: a device can be listed twice, and
    /// which record IOBluetoothDevice(addressString:) returns isn't documented.
    /// Fails if any close fails; nil when no record is connected any more (it went off
    /// by itself while queued), which is neither a failure nor a reconnect to count.
    nonisolated private static func closeAll(address: String) -> IOReturn? {
        var records = (IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice] ?? [])
            .filter { $0.addressString?.lowercased() == address && $0.isConnected() }
        if records.isEmpty, let device = IOBluetoothDevice(addressString: address), device.isConnected() {
            records = [device]
        }
        guard !records.isEmpty else { return nil }
        var result = kIOReturnSuccess
        for record in records {
            let r = record.closeConnection()
            if r != kIOReturnSuccess { result = r }
        }
        return result
    }

    private func finishDisconnect(address: String, name: String, result: IOReturn?, date: Date) {
        inFlight.remove(address)
        guard let result else { return }
        let ok = result == kIOReturnSuccess
        EventLog.append(PinEvent(
            date: date, kind: .bluetoothBlocked, device: name,
            detail: ok ? "disconnected from this Mac" : "disconnect failed (\(result))"))
        lastNotice = ok
            ? "\(EventLog.timeString(date)) Kept \(name) off this Mac"
            : "Could not disconnect \(name)"
        // Only a cut that worked means the device came back; failures alone aren't a loop.
        if ok { countCut(address: address, name: name, date: date) }
        poll()
    }

    private func countCut(address: String, name: String, date: Date) {
        let cuts = (recentCuts[address] ?? []).filter { date.timeIntervalSince($0) < Self.loopWindow } + [date]
        recentCuts[address] = cuts
        let current = level[address] ?? 0
        if current == 0 {
            guard cuts.count >= Self.loopThreshold else { return }
            level[address] = 1
            EventLog.append(PinEvent(
                date: date, kind: .bluetoothLoop, device: name,
                detail: "\(cuts.count) reconnects in \(Int(Self.loopWindow)) s; retrying every \(Int(Self.backoff[1])) s"))
        } else {
            level[address] = min(current + 1, Self.backoff.count - 1)
        }
        let step = level[address] ?? 0
        let total = (loops[address]?.count ?? (cuts.count - 1)) + 1
        loops[address] = ReconnectLoop(
            address: address, name: name, count: total, retryInterval: Self.backoff[step])
    }

    /// reason: what to log, or nil when ended by the user or by lost access (not logged).
    private func endLoop(_ address: String, name: String?, reason: String?) {
        recentCuts[address] = nil
        level[address] = nil
        offSince[address] = nil
        guard loops.removeValue(forKey: address) != nil, let name, let reason else { return }
        EventLog.append(PinEvent(
            date: Date(), kind: .bluetoothLoopEnded, device: name,
            detail: reason))
    }
}
