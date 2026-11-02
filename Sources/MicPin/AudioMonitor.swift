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

    var pinInput: Bool {
        didSet {
            UserDefaults.standard.set(pinInput, forKey: Self.pinKey)
            lastPinAttempt = nil
            if pinInput { enforcePin() }
        }
    }

    var defaultInput: AudioDevice? { devices.first { $0.id == defaultInputID } }
    var defaultOutput: AudioDevice? { devices.first { $0.id == defaultOutputID } }
    var inputDevices: [AudioDevice] { devices.filter(\.hasInput) }
    var outputDevices: [AudioDevice] { devices.filter(\.hasOutput) }
    var builtInMic: AudioDevice? { devices.first { $0.isBuiltIn && $0.hasInput } }

    private static let pinKey = "pinInputToBuiltIn"
    private static let recentLimit = 8

    @ObservationIgnored private var systemListeners: [PropertyListener] = []
    @ObservationIgnored private var deviceListeners: [PropertyListener] = []
    @ObservationIgnored private var processListeners: [AudioObjectID: PropertyListener] = [:]
    @ObservationIgnored private var lastPinAttempt: AudioObjectID?
    @ObservationIgnored private var started = false

    init() {
        UserDefaults.standard.register(defaults: [Self.pinKey: true])
        pinInput = UserDefaults.standard.bool(forKey: Self.pinKey)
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
        if pinInput, devices.first(where: { $0.id == id })?.isBluetooth == true {
            pinInput = false
            lastNotice = "Pin turned off because a Bluetooth mic was chosen"
        }
        CA.setDefaultDevice(kAudioHardwarePropertyDefaultInputDevice, id)
    }

    func selectOutput(_ id: AudioObjectID) {
        CA.setDefaultDevice(kAudioHardwarePropertyDefaultOutputDevice, id)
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

        if pinInput { enforcePin() }
    }

    private func enforcePin() {
        guard let input = defaultInput, input.isBluetooth else {
            lastPinAttempt = nil
            return
        }
        // One attempt per Bluetooth device becoming default, so a failing set can't loop.
        guard lastPinAttempt != input.id, let mic = builtInMic else { return }
        lastPinAttempt = input.id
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
