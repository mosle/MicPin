import AppKit
import CoreAudio
import SwiftUI

@main
@MainActor
enum Entry {
    static func main() {
        if CommandLine.arguments.contains("--dump") {
            Dump.run()
        } else {
            MicPinApp.main()
        }
    }
}

struct MicPinApp: App {
    @State private var monitor: AudioMonitor
    @State private var loginItem: LoginItem
    @State private var bluetoothGuard: BluetoothGuard

    init() {
        let monitor = AudioMonitor()
        let loginItem = LoginItem()
        let bluetoothGuard = BluetoothGuard()
        monitor.guardMode = { [weak bluetoothGuard] in bluetoothGuard?.mode(for: $0) ?? .off }
        monitor.allowDevice = { [weak bluetoothGuard] in bluetoothGuard?.allow($0, input: $1) ?? false }
        bluetoothGuard.onModesChanged = { [weak monitor] in monitor?.reapply() }
        bluetoothGuard.onDevicesChanged = { [weak monitor] in monitor?.reevaluate() }
        // Paired devices first: the first audio pass matches some devices by their name.
        bluetoothGuard.prepare()
        monitor.start()
        bluetoothGuard.start()
        loginItem.applyDefaultOnFirstRun()
        _monitor = State(initialValue: monitor)
        _loginItem = State(initialValue: loginItem)
        _bluetoothGuard = State(initialValue: bluetoothGuard)
    }

    var body: some Scene {
        MenuBarExtra {
            MenuContent(monitor: monitor, loginItem: loginItem, bluetoothGuard: bluetoothGuard)
        } label: {
            Image(nsImage: StatusBadge.image(
                badgeState, input: monitor.defaultInput?.isBluetooth == true,
                alert: !bluetoothGuard.loops.isEmpty))
                .accessibilityLabel(accessibilityLabel)
        }
        .menuBarExtraStyle(.menu)
    }

    private var accessibilityLabel: String {
        let base = switch badgeState {
        case .stereo: "MicPin: stereo"
        case .mono: "MicPin: mono (HFP)"
        case .notBluetooth: "MicPin: not Bluetooth output"
        }
        var label = base
        if monitor.defaultInput?.isBluetooth == true { label += ", Bluetooth mic in use as input" }
        if !bluetoothGuard.loops.isEmpty { label += ", a blocked device keeps reconnecting" }
        return label
    }

    private var badgeState: StatusBadge.State {
        if monitor.isHFP { return .mono }
        return monitor.defaultOutput?.isBluetooth == true ? .stereo : .notBluetooth
    }
}

struct MenuContent: View {
    let monitor: AudioMonitor
    let loginItem: LoginItem
    let bluetoothGuard: BluetoothGuard

    var body: some View {
        Text(statusLine)
        ForEach(Array(bluetoothGuard.loops.values).sorted { $0.name < $1.name }) { loop in
            Text("⚠︎ \(loop.name) keeps reconnecting (\(loop.count)×) — cutting every \(loop.intervalText)")
        }
        if let out = monitor.defaultOutput {
            Text("Output: \(out.name)  \(out.formatDescription)")
        }

        Divider()

        if monitor.micUsers.isEmpty {
            Text("Mic in use by: none")
        } else {
            Text("Mic in use by:")
            ForEach(monitor.micUsers) { Text("  \($0.label)") }
        }

        Divider()

        devicePicker("Input", symbol: "mic.fill", devices: monitor.inputDevices, current: monitor.defaultInput,
                     selection: monitor.defaultInputID, select: monitor.selectInput)
        devicePicker("Output", symbol: "speaker.wave.2.fill", devices: monitor.outputDevices,
                     current: monitor.defaultOutput, selection: monitor.defaultOutputID, select: monitor.selectOutput)

        Divider()

        Menu {
            Picker("Bluetooth Default", selection: Binding(
                get: { bluetoothGuard.defaultMode },
                set: { bluetoothGuard.setDefaultMode($0) }
            )) {
                ForEach(GuardMode.defaultChoices, id: \.self) { mode in
                    modeLabel(mode.title, mode).tag(mode)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            modeLabel("Bluetooth Default: \(bluetoothGuard.defaultMode.shortTitle)", bluetoothGuard.defaultMode)
        }
        Menu("Keep Off This Mac") {
            if bluetoothGuard.accessDenied {
                Text("Bluetooth access is off for MicPin")
                Button("Allow in Bluetooth Settings…") { bluetoothGuard.openSettings() }
            } else if bluetoothGuard.devices.isEmpty {
                Text("No paired Bluetooth audio devices")
            }
            ForEach(bluetoothGuard.devices) { dev in
                Menu {
                    Picker(dev.name, selection: Binding(
                        get: { bluetoothGuard.setting(dev.address) },
                        set: { bluetoothGuard.setMode(dev.address, $0) }
                    )) {
                        modeLabel("Use Default (\(bluetoothGuard.defaultMode.shortTitle))", bluetoothGuard.defaultMode)
                            .tag(GuardMode?.none)
                        ForEach(GuardMode.allCases, id: \.self) { mode in
                            modeLabel(mode.title, mode).tag(GuardMode?.some(mode))
                        }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                } label: {
                    modeLabel(guardLabel(dev), bluetoothGuard.mode(dev.address))
                }
            }
        }
        Toggle("Launch at Login", isOn: Binding(
            get: { loginItem.isEnabled || loginItem.needsApproval },
            set: { loginItem.set($0) }
        ))
        if loginItem.needsApproval {
            Button("Allow in Login Items…") { loginItem.openSettings() }
        }
        if let error = loginItem.lastError {
            Text("Login item: \(error)")
        }
        if let notice = monitor.lastNotice {
            Text(notice)
        }
        if let notice = bluetoothGuard.lastNotice {
            Text(notice)
        }

        Divider()

        Text("Recent HFP Drops")
        if monitor.recentEvents.isEmpty {
            Text("  none yet")
        } else {
            ForEach(monitor.recentEvents) { event in
                let tag = event.kind == .hfpAtLaunch ? " (at launch)" : ""
                Text("  \(EventLog.timeString(event.date))\(tag)  \(event.detail)")
            }
        }
        Button("Open Log") { NSWorkspace.shared.open(EventLog.url) }

        Divider()

        Button("Quit MicPin") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }

    /// symbol: the SF Symbol for the menu title. A device under a Keep Off guard shows its guard icon.
    private func devicePicker(
        _ title: String, symbol: String, devices: [AudioDevice], current: AudioDevice?,
        selection: AudioObjectID, select: @escaping @MainActor @Sendable (AudioObjectID) -> Void
    ) -> some View {
        Menu {
            // Wrapped rather than passing `select` itself: Swift 6.1 crashes emitting the
            // conversion thunk for the bare function value.
            Picker(title, selection: Binding(get: { selection }, set: { select($0) })) {
                ForEach(devices) { dev in
                    modeLabel(dev.isBluetooth ? "\(dev.name) (Bluetooth)" : dev.name, bluetoothGuard.mode(for: dev))
                        .tag(dev.id)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            Label("\(title): \(current?.name ?? "none")", systemImage: symbol)
        }
    }

    @ViewBuilder
    private func modeLabel(_ title: String, _ mode: GuardMode) -> some View {
        if let icon = ModeIcon.image(mode) {
            Label { Text(title) } icon: { Image(nsImage: icon) }
        } else {
            Text(title)
        }
    }

    private func guardLabel(_ dev: BluetoothAudioDevice) -> String {
        var tags: [String] = []
        if dev.isConnected { tags.append("connected") }
        if bluetoothGuard.setting(dev.address) == nil { tags.append("default") }
        if let loop = bluetoothGuard.loops[dev.address] {
            tags.append("reconnect loop, cutting every \(loop.intervalText)")
        }
        return tags.isEmpty ? dev.name : "\(dev.name) (\(tags.joined(separator: ", ")))"
    }

    private var statusLine: String {
        guard let out = monitor.defaultOutput else { return "No output device" }
        if monitor.isHFP { return "⚠︎ Headset mode (HFP, low quality)" }
        return out.isBluetooth ? "High quality (A2DP)" : "Not on Bluetooth output"
    }
}

/// `MicPin --dump` prints the current state and exits without changing anything.
enum Dump {
    @MainActor
    static func run() {
        let devices = AudioDevice.all()
        let inID = CA.get(CA.system, CA.address(kAudioHardwarePropertyDefaultInputDevice), default: AudioObjectID(0))
        let outID = CA.get(CA.system, CA.address(kAudioHardwarePropertyDefaultOutputDevice), default: AudioObjectID(0))
        print("devices:")
        for d in devices {
            var tags: [String] = []
            if d.id == inID { tags.append("default-in") }
            if d.id == outID { tags.append("default-out") }
            if d.isBluetooth { tags.append("bluetooth") }
            if d.isBuiltIn { tags.append("built-in") }
            if d.looksLikeHFP { tags.append("HFP") }
            print("  [\(d.id)] \(d.name)  in=\(d.inputChannels) out=\(d.outputChannels) \(Int(d.sampleRate))Hz  \(tags.joined(separator: ","))")
        }
        let out = devices.first { $0.id == outID }
        print("status: \(out?.looksLikeHFP == true ? "HFP" : (out?.isBluetooth == true ? "A2DP" : "not bluetooth"))")
        let users = MicUsage.currentUsers()
        print("mic users: \(users.isEmpty ? "none" : users.map { "\($0.label) [pid \($0.pid)]" }.joined(separator: ", "))")
    }
}
