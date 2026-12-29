import Foundation

/// Dữ liệu Claude Code riêng của một profile (`CLAUDE_CONFIG_DIR`). Nếu không tách, mọi profile dùng chung `~/.claude`
/// và xoá phiên ở profile này sẽ xoá luôn nội dung của phiên đó ở profile khác.
struct ClaudeCodeData {
    static let environmentKey = "CLAUDE_CONFIG_DIR"
    static let sharedFolder = URL(fileURLWithPath: expandPath("~/.claude"))
    static let sharedState = URL(fileURLWithPath: expandPath("~/.claude.json"))

    private static let copiedSettings = ["settings.json", "CLAUDE.md", "keybindings.json", "rules", "agents", "commands",
                                         "output-styles", "scheduled-tasks", "skills", "plugins"]
    /// Thuộc tài khoản đang đăng nhập (`synced`) hoặc là rác, Claude tự tạo lại.
    private static let skippedInside = ["synced", ".trash"]
    private static let copiedStateKeys = ["mcpServers", "projects", "hasCompletedOnboarding", "lastOnboardingVersion", "theme"]
    private static let pluginIndexes = ["plugins/installed_plugins.json", "plugins/known_marketplaces.json"]
    private static let foldersPerSession = ["file-history", "tasks"]

    let profileFolder: URL
    var source = Self.sharedFolder
    var sourceState = Self.sharedState

    var folder: URL { profileFolder.appendingPathComponent(".claude") }
    var isPrepared: Bool { fm.fileExists(atPath: folder.path) }

    private var fm: FileManager { .default }
    private var sessionRecords: URL { profileFolder.appendingPathComponent("claude-code-sessions") }

    /// Chỉ gọi khi instance của profile không chạy.
    func prepare() throws {
        if !isPrepared {
            let partial = profileFolder.appendingPathComponent(".claude.partial")
            if fm.fileExists(atPath: partial.path) { try fm.removeItem(at: partial) }
            try fm.createDirectory(at: partial, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try copySettings(to: partial)
            try copyState(to: partial)
            try copySessions(try sessionIDs(), to: partial)
            try fm.moveItem(at: partial, to: folder)
        }
        try repointScheduledTasks()
    }

    // MARK: Cài đặt

    private func copySettings(to target: URL) throws {
        for name in Self.copiedSettings {
            let item = source.appendingPathComponent(name).resolvingSymlinksInPath()
            guard fm.fileExists(atPath: item.path) else { continue }
            let copy = target.appendingPathComponent(name)
            try fm.copyItem(at: item, to: copy)
            for skipped in Self.skippedInside {
                let extra = copy.appendingPathComponent(skipped)
                if fm.fileExists(atPath: extra.path) { try fm.removeItem(at: extra) }
            }
        }
        for index in Self.pluginIndexes {
            try replacePaths(under: "plugins", in: target.appendingPathComponent(index))
        }
    }

    private func copyState(to target: URL) throws {
        guard fm.fileExists(atPath: sourceState.path) else { return }
        guard let state = try JSONSerialization.jsonObject(with: Data(contentsOf: sourceState)) as? [String: Any] else {
            throw CocoaError(.fileReadCorruptFile, userInfo: [NSFilePathErrorKey: sourceState.path])
        }
        let kept = state.filter { Self.copiedStateKeys.contains($0.key) }
        let file = target.appendingPathComponent(".claude.json")
        try JSONSerialization.data(withJSONObject: kept, options: [.prettyPrinted, .withoutEscapingSlashes]).write(to: file)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }

    // MARK: Phiên

    /// ID transcript của mọi phiên profile đang giữ, kể cả các ID cũ của cùng một phiên.
    private func sessionIDs() throws -> Set<String> {
        let records = try Self.sessionRecords(in: profileFolder)
        for file in records.unreadable {
            NSLog("Unreadable session record, its conversation stays in %@: %@", source.path, file.path)
        }
        return records.ids
    }

    static func sessionRecords(in dataFolder: URL) throws -> (ids: Set<String>, unreadable: [URL]) {
        let data = ClaudeCodeData(profileFolder: dataFolder)
        var ids: Set<String> = []
        var unreadable: [URL] = []
        for file in try data.files(in: data.sessionRecords) where file.lastPathComponent.hasPrefix("local_") && file.pathExtension == "json" {
            guard let record = try? JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any] else {
                unreadable.append(file)
                continue
            }
            for (key, value) in record where key.lowercased().contains("clisessionid") {
                if let id = value as? String { ids.insert(id) }
                if let several = value as? [String] { ids.formUnion(several) }
            }
        }
        return (ids, unreadable)
    }

    private func copySessions(_ ids: Set<String>, to target: URL) throws {
        let projects = source.appendingPathComponent("projects")
        for project in try contents(of: projects) {
            let items = try contents(of: project).filter { ids.contains($0.deletingPathExtension().lastPathComponent) }
            guard !items.isEmpty else { continue }
            let copy = target.appendingPathComponent("projects").appendingPathComponent(project.lastPathComponent)
            try fm.createDirectory(at: copy, withIntermediateDirectories: true)
            let memory = project.appendingPathComponent("memory")
            for item in items + (fm.fileExists(atPath: memory.path) ? [memory] : []) {
                try fm.copyItem(at: item, to: copy.appendingPathComponent(item.lastPathComponent))
            }
        }
        for name in Self.foldersPerSession {
            let items = try contents(of: source.appendingPathComponent(name)).filter { ids.contains($0.lastPathComponent) }
            guard !items.isEmpty else { continue }
            let copy = target.appendingPathComponent(name)
            try fm.createDirectory(at: copy, withIntermediateDirectories: true)
            for item in items { try fm.copyItem(at: item, to: copy.appendingPathComponent(item.lastPathComponent)) }
        }
    }

    /// Claude Desktop lưu đường dẫn tuyệt đối tới file của từng tác vụ hẹn giờ.
    private func repointScheduledTasks() throws {
        for file in try files(in: sessionRecords) where file.lastPathComponent == "scheduled-tasks.json" {
            try replacePaths(under: "scheduled-tasks", in: file)
        }
    }

    // MARK: File

    private func replacePaths(under name: String, in file: URL) throws {
        guard fm.fileExists(atPath: file.path) else { return }
        let text = try String(contentsOf: file, encoding: .utf8)
        let replaced = text.replacingOccurrences(of: "\"\(source.path)/\(name)/", with: "\"\(folder.path)/\(name)/")
        if replaced != text { try replaced.write(to: file, atomically: true, encoding: .utf8) }
    }

    private func contents(of folder: URL) throws -> [URL] {
        var isFolder: ObjCBool = false
        guard fm.fileExists(atPath: folder.path, isDirectory: &isFolder), isFolder.boolValue else { return [] }
        return try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
    }

    /// `claude-code-sessions/<tài khoản>/<tổ chức>/<file>`
    private func files(in root: URL) throws -> [URL] {
        try contents(of: root).flatMap(contents(of:)).flatMap(contents(of:))
    }
}
