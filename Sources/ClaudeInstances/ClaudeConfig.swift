import Foundation

/// Claude Desktop's own preferences in `<data dir>/claude_desktop_config.json`.
enum ClaudeConfig {
    private static let fileName = "claude_desktop_config.json"

    static func setMenuBarEnabled(_ enabled: Bool, dataDir: String) {
        setPreference("menuBarEnabled", to: enabled, dataDir: dataDir)
    }

    private static func setPreference(_ key: String, to value: Bool, dataDir: String) {
        let url = URL(fileURLWithPath: dataDir).appendingPathComponent(fileName)

        var root: [String: Any] = [:]
        if let data = try? Data(contentsOf: url) {
            // Never overwrite a file we cannot parse: it holds the user's MCP servers.
            guard let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
            root = parsed
        } else if !FileManager.default.fileExists(atPath: dataDir) {
            return
        }

        var prefs = root["preferences"] as? [String: Any] ?? [:]
        if prefs[key] as? Bool == value { return }
        prefs[key] = value
        root["preferences"] = prefs

        guard let out = try? JSONSerialization.data(withJSONObject: root,
                                                    options: [.prettyPrinted, .withoutEscapingSlashes]) else { return }
        try? out.write(to: url, options: .atomic)
    }
}
