import AppKit
import AVFoundation

struct Voice: Decodable, Identifiable, Hashable {
    let id: String
    let description: String
}

/// Giọng đọc của từng profile, dùng chung file `voices.json` với hook reply-reader.
@MainActor
final class VoiceStore: ObservableObject {
    static let shared = VoiceStore()

    enum Preview: Equatable {
        case loading(String), playing(String)
    }

    @Published private(set) var available: [Voice] = []
    @Published private(set) var assigned: [String: String] = [:]
    @Published private(set) var isReadingEnabled = false
    @Published private(set) var readingQueue = ReadingQueue()
    @Published private(set) var readingSpeed = ReadingSpeed()
    @Published private(set) var isServerOnline = false
    @Published private(set) var server = ReplyReaderHook.defaultServer
    @Published private(set) var serverError: String?
    @Published private(set) var preview: Preview?
    @Published private(set) var previewError: String?
    @Published private(set) var readingError: String?

    var canChooseVoice: Bool { isReadingEnabled && isServerOnline }

    // Phải khớp với DEFAULT_PROFILE và INSTANCE trong reader.py.
    private static let defaultKey = "default"
    private static let instancePattern = #"/\.claude-instances/([^/]+)/"#

    private let file = ReplyReaderHook.folder.appendingPathComponent("voices.json")
    private var observer: NSObjectProtocol?
    private var timer: Timer?
    private var previewTask: Task<Void, Never>?
    private var player: AVAudioPlayer?

    private init() {
        observer = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification,
                                                          object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        timer = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isReadingEnabled else { return }
                Task { await self.loadVoices() }
            }
        }
        refresh()
    }

    var defaultVoice: String? { assigned[Self.defaultKey] }

    /// nil khi hook không phân biệt được profile này với Default (thư mục nằm ngoài ~/.claude-instances).
    func key(for p: Profile) -> String? {
        if p.isDefault { return Self.defaultKey }
        let dir = p.dataDir + "/"
        guard let regex = try? NSRegularExpression(pattern: Self.instancePattern),
              let match = regex.firstMatch(in: dir, range: NSRange(dir.startIndex..., in: dir)),
              let range = Range(match.range(at: 1), in: dir) else { return nil }
        return String(dir[range])
    }

    // MARK: Bật/tắt đọc phản hồi

    func setReadingEnabled(_ enabled: Bool) {
        do {
            if enabled {
                let separated = ProfileStore.shared.profiles.compactMap(\.claudeCodeData).filter(\.isPrepared)
                try ReplyReaderHook.enable(profileFolders: separated.map(\.folder))
            } else {
                try ReplyReaderHook.disable()
                stopPreview()
            }
            readingError = nil
        } catch {
            NSLog("Reply reader hook: %@", String(describing: error))
            readingError = describe(error)
        }
        refresh(keepingError: true)
    }

    func setWhenOthersSpeak(_ choice: ReadingQueue.WhenOthersSpeak) {
        updateQueue { $0.whenOthersSpeak = choice }
    }

    func setAnnouncesProfile(_ announces: Bool) {
        updateQueue { $0.announcesProfile = announces }
    }

    private func updateQueue(_ change: (inout ReadingQueue) -> Void) {
        var queue = readingQueue
        change(&queue)
        do {
            try ReplyReaderHook.setReadingQueue(queue)
            readingQueue = queue
        } catch {
            report(error, as: .errQueueFile)
        }
    }

    private func loadQueue() {
        do {
            readingQueue = try ReplyReaderHook.readingQueue()
        } catch {
            report(error, as: .errQueueFile)
        }
    }

    func setFasterReading(_ enabled: Bool) {
        updateSpeed { $0.enabled = enabled }
    }

    func setSpeed(_ speed: Double) {
        updateSpeed { $0.speed = speed }
    }

    /// `speed` nil: bỏ tốc độ riêng, đọc theo tốc độ chung.
    func setSpeed(_ speed: Double?, for key: String) {
        updateSpeed { $0.profileSpeeds[key] = speed }
    }

    private func updateSpeed(_ change: (inout ReadingSpeed) -> Void) {
        var speed = readingSpeed
        change(&speed)
        do {
            try ReplyReaderHook.setReadingSpeed(speed)
            readingSpeed = speed
        } catch {
            report(error, as: .errSpeedFile)
        }
    }

    private func loadSpeed() {
        do {
            readingSpeed = try ReplyReaderHook.readingSpeed()
        } catch {
            report(error, as: .errSpeedFile)
        }
    }

    func setServer(_ address: String) {
        do {
            try ReplyReaderHook.setServer(address)
            stopPreview()
            setServerOnline(false)
            loadServer()
            Task { await loadVoices() }
        } catch {
            NSLog("Voice server address: %@", String(describing: error))
            serverError = describe(error)
        }
    }

    private func loadServer() {
        do {
            server = try ReplyReaderHook.server()
            serverError = nil
        } catch {
            NSLog("Voice server address: %@", String(describing: error))
            server = ReplyReaderHook.defaultServer
            serverError = describe(error)
        }
    }

    private func endpoint(_ path: String, on address: String? = nil) throws -> URL {
        guard let url = URL(string: "\(address ?? server)/\(path)") else { throw ReplyReaderHook.Failure.invalidServer }
        return url
    }

    func describe(_ error: Error) -> String {
        switch error {
        case ReplyReaderHook.Failure.scriptMissing: tr(.errReadScriptMissing)
        case ReplyReaderHook.Failure.settingsUnreadable: tr(.errReadSettings)
        case ReplyReaderHook.Failure.invalidServer: tr(.errVoiceServer)
        case ReplyReaderHook.Failure.serverNotReady: tr(.errServerNotReady)
        case is DecodingError: tr(.errNotVoiceServer)
        default: error.localizedDescription
        }
    }

    func refresh(keepingError: Bool = false) {
        do {
            isReadingEnabled = try ReplyReaderHook.isEnabled()
            if !keepingError { readingError = nil }
        } catch {
            NSLog("Reply reader hook: %@", String(describing: error))
            isReadingEnabled = false
            readingError = describe(error)
        }
        guard isReadingEnabled else { return }
        loadServer()
        loadSpeed()
        loadQueue()
        do {
            assigned = try readFile()
        } catch {
            report(error, as: .errVoiceFile)
        }
        Task { await loadVoices() }
    }

    // MARK: Giọng của từng profile

    /// `voice` nil: bỏ giọng riêng, hook sẽ dùng giọng của Default.
    func assign(_ voice: String?, to key: String) {
        do {
            var voices = try readFile()
            voices[key] = voice
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            try encoder.encode(voices).write(to: file, options: .atomic)
            assigned = voices
        } catch {
            report(error, as: .errVoiceFile)
        }
    }

    /// Bỏ giọng và tốc độ riêng của một profile đã xoá.
    func forget(_ key: String) throws {
        if try readFile()[key] != nil { assign(nil, to: key) }
        var speed = try ReplyReaderHook.readingSpeed()
        guard speed.profileSpeeds.removeValue(forKey: key) != nil else { return }
        try ReplyReaderHook.setReadingSpeed(speed)
        readingSpeed = speed
    }

    private func readFile() throws -> [String: String] {
        guard FileManager.default.fileExists(atPath: file.path) else { return [:] }
        return try JSONDecoder().decode([String: String].self, from: Data(contentsOf: file))
    }

    private func report(_ error: Error, as key: L) {
        NSLog("%@: %@", key.rawValue, String(describing: error))
        ProfileStore.shared.status = StatusMessage(key: key, args: [error.localizedDescription], isError: true)
    }

    private struct Health: Decodable { let ok: Bool; let voices: [Voice] }

    private func fetchHealth(of address: String) async throws -> Health {
        let request = URLRequest(url: try endpoint("health", on: address),
                                 cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 5)
        let (data, _) = try await URLSession.shared.data(for: request)
        return try JSONDecoder().decode(Health.self, from: data)
    }

    /// Trả về số giọng của server.
    func testServer(_ address: String) async throws -> Int {
        let health = try await fetchHealth(of: ReplyReaderHook.normalizedServer(address))
        guard health.ok, !health.voices.isEmpty else { throw ReplyReaderHook.Failure.serverNotReady }
        return health.voices.count
    }

    private func loadVoices() async {
        let asked = server
        do {
            let health = try await fetchHealth(of: asked)
            guard asked == server else { return }
            if available != health.voices { available = health.voices }
            setServerOnline(health.ok && !health.voices.isEmpty)
        } catch {
            guard asked == server else { return }
            if isServerOnline { NSLog("Voice server: %@", String(describing: error)) }
            setServerOnline(false)
        }
    }

    private func setServerOnline(_ online: Bool) {
        if isServerOnline != online { isServerOnline = online }
    }

    // MARK: Nghe thử

    func togglePreview(profileName: String, key: String) {
        let isCurrent = isPreviewing(key)
        stopPreview()
        guard !isCurrent else { return }

        // Có cả tiếng Anh vì mỗi giọng VieNeu-TTS đọc tiếng Anh rõ khác nhau.
        let text = "Bạn đang nghe thử nội dung phản hồi cho profile \"\(profileName)\". Mình đã merge pull request, chạy unit test và deploy lên server."
        let voice = assigned[key] ?? defaultVoice
        startPreview(key: key, voice: voice, rate: readingSpeed.value(for: key)) { [text] }
    }

    /// Đặt từ trong câu dẫn vì giọng đọc hay sai khi chỉ có một từ.
    func togglePreview(of entry: Pronunciation, voice: String?) {
        let key = Self.previewKey(entry.id)
        let isCurrent = isPreviewing(key)
        stopPreview()
        guard !isCurrent else { return }
        startPreview(key: key, voice: voice ?? defaultVoice, rate: readingSpeed.global) { ["Từ này đọc là: \(entry.markup)."] }
    }

    func toggleParagraphPreview(_ text: String, voice: String?) {
        let isCurrent = isPreviewing(Self.paragraphKey)
        stopPreview()
        guard !isCurrent else { return }
        ReadingRulesStore.shared.flush()
        startPreview(key: Self.paragraphKey, voice: voice ?? defaultVoice, rate: readingSpeed.global) {
            try await ReplyReaderHook.spelled(text)
        }
    }

    static let paragraphKey = "/paragraph"
    static func previewKey(_ id: Pronunciation.ID) -> String { "/word/\(id)" }

    private func isPreviewing(_ key: String) -> Bool { preview == .loading(key) || preview == .playing(key) }

    private func startPreview(key: String, voice: String?, rate: Double, texts: @escaping () async throws -> [String]) {
        previewError = nil
        preview = .loading(key)
        previewTask = Task {
            do {
                let texts = try await texts()
                var next = texts.first.map { fetchSpeech($0, voice: voice) }
                for following in texts.dropFirst().map(Optional.some) + [nil] {
                    guard let audio = try await next?.value else { break }
                    try Task.checkCancellation()
                    next = following.map { fetchSpeech($0, voice: voice) }
                    try await play(audio, rate: rate, key: key)
                }
                preview = nil
            } catch {
                guard !Task.isCancelled else { return }
                preview = nil
                previewError = tr(.errVoicePreview, error.localizedDescription)
                report(error, as: .errVoicePreview)
            }
        }
    }

    private func fetchSpeech(_ text: String, voice: String?) -> Task<Data, Error> {
        Task { try await speech(text, voice: voice) }
    }

    private func play(_ audio: Data, rate: Double, key: String) async throws {
        let player = try AVAudioPlayer(data: audio)
        player.enableRate = true
        player.rate = Float(rate)
        guard player.play() else { throw CocoaError(.fileReadCorruptFile) }
        self.player = player
        preview = .playing(key)
        while player.isPlaying { try await Task.sleep(nanoseconds: 50_000_000) }
        try Task.checkCancellation()
    }

    private func stopPreview() {
        previewTask?.cancel()
        player?.stop()
        player = nil
        preview = nil
    }

    private func speech(_ text: String, voice: String?) async throws -> Data {
        var body = ["text": text]
        body["voice"] = voice
        var request = URLRequest(url: try endpoint("tts"), timeoutInterval: 40)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(body)
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw NSError(domain: "VoiceServer", code: (response as? HTTPURLResponse)?.statusCode ?? 0,
                          userInfo: [NSLocalizedDescriptionKey: String(decoding: data.prefix(200), as: UTF8.self)])
        }
        return data
    }
}
