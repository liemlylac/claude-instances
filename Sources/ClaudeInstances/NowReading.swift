import Foundation

struct SpokenSession: Equatable, Sendable {
    let profileID: UUID
    let title: String?
    var isPaused = false
    var isLoading = false   // đang chờ máy chủ giọng
}

/// Các phiên đang chờ giọng hoặc đang có tiếng, theo file mà reader.py ghi vào `reading/<ID phiên>`.
@MainActor
final class NowReading: ObservableObject {
    static let shared = NowReading()

    @Published private(set) var sessions: [String: SpokenSession] = [:]

    private struct Report: Decodable {
        let profile: String
        // reader.py cũ chưa có hai trường này
        let isPaused: Bool?
        let isLoading: Bool?
    }

    /// Mỗi cụm chỉ đọc vài giây rồi file được ghi lại, nên file cũ hơn là do trình đọc bị tắt ngang.
    private static let staleAfter: TimeInterval = 120
    private static let folder = ReplyReaderHook.folder.appendingPathComponent("reading")
    private var timer: Timer?
    private var isLooking = false
    private var unknown: Set<String> = []

    private init() {
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    func session(of profile: Profile) -> (id: String, spoken: SpokenSession)? {
        sessions.first { $0.value.profileID == profile.id }.map { ($0.key, $0.value) }
    }

    func setPaused(_ isPaused: Bool, session id: String) {
        do {
            try ReplyReaderHook.setPaused(isPaused, session: id)
            sessions[id]?.isPaused = isPaused
        } catch {
            NSLog("Pause reading %@: %@", id, String(describing: error))
            ProfileStore.shared.status = StatusMessage(key: .errPauseReading, args: [error.localizedDescription], isError: true)
        }
    }

    private func refresh() {
        let reports = currentReports()
        let kept = sessions.reduce(into: [String: SpokenSession]()) { kept, session in
            guard let report = reports[session.key] else { return }
            kept[session.key] = session.value
            kept[session.key]?.isPaused = report.isPaused ?? false
            kept[session.key]?.isLoading = report.isLoading ?? false
        }
        if kept != sessions { sessions = kept }

        unknown.formIntersection(reports.keys)
        let new = reports.filter { sessions[$0.key] == nil && !unknown.contains($0.key) }
        guard !new.isEmpty, !isLooking else { return }
        isLooking = true
        let profiles = ProfileStore.shared.profiles
        let fallback = new.mapValues { report in profiles.first { VoiceStore.shared.key(for: $0) == report.profile }?.id }
        Task {
            let found = await Task.detached(priority: .utility) {
                new.keys.reduce(into: [String: SpokenSession]()) { $0[$1] = Self.findSession($1, in: profiles) }
            }.value
            for id in new.keys {
                sessions[id] = found[id] ?? fallback[id].flatMap { $0 }.map { SpokenSession(profileID: $0, title: nil) }
                if sessions[id] == nil { unknown.insert(id) }
            }
            isLooking = false
        }
    }

    private func currentReports() -> [String: Report] {
        let files = (try? FileManager.default.contentsOfDirectory(at: Self.folder, includingPropertiesForKeys: nil,
                                                                  options: .skipsHiddenFiles)) ?? []
        return files.reduce(into: [:]) { reports, file in
            // Trình đọc có thể xoá file ngay lúc này, khi đó phiên coi như đã im.
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: file.path),
                  let written = attributes[.modificationDate] as? Date, -written.timeIntervalSinceNow < Self.staleAfter,
                  let data = try? Data(contentsOf: file) else { return }
            do {
                reports[file.lastPathComponent] = try JSONDecoder().decode(Report.self, from: data)
            } catch {
                NSLog("Reading report %@: %@", file.lastPathComponent, String(describing: error))
            }
        }
    }

    nonisolated private static func findSession(_ id: String, in profiles: [Profile]) -> SpokenSession? {
        for profile in profiles {
            let records = URL(fileURLWithPath: profile.dataDir).appendingPathComponent("claude-code-sessions")
            guard let files = FileManager.default.enumerator(at: records, includingPropertiesForKeys: nil) else { continue }
            for case let file as URL in files where file.lastPathComponent.hasPrefix("local_") && file.pathExtension == "json" {
                guard let data = try? Data(contentsOf: file), data.range(of: Data(id.utf8)) != nil,
                      let record = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      record["cliSessionId"] as? String == id || record["lastAssistantCliSessionId"] as? String == id
                else { continue }
                return SpokenSession(profileID: profile.id, title: record["title"] as? String)
            }
        }
        return nil
    }
}
