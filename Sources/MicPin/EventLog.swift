import Foundation

struct PinEvent: Identifiable, Sendable {
    enum Kind: String, Sendable {
        case hfp = "HFP"
        case hfpAtLaunch = "HFP-AT-LAUNCH"
        case inputRestored = "INPUT-RESTORED"
        case outputRestored = "OUTPUT-RESTORED"
        case bluetoothBlocked = "BT-BLOCKED"
        case bluetoothLoop = "BT-LOOP"
        case bluetoothLoopEnded = "BT-LOOP-END"
    }

    let id = UUID()
    let date: Date
    let kind: Kind
    let device: String
    let detail: String

    var isHFP: Bool { kind == .hfp || kind == .hfpAtLaunch }
}

/// Tab-separated lines: date, kind, device, detail.
enum EventLog {
    static let url = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/MicPin.log")

    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f
    }()

    static func append(_ e: PinEvent) {
        let line = [formatter.string(from: e.date), e.kind.rawValue, e.device, e.detail]
            .map { $0.replacingOccurrences(of: "\t", with: " ").replacingOccurrences(of: "\n", with: " ") }
            .joined(separator: "\t") + "\n"
        let data = Data(line.utf8)
        try? FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
        } else {
            try? data.write(to: url)
        }
    }

    static func loadRecentHFP(limit: Int) -> [PinEvent] {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return text.split(separator: "\n").suffix(200).reversed().compactMap { line -> PinEvent? in
            let cols = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard cols.count >= 4, let date = formatter.date(from: cols[0]),
                let kind = PinEvent.Kind(rawValue: cols[1])
            else { return nil }
            return PinEvent(date: date, kind: kind, device: cols[2], detail: cols[3])
        }.filter(\.isHFP).prefix(limit).map { $0 }
    }

    static func timeString(_ date: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = Calendar.current.isDateInToday(date) ? "HH:mm:ss" : "M/d HH:mm"
        return f.string(from: date)
    }
}
