import Foundation

/// Tốc độ đọc chung và tốc độ riêng của từng profile. Tên trường phải khớp với speed_of_profile() trong reader.py.
struct ReadingSpeed: Codable, Equatable {
    static let normal = 1.0
    static let choices = [1.05, 1.1, 1.15, 1.2, 1.25, 1.3, 1.4, 1.5]

    var enabled = true
    var speed = 1.15
    var profileSpeeds: [String: Double] = [:]

    var global: Double { enabled ? speed : Self.normal }

    func value(for key: String) -> Double { profileSpeeds[key] ?? global }
}

extension ReadingSpeed {
    private enum OldKeys: String, CodingKey { case normalSpeedProfiles }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try values.decode(Bool.self, forKey: .enabled)
        speed = try values.decode(Double.self, forKey: .speed)
        if let own = try values.decodeIfPresent([String: Double].self, forKey: .profileSpeeds) {
            profileSpeeds = own
        } else {
            let old = try decoder.container(keyedBy: OldKeys.self)
                .decodeIfPresent([String].self, forKey: .normalSpeedProfiles) ?? []
            profileSpeeds = Dictionary(old.map { ($0, Self.normal) }, uniquingKeysWith: { first, _ in first })
        }
    }
}

/// Cách đọc khi nhiều phiên cùng trả lời. Tên trường và giá trị phải khớp với queue_setting() trong reader.py.
struct ReadingQueue: Codable, Equatable {
    enum WhenOthersSpeak: String, Codable, CaseIterable { case wait, stop, overlap }

    var whenOthersSpeak = WhenOthersSpeak.wait
    var announcesProfile = true
}

/// Hook reply-reader trong `~/.claude`: ba mục trong settings.json và file cờ OFF (tắt đọc) của reader.py.
enum ReplyReaderHook {
    enum Failure: Error { case scriptMissing, settingsUnreadable, invalidServer, serverNotReady }

    static let folder = URL(fileURLWithPath: expandPath("~/.claude/hooks/reply-reader"))
    private static let script = folder.appendingPathComponent("reader.py")
    private static let offFlag = folder.appendingPathComponent("OFF")
    private static let configFile = folder.appendingPathComponent("config.json")
    private static let queueFile = folder.appendingPathComponent("queue.json")
    private static let speedFile = folder.appendingPathComponent("speed.json")
    private static let sharedSettings = settingsFile(in: ClaudeCodeData.sharedFolder)

    private struct Entry {
        let event: String, action: String, timeout: Int, isAsync: Bool

        var settingsValue: [String: Any] {
            var hook: [String: Any] = [
                "type": "command",
                "command": "/usr/bin/python3 \"$HOME/.claude/hooks/reply-reader/reader.py\" \(action)",
                "timeout": timeout,
            ]
            if isAsync { hook["async"] = true }
            return ["hooks": [hook]]
        }

        func isInstalled(in groups: [[String: Any]]) -> Bool {
            groups.flatMap { $0["hooks"] as? [[String: Any]] ?? [] }.contains {
                let command = $0["command"] as? String ?? ""
                return command.contains("reply-reader/reader.py") && command.hasSuffix(" \(action)")
            }
        }
    }

    private static let entries = [
        Entry(event: "MessageDisplay", action: "display", timeout: 10, isAsync: true),
        Entry(event: "Stop", action: "finish", timeout: 10, isAsync: true),
        Entry(event: "UserPromptSubmit", action: "interrupt", timeout: 5, isAsync: false),
    ]

    static func isEnabled() throws -> Bool {
        let fm = FileManager.default
        guard fm.fileExists(atPath: script.path), !fm.fileExists(atPath: offFlag.path) else { return false }
        return try missingEntries(in: readSettings(sharedSettings)).isEmpty
    }

    /// `profileFolders`: thư mục Claude Code riêng của các profile đã tách khỏi `~/.claude`.
    static func enable(profileFolders: [URL]) throws {
        guard FileManager.default.fileExists(atPath: script.path) else { throw Failure.scriptMissing }
        try installMissingEntries(in: sharedSettings, backup: folder.appendingPathComponent("settings-before-hooks.json"))
        for profile in profileFolders {
            try installMissingEntries(in: settingsFile(in: profile), backup: profile.appendingPathComponent("settings-before-hooks.json"))
        }
        try set(offFlag, to: false)
    }

    static func disable() throws {
        guard FileManager.default.fileExists(atPath: folder.path) else { return }
        try set(offFlag, to: true)
    }

    // MARK: Tắt đọc riêng từng profile

    /// Phải khớp với LANES trong reader.py.
    private static let lanes = folder.appendingPathComponent("lanes")

    /// Phải khớp với PROFILE_OFF trong reader.py.
    private static func offFlag(of key: String) -> URL {
        lanes.appendingPathComponent(key).appendingPathComponent("OFF")
    }

    static func mutedProfiles() throws -> Set<String> {
        guard FileManager.default.fileExists(atPath: lanes.path) else { return [] }
        return Set(try FileManager.default.contentsOfDirectory(atPath: lanes.path)
            .filter { FileManager.default.fileExists(atPath: offFlag(of: $0).path) })
    }

    static func setMuted(_ isMuted: Bool, profile key: String) throws {
        let flag = offFlag(of: key)
        guard isMuted else { return try set(flag, to: false) }
        let lane = flag.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: lane, withIntermediateDirectories: true)
        try set(flag, to: true)
        // Giờ sửa của stopped-at làm trình đọc bỏ các tin đang đọc và đang chờ của profile này.
        try Data().write(to: lane.appendingPathComponent("stopped-at"))
    }

    /// Phải khớp với PAUSED trong reader.py; trình đọc tự xoá file khi đọc xong hoặc bị dừng.
    static func setPaused(_ isPaused: Bool, session: String) throws {
        let paused = folder.appendingPathComponent("paused")
        try FileManager.default.createDirectory(at: paused, withIntermediateDirectories: true)
        try set(paused.appendingPathComponent(session), to: isPaused)
    }

    // MARK: Hàng đợi

    static func readingQueue() throws -> ReadingQueue {
        guard FileManager.default.fileExists(atPath: queueFile.path) else { return ReadingQueue() }
        return try JSONDecoder().decode(ReadingQueue.self, from: Data(contentsOf: queueFile))
    }

    static func setReadingQueue(_ queue: ReadingQueue) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(queue).write(to: queueFile, options: .atomic)
    }

    // MARK: Tốc độ đọc

    static func readingSpeed() throws -> ReadingSpeed {
        guard FileManager.default.fileExists(atPath: speedFile.path) else { return ReadingSpeed() }
        return try JSONDecoder().decode(ReadingSpeed.self, from: Data(contentsOf: speedFile))
    }

    static func setReadingSpeed(_ speed: ReadingSpeed) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(speed).write(to: speedFile, options: .atomic)
    }

    // MARK: Địa chỉ server giọng đọc

    /// Phải khớp với DEFAULT_SERVER trong reader.py.
    static let defaultServer = "http://127.0.0.1:8765"

    static func server() throws -> String {
        try readConfig()["server"] ?? defaultServer
    }

    static func setServer(_ address: String) throws {
        let server = try normalizedServer(address)
        let config = server == defaultServer ? [:] : ["server": server]
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(config).write(to: configFile, options: .atomic)
    }

    /// "localhost:9000/" → "http://localhost:9000"
    static func normalizedServer(_ address: String) throws -> String {
        var text = address.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.contains("://") { text = "http://" + text }
        while text.hasSuffix("/") { text.removeLast() }
        guard let parts = URLComponents(string: text), ["http", "https"].contains(parts.scheme?.lowercased()),
              let host = parts.host, !host.isEmpty, parts.port.map({ (1...65535).contains($0) }) ?? true,
              parts.path.isEmpty, parts.query == nil, parts.fragment == nil, parts.user == nil,
              let url = parts.url else { throw Failure.invalidServer }
        return url.absoluteString
    }

    private static func readConfig() throws -> [String: String] {
        guard FileManager.default.fileExists(atPath: configFile.path) else { return [:] }
        return try JSONDecoder().decode([String: String].self, from: Data(contentsOf: configFile))
    }

    private static func set(_ flag: URL, to isOn: Bool) throws {
        if isOn {
            try Data().write(to: flag)
        } else if FileManager.default.fileExists(atPath: flag.path) {
            try FileManager.default.removeItem(at: flag)
        }
    }

    private static func settingsFile(in folder: URL) -> URL {
        folder.appendingPathComponent("settings.json").resolvingSymlinksInPath()
    }

    private static func installMissingEntries(in settingsFile: URL, backup: URL) throws {
        var settings = try readSettings(settingsFile)
        let missing = try missingEntries(in: settings)
        guard !missing.isEmpty else { return }

        var hooks = settings["hooks"] as? [String: Any] ?? [:]
        for entry in missing {
            hooks[entry.event] = (hooks[entry.event] as? [[String: Any]] ?? []) + [entry.settingsValue]
        }
        settings["hooks"] = hooks

        let output = try JSONSerialization.data(withJSONObject: settings,
                                                options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        if FileManager.default.fileExists(atPath: settingsFile.path) {
            try Data(contentsOf: settingsFile).write(to: backup, options: .atomic)
        }
        try output.write(to: settingsFile, options: .atomic)
    }

    private static func missingEntries(in settings: [String: Any]) throws -> [Entry] {
        guard let value = settings["hooks"] else { return entries }
        guard let hooks = value as? [String: Any] else { throw Failure.settingsUnreadable }
        return try entries.filter { entry in
            guard let value = hooks[entry.event] else { return true }
            guard let groups = value as? [[String: Any]] else { throw Failure.settingsUnreadable }
            return !entry.isInstalled(in: groups)
        }
    }

    private static func readSettings(_ settingsFile: URL) throws -> [String: Any] {
        guard FileManager.default.fileExists(atPath: settingsFile.path) else { return [:] }
        let data = try Data(contentsOf: settingsFile)
        guard let settings = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw Failure.settingsUnreadable
        }
        return settings
    }
}
