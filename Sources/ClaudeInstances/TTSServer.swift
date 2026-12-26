import AppKit

/// Chạy server VieNeu-TTS trên máy bằng uv, chỉ dừng tiến trình do chính app mở.
@MainActor
final class TTSServer: ObservableObject {
    static let shared = TTSServer()

    enum State { case stopped, starting, running, runningElsewhere, stopping }

    @Published private(set) var state = State.stopped
    @Published private(set) var error: String?

    static let logFile = URL(fileURLWithPath: expandPath("~/Library/Logs/ClaudeInstances/tts-server.log"))

    private static let scriptName = "long-tieng-server.py"
    private static let defaultPort = 8765
    // App mở từ Finder không có PATH của shell.
    private static let toolFolders = ["/opt/homebrew/bin", "/usr/local/bin", expandPath("~/.local/bin"), expandPath("~/.cargo/bin")]

    private var process: Process?
    private var processPort: Int?
    private var isStopping = false
    private var isOnline = false
    private var timer: Timer?

    private init() {
        timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        refresh()
    }

    var statusText: String {
        switch state {
        case .stopped: tr(.ttsStopped)
        case .starting: tr(.ttsStarting)
        case .running: tr(.running)
        case .runningElsewhere: tr(.ttsRunningElsewhere)
        case .stopping: tr(.ttsStopping)
        }
    }

    func start() {
        guard state == .stopped else { return }
        do {
            guard let uv = Self.toolFolders.map({ $0 + "/uv" }).first(where: FileManager.default.isExecutableFile) else {
                error = tr(.errUvMissing)
                return
            }
            let script = try Self.scriptPath()
            let port = try Self.configuredPort()
            let process = Process()
            process.executableURL = URL(fileURLWithPath: uv)
            // Server tự nạp STT nếu không truyền --stt.
            process.arguments = ["run", script, "--port", String(port), "--stt", AppSettings.shared.loadSTT ? "turbo" : "none"]
            process.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
            var environment = ProcessInfo.processInfo.environment
            environment["PATH"] = (Self.toolFolders + [environment["PATH"] ?? "/usr/bin:/bin"]).joined(separator: ":")
            process.environment = environment
            let log = try Self.openLog()
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = log
            process.standardError = log
            process.terminationHandler = { [weak self] ended in
                let code = ended.terminationStatus
                Task { @MainActor in self?.processEnded(code: code) }
            }
            try process.run()
            self.process = process
            processPort = port
            error = nil
            updateState()
        } catch {
            NSLog("TTS server: %@", String(describing: error))
            self.error = error.localizedDescription
        }
    }

    func stop() {
        guard let process else { return }
        isStopping = true
        process.terminate()
        updateState()
    }

    private func processEnded(code: Int32) {
        if !isStopping {
            NSLog("TTS server exited with code %d", code)
            error = tr(.errTTSExited, String(code))
        }
        process = nil
        processPort = nil
        isStopping = false
        isOnline = false
        updateState()
        VoiceStore.shared.refresh()
        refresh()
    }

    private func refresh() {
        Task {
            let owner = process
            let online = await isResponding()
            guard owner === process else { return }
            let cameOnline = online && !isOnline
            isOnline = online
            updateState()
            if cameOnline {
                error = nil
                VoiceStore.shared.refresh()
            }
        }
    }

    private func isResponding() async -> Bool {
        guard let port = try? processPort ?? Self.configuredPort(),
              let url = URL(string: "http://127.0.0.1:\(port)/health") else { return false }
        let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 5)
        // Lỗi kết nối ở đây nghĩa là server chưa chạy.
        guard let (_, response) = try? await URLSession.shared.data(for: request) else { return false }
        return (response as? HTTPURLResponse)?.statusCode == 200
    }

    private func updateState() {
        let new: State = if process != nil {
            isStopping ? .stopping : isOnline ? .running : .starting
        } else {
            isOnline ? .runningElsewhere : .stopped
        }
        if state != new { state = new }
    }

    /// Server chỉ nghe trên 127.0.0.1, nên port trong Cài đặt chỉ dùng được khi địa chỉ là máy này.
    private static func configuredPort() throws -> Int {
        guard let address = URLComponents(string: try ReplyReaderHook.server()), address.scheme == "http",
              ["127.0.0.1", "localhost"].contains(address.host) else { return defaultPort }
        return address.port ?? defaultPort
    }

    /// Script đi kèm trong .app; khi chạy bằng `swift run` thì lấy từ thư mục Resources của repo.
    private static func scriptPath() throws -> String {
        if let bundled = Bundle.main.path(forResource: scriptName, ofType: nil) { return bundled }
        let local = FileManager.default.currentDirectoryPath + "/Resources/" + scriptName
        guard FileManager.default.fileExists(atPath: local) else {
            throw CocoaError(.fileNoSuchFile, userInfo: [NSFilePathErrorKey: local])
        }
        return local
    }

    private static func openLog() throws -> FileHandle {
        try FileManager.default.createDirectory(at: logFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: logFile)
        return try FileHandle(forWritingTo: logFile)
    }
}
