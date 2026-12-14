import CoreAudio
import Foundation
import Observation

@MainActor
@Observable
final class AudioMonitor {
    private(set) var devices: [AudioDevice] = []
    private(set) var defaultInputID: AudioObjectID = 0
    private(set) var defaultOutputID: AudioObjectID = 0
    private(set) var micUsers: [MicUser] = []
    private(set) var isHFP = false
    private(set) var recentEvents: [PinEvent] = []
    private(set) var lastNotice: String?

    var defaultInput: AudioDevice? { devices.first { $0.id == defaultInputID } }
    var defaultOutput: AudioDevice? { devices.first { $0.id == defaultOutputID } }
    var inputDevices: [AudioDevice] { devices.filter(\.hasInput) }
    var outputDevices: [AudioDevice] { devices.filter(\.hasOutput) }
    var builtInMic: AudioDevice? { devices.first { $0.isBuiltIn && $0.hasInput } }

    private static let recentLimit = 8

    @ObservationIgnored private var systemListeners: [PropertyListener] = []
    @ObservationIgnored private var deviceListeners: [PropertyListener] = []
    @ObservationIgnored private var processListeners: [AudioObjectID: PropertyListener] = [:]
    @ObservationIgnored private var lastInputAttempt: AudioObjectID?
    @ObservationIgnored private var lastOutputAttempt: AudioObjectID?
    // Where a guarded device is sent back to: the last default the guards allowed, so a
    // device the user chose (USB mic, interface) is restored rather than the built-in one.
    // Kept by UID because CoreAudio can reuse an unplugged device's object ID for another.
    @ObservationIgnored private var lastAllowedOutputUID: String?
    @ObservationIgnored private var lastAllowedInputUID: String?
    /// Guard from BluetoothGuard: the device's own setting, else the Bluetooth default.
    @ObservationIgnored var guardMode: @MainActor (AudioDevice) -> GuardMode = { _ in .off }
    /// Lifts a device's guard in one direction (input: true) when the user picks it here.
    /// False when the device can't be identified to hold a setting of its own.
    @ObservationIgnored var allowDevice: @MainActor (AudioDevice, Bool) -> Bool = { _, _ in false }
    @ObservationIgnored private var started = false

    init() {
        recentEvents = EventLog.loadRecentHFP(limit: Self.recentLimit)
    }

    func start() {
        guard !started else { return }
        started = true

        let selectors = [
            kAudioHardwarePropertyDevices,
            kAudioHardwarePropertyDefaultInputDevice,
            kAudioHardwarePropertyDefaultOutputDevice,
            kAudioHardwarePropertyProcessObjectList,
        ]
        systemListeners = selectors.compactMap { sel in
            PropertyListener(object: CA.system, address: CA.address(sel)) { [weak self] in
                self?.handleSystemChange(sel)
            }
        }
        rebindDeviceListeners()
        rebindProcessListeners()
        refresh(isLaunch: true)
    }

    func selectInput(_ id: AudioObjectID) {
        select(id, input: true)
    }

    func selectOutput(_ id: AudioObjectID) {
        select(id, input: false)
    }

    // A pick made here is the user's own choice, so it lifts that device's guard first;
    // otherwise the guard would move the default straight back.
    private func select(_ id: AudioObjectID, input: Bool) {
        if let dev = devices.first(where: { $0.id == id }) {
            let mode = guardMode(dev)
            if input ? mode.blocksInput : mode.blocksOutput, !allowDevice(dev, input) {
                lastNotice = "Can't tell which Bluetooth device \(dev.name) is; change Bluetooth Default to use it"
                return
            }
        }
        CA.setDefaultDevice(
            input ? kAudioHardwarePropertyDefaultInputDevice : kAudioHardwarePropertyDefaultOutputDevice, id)
    }

    /// Re-evaluates the guards without clearing the one-attempt limits.
    func reevaluate() {
        guard started else { return }
        refresh(isLaunch: false)
    }

    /// Re-applies the guards after the user changes a guard setting.
    func reapply() {
        guard started else { return }
        lastInputAttempt = nil
        lastOutputAttempt = nil
        refresh(isLaunch: false)
    }

    private func handleSystemChange(_ selector: AudioObjectPropertySelector) {
        switch selector {
        case kAudioHardwarePropertyDevices: rebindDeviceListeners()
        case kAudioHardwarePropertyProcessObjectList: rebindProcessListeners()
        default: break
        }
        refresh(isLaunch: false)
    }

    private func rebindDeviceListeners() {
        deviceListeners.forEach { $0.remove() }
        let props: [(AudioObjectPropertySelector, AudioObjectPropertyScope)] = [
            (kAudioDevicePropertyNominalSampleRate, kAudioObjectPropertyScopeGlobal),
            (kAudioDevicePropertyStreamConfiguration, kAudioObjectPropertyScopeOutput),
            (kAudioDevicePropertyStreamConfiguration, kAudioObjectPropertyScopeInput),
        ]
        deviceListeners = CA.objectIDs(CA.system, CA.address(kAudioHardwarePropertyDevices)).flatMap { id in
            props.compactMap { sel, scope in
                PropertyListener(object: id, address: CA.address(sel, scope)) { [weak self] in
                    self?.refresh(isLaunch: false)
                }
            }
        }
    }

    private func rebindProcessListeners() {
        let current = Set(MicUsage.processObjects())
        for (obj, listener) in processListeners where !current.contains(obj) {
            listener.remove()
            processListeners[obj] = nil
        }
        for obj in current where processListeners[obj] == nil {
            processListeners[obj] = PropertyListener(
                object: obj, address: CA.address(kAudioProcessPropertyIsRunningInput)
            ) { [weak self] in
                self?.refresh(isLaunch: false)
            }
        }
    }

    private func refresh(isLaunch: Bool) {
        devices = AudioDevice.all()
        defaultInputID = CA.get(
            CA.system, CA.address(kAudioHardwarePropertyDefaultInputDevice), default: AudioObjectID(0))
        defaultOutputID = CA.get(
            CA.system, CA.address(kAudioHardwarePropertyDefaultOutputDevice), default: AudioObjectID(0))
        micUsers = MicUsage.currentUsers()

        let nowHFP = defaultOutput?.looksLikeHFP ?? false
        if nowHFP && !isHFP, let out = defaultOutput {
            recordHFP(device: out, atLaunch: isLaunch)
        }
        isHFP = nowHFP

        enforceOutputGuard()
        enforceInputGuard()
    }

    private func enforceOutputGuard() {
        guard let output = defaultOutput, guardMode(output).blocksOutput else {
            lastOutputAttempt = nil
            if let output = defaultOutput, !output.uid.isEmpty { lastAllowedOutputUID = output.uid }
            return
        }
        // One attempt per guarded device becoming default, so a failing set can't loop.
        guard lastOutputAttempt != output.id else { return }
        let fallback = devices.first { $0.uid == lastAllowedOutputUID && $0.hasOutput && !guardMode($0).blocksOutput }
            ?? devices.first { $0.isBuiltIn && $0.hasOutput }
        guard let target = fallback else { return }
        lastOutputAttempt = output.id
        let ok = CA.setDefaultDevice(kAudioHardwarePropertyDefaultOutputDevice, target.id)
        let event = PinEvent(
            date: Date(), kind: .outputRestored, device: output.name,
            detail: ok ? "-> \(target.name)" : "-> \(target.name) failed")
        EventLog.append(event)
        lastNotice = ok
            ? "\(EventLog.timeString(event.date)) Output moved from \(output.name) to \(target.name)"
            : "Could not switch output to \(target.name)"
    }

    private func inputBlocked(_ device: AudioDevice) -> Bool {
        guardMode(device).blocksInput
    }

    private func enforceInputGuard() {
        guard let input = defaultInput, inputBlocked(input) else {
            lastInputAttempt = nil
            if let input = defaultInput, !input.uid.isEmpty { lastAllowedInputUID = input.uid }
            return
        }
        // One attempt per Bluetooth device becoming default, so a failing set can't loop.
        guard lastInputAttempt != input.id else { return }
        let fallback = devices.first { $0.uid == lastAllowedInputUID && $0.hasInput && !inputBlocked($0) }
            ?? builtInMic
        guard let mic = fallback else { return }
        lastInputAttempt = input.id
        let ok = CA.setDefaultDevice(kAudioHardwarePropertyDefaultInputDevice, mic.id)
        let users = micUsers.map(\.label).joined(separator: ", ")
        let detail = (ok ? "-> \(mic.name)" : "-> \(mic.name) failed") + (users.isEmpty ? "" : "; mic: \(users)")
        let event = PinEvent(date: Date(), kind: .inputRestored, device: input.name, detail: detail)
        EventLog.append(event)
        lastNotice = ok
            ? "\(EventLog.timeString(event.date)) Input moved from \(input.name) to \(mic.name)"
            : "Could not switch input to \(mic.name)"
    }

    // The mic-use flag can flip slightly after the profile switch, so union two samples.
    private func recordHFP(device: AudioDevice, atLaunch: Bool) {
        let date = Date()
        let first = micUsers
        let deviceLabel = "\(device.name) \(device.formatDescription)"
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(800))
            guard let self else { return }
            var seen = Set<pid_t>()
            let users = (first + MicUsage.currentUsers()).filter { seen.insert($0.pid).inserted }
            let detail = users.isEmpty ? "mic: (none)" : "mic: " + users.map(\.label).joined(separator: ", ")
            let event = PinEvent(
                date: date, kind: atLaunch ? .hfpAtLaunch : .hfp, device: deviceLabel, detail: detail)
            EventLog.append(event)
            self.recentEvents = Array(([event] + self.recentEvents).prefix(Self.recentLimit))
        }
    }
}
