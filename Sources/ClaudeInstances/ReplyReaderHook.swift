import Foundation

/// Hook reply-reader trong `~/.claude`: ba mục trong settings.json và các file cờ của reader.py (OFF: tắt đọc, YIELD: dừng khi phiên khác đọc).
enum ReplyReaderHook {
    enum Failure: Error { case scriptMissing, settingsUnreadable, invalidServer, serverNotReady }

    static let folder = URL(fileURLWithPath: expandPath("~/.claude/hooks/reply-reader"))
    private static let script = folder.appendingPathComponent("reader.py")
    private static let offFlag = folder.appendingPathComponent("OFF")
    private static let yieldFlag = folder.appendingPathComponent("YIELD")
    private static let configFile = folder.appendingPathComponent("config.json")
    private static let settingsFile = URL(fileURLWithPath: expandPath("~/.claude/settings.json")).resolvingSymlinksInPath()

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
        return try missingEntries(in: readSettings()).isEmpty
    }

    static func enable() throws {
        guard FileManager.default.fileExists(atPath: script.path) else { throw Failure.scriptMissing }
        try installMissingEntries()
        try set(offFlag, to: false)
    }

    static func disable() throws {
        guard FileManager.default.fileExists(atPath: folder.path) else { return }
        try set(offFlag, to: true)
    }

    static var yieldsToOtherSessions: Bool { FileManager.default.fileExists(atPath: yieldFlag.path) }

    static func setYieldsToOtherSessions(_ yields: Bool) throws {
        try set(yieldFlag, to: yields)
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

    private static func installMissingEntries() throws {
        var settings = try readSettings()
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
            try Data(contentsOf: settingsFile).write(to: folder.appendingPathComponent("settings-before-hooks.json"), options: .atomic)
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

    private static func readSettings() throws -> [String: Any] {
        guard FileManager.default.fileExists(atPath: settingsFile.path) else { return [:] }
        let data = try Data(contentsOf: settingsFile)
        guard let settings = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw Failure.settingsUnreadable
        }
        return settings
    }
}
