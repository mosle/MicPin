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

    init() {
        let monitor = AudioMonitor()
        let loginItem = LoginItem()
        monitor.start()
        loginItem.applyDefaultOnFirstRun()
        _monitor = State(initialValue: monitor)
        _loginItem = State(initialValue: loginItem)
    }

    var body: some Scene {
        MenuBarExtra {
            MenuContent(monitor: monitor, loginItem: loginItem)
        } label: {
            Image(nsImage: StatusBadge.image(badgeState))
                .accessibilityLabel(accessibilityLabel)
        }
        .menuBarExtraStyle(.menu)
    }

    private var accessibilityLabel: String {
        switch badgeState {
        case .stereo: "MicPin: stereo"
        case .mono: "MicPin: mono (HFP)"
        case .notBluetooth: "MicPin: not Bluetooth output"
        }
    }

    private var badgeState: StatusBadge.State {
        if monitor.isHFP { return .mono }
        return monitor.defaultOutput?.isBluetooth == true ? .stereo : .notBluetooth
    }
}

struct MenuContent: View {
    let monitor: AudioMonitor
    let loginItem: LoginItem

    var body: some View {
        Text(statusLine)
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

        devicePicker("Input", devices: monitor.inputDevices, current: monitor.defaultInput,
                     selection: monitor.defaultInputID, select: monitor.selectInput)
        devicePicker("Output", devices: monitor.outputDevices, current: monitor.defaultOutput,
                     selection: monitor.defaultOutputID, select: monitor.selectOutput)

        Divider()

        Toggle("Pin Input to Built-in Mic", isOn: Binding(
            get: { monitor.pinInput },
            set: { monitor.pinInput = $0 }
        ))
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

    private func devicePicker(
        _ title: String, devices: [AudioDevice], current: AudioDevice?,
        selection: AudioObjectID, select: @escaping @MainActor @Sendable (AudioObjectID) -> Void
    ) -> some View {
        Menu("\(title): \(current?.name ?? "none")") {
            Picker(title, selection: Binding(get: { selection }, set: select)) {
                ForEach(devices) { dev in
                    Text(dev.isBluetooth ? "\(dev.name) (Bluetooth)" : dev.name).tag(dev.id)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        }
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
