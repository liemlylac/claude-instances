import Foundation

/// Hook doc-tra-loi trong `~/.claude`: ba mục trong settings.json và các file cờ của doc.py (TAT: tắt đọc, NHUONG: dừng khi phiên khác đọc).
enum ReplyReaderHook {
    enum Failure: Error { case scriptMissing, settingsUnreadable }

    static let folder = URL(fileURLWithPath: expandPath("~/.claude/hooks/doc-tra-loi"))
    private static let script = folder.appendingPathComponent("doc.py")
    private static let offFlag = folder.appendingPathComponent("TAT")
    private static let yieldFlag = folder.appendingPathComponent("NHUONG")
    private static let settingsFile = URL(fileURLWithPath: expandPath("~/.claude/settings.json")).resolvingSymlinksInPath()

    private struct Entry {
        let event: String, action: String, timeout: Int, isAsync: Bool

        var settingsValue: [String: Any] {
            var hook: [String: Any] = [
                "type": "command",
                "command": "/usr/bin/python3 \"$HOME/.claude/hooks/doc-tra-loi/doc.py\" \(action)",
                "timeout": timeout,
            ]
            if isAsync { hook["async"] = true }
            return ["hooks": [hook]]
        }

        func isInstalled(in groups: [[String: Any]]) -> Bool {
            groups.flatMap { $0["hooks"] as? [[String: Any]] ?? [] }.contains {
                let command = $0["command"] as? String ?? ""
                return command.contains("doc-tra-loi/doc.py") && command.hasSuffix(" \(action)")
            }
        }
    }

    private static let entries = [
        Entry(event: "MessageDisplay", action: "hien", timeout: 10, isAsync: true),
        Entry(event: "Stop", action: "xong", timeout: 10, isAsync: true),
        Entry(event: "UserPromptSubmit", action: "ngat", timeout: 5, isAsync: false),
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
            try Data(contentsOf: settingsFile).write(to: folder.appendingPathComponent("settings-truoc-khi-gan-hook.json"), options: .atomic)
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
