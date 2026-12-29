import Foundation

/// Chuyển dữ liệu của một profile vào Thùng rác, gồm cả phần nằm ngoài thư mục của profile.
struct ProfileCleanup {
    enum Failure: LocalizedError {
        case unreadableRecords([URL])
        case notMoved([String])

        var errorDescription: String? {
            switch self {
            case .unreadableRecords(let files): files.map(\.path).joined(separator: ", ")
            case .notMoved(let reasons): reasons.joined(separator: "; ")
            }
        }
    }

    /// Dữ liệu phụ theo phiên trong `~/.claude`, mỗi phiên một mục mang tên ID của phiên.
    private static let foldersPerSession = ["file-history", "tasks", "session-env"]
    /// Electron luôn tạo file này trong thư mục dữ liệu.
    private static let electronMarker = "Local State"

    let profileFolder: URL
    let otherDataFolders: [URL]
    /// nil khi hook không có dữ liệu riêng cho profile này.
    let readerKey: String?
    var sharedFolder = ClaudeCodeData.sharedFolder
    var readerFolder = URL(fileURLWithPath: expandPath("~/.claude/hooks/reply-reader"))
    var cacheFolder = URL(fileURLWithPath: expandPath("~/Library/Caches/claude-cli-nodejs"))
    var home = URL(fileURLWithPath: NSHomeDirectory())
    var moveToTrash: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }

    private var fm: FileManager { .default }

    var folderExists: Bool { fm.fileExists(atPath: profileFolder.path) }

    /// Thư mục do người dùng tự chọn, nên có thể chứa cả dữ liệu khác.
    var isFolderSafeToTrash: Bool {
        let folder = profileFolder.resolvingSymlinksInPath().path
        let mustStay = ([home, sharedFolder] + otherDataFolders).map { $0.resolvingSymlinksInPath().path }
        return fm.fileExists(atPath: profileFolder.appendingPathComponent(Self.electronMarker).path)
            && !mustStay.contains { ($0 + "/").hasPrefix(folder + "/") }
    }

    /// Phải gọi trước `trashFolder()`, vì ID các phiên nằm trong thư mục của profile.
    func leftoversOutsideFolder() throws -> [URL] {
        let own = try ClaudeCodeData.sessionRecords(in: profileFolder)
        let others = try otherDataFolders.map(ClaudeCodeData.sessionRecords(in:))
        let unreadable = own.unreadable + others.flatMap(\.unreadable)
        guard unreadable.isEmpty else { throw Failure.unreadableRecords(unreadable) }

        let ids = own.ids.subtracting(others.flatMap(\.ids)).filter { UUID(uuidString: $0) != nil }
        var found = try projectLeftovers(of: ids)
        for id in ids {
            found += Self.foldersPerSession.map { sharedFolder.appendingPathComponent($0).appendingPathComponent(id) }
            found += ["seen", "turns"].map { readerFolder.appendingPathComponent($0).appendingPathComponent(id) }
        }
        if let readerKey { found.append(readerFolder.appendingPathComponent("lanes").appendingPathComponent(readerKey)) }
        return found.filter { fm.fileExists(atPath: $0.path) }
    }

    func trashFolder() throws { try moveToTrash(profileFolder) }

    func trash(_ leftovers: [URL]) throws {
        var reasons: [String] = []
        for item in leftovers {
            do { try moveToTrash(item) } catch {
                NSLog("Move to Trash: %@: %@", item.path, String(describing: error))
                reasons.append(error.localizedDescription)
            }
        }
        guard reasons.isEmpty else { throw Failure.notMoved(reasons) }
    }

    // MARK: Project

    private func projectLeftovers(of ids: Set<String>) throws -> [URL] {
        var found: [URL] = []
        var ownProjects = Set(try contents(of: profileFolder.appendingPathComponent(".claude/projects"))
            .map(\.lastPathComponent).filter(isInsideProfileFolder))
        for project in try contents(of: sharedFolder.appendingPathComponent("projects")) {
            let items = try contents(of: project)
            let sessions = items.filter { ids.contains($0.deletingPathExtension().lastPathComponent) }
            guard !sessions.isEmpty else { continue }
            let rest = items.filter { !sessions.contains($0) }
            if isInsideProfileFolder(project.lastPathComponent), try rest.allSatisfy(isEmptyFolder) {
                found.append(project)
                ownProjects.insert(project.lastPathComponent)
            } else {
                found += sessions
            }
        }
        return found + ownProjects.map(cacheFolder.appendingPathComponent)
    }

    /// Claude Code đặt tên thư mục project bằng đường dẫn, thay mọi ký tự ngoài chữ và số ASCII bằng "-".
    private func isInsideProfileFolder(_ project: String) -> Bool {
        let encoded = String(profileFolder.path.utf16.map { unit -> Character in
            guard let scalar = Unicode.Scalar(unit), scalar.isASCII else { return "-" }
            let character = Character(scalar)
            return character.isLetter || character.isNumber ? character : "-"
        })
        return project == encoded || project.hasPrefix(encoded + "-")
    }

    private func isEmptyFolder(_ url: URL) throws -> Bool {
        var isFolder: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isFolder), isFolder.boolValue else { return false }
        return try fm.contentsOfDirectory(atPath: url.path).isEmpty
    }

    private func contents(of folder: URL) throws -> [URL] {
        var isFolder: ObjCBool = false
        guard fm.fileExists(atPath: folder.path, isDirectory: &isFolder), isFolder.boolValue else { return [] }
        return try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
    }
}
