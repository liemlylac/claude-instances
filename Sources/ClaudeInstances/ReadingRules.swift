import AppKit

/// Một dòng của bảng phiên âm.
struct Pronunciation: Identifiable, Equatable {
    let id = UUID()
    var word = ""
    var spoken = ""
    var isEnglish = false

    var trimmedWord: String { word.trimmingCharacters(in: .whitespacesAndNewlines) }
    var isComplete: Bool { !trimmedWord.isEmpty && !spoken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    /// Máy chủ giọng đọc phần trong thẻ `<en>` theo tiếng Anh.
    var markup: String {
        let text = spoken.trimmingCharacters(in: .whitespacesAndNewlines)
        return isEnglish ? "<en>\(text)</en>" : text
    }
}

extension Pronunciation {
    init(word: String, markup: String) {
        let inner = markup.dropFirst(4).dropLast(5)
        isEnglish = markup.hasPrefix("<en>") && markup.hasSuffix("</en>") && !inner.contains("<")
        self.word = word
        spoken = isEnglish ? String(inner) : markup
    }
}

/// Bảng phiên âm và quy tắc đọc trong `terms.json`. Tên trường phải khớp với rules() và read_terms() trong reader.py.
struct ReadingRules: Equatable {
    enum WordList: String, CaseIterable { case words, spell, english, keep }

    static let acronymLengths = 2...8

    var pronunciations: [Pronunciation] = []
    var lists: [WordList: String] = [:]
    var longestAcronym = 4
    var usesDictionary = true

    init() {}

    init(json: [String: Any]) {
        let say = json["say"] as? [String: String] ?? [:]
        pronunciations = say.map { Pronunciation(word: $0.key, markup: $0.value) }
            .sorted { $0.word.localizedStandardCompare($1.word) == .orderedAscending }
        for list in WordList.allCases {
            lists[list] = (json[list.rawValue] as? [String] ?? []).joined(separator: ", ")
        }
        longestAcronym = json["longestAcronym"] as? Int ?? longestAcronym
        usesDictionary = json["usesDictionary"] as? Bool ?? usesDictionary
    }

    /// Giữ lại các trường khác có trong file.
    func merged(into json: [String: Any]) -> [String: Any] {
        var json = json
        json["say"] = Dictionary(pronunciations.filter(\.isComplete).map { ($0.trimmedWord, $0.markup) },
                                 uniquingKeysWith: { first, _ in first })
        for list in WordList.allCases { json[list.rawValue] = names(in: list) }
        json["longestAcronym"] = longestAcronym
        json["usesDictionary"] = usesDictionary
        return json
    }

    private func names(in list: WordList) -> [String] {
        (lists[list] ?? "").split { $0 == "," || $0.isNewline }
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    func isDuplicate(_ entry: Pronunciation) -> Bool {
        guard let first = pronunciations.first(where: { $0.isComplete && $0.trimmedWord == entry.trimmedWord }) else { return false }
        return entry.isComplete && first.id != entry.id
    }
}

@MainActor
final class ReadingRulesStore: ObservableObject {
    static let shared = ReadingRulesStore()

    @Published var rules = ReadingRules() {
        didSet { if !isLoading && rules != oldValue { scheduleSave() } }
    }
    @Published private(set) var error: String?
    @Published private(set) var isLoaded = false

    private var isLoading = false
    private var savedContent: Data?
    private var pendingSave: Task<Void, Never>?
    private var observer: NSObjectProtocol?

    private init() {
        load()
        observer = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification,
                                                          object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.load() }
        }
    }

    /// Chỉ nạp lại khi file bị sửa từ bên ngoài, để không mất dòng đang nhập dở.
    func load() {
        guard pendingSave == nil else { return }
        do {
            let content = try ReplyReaderHook.termsContent()
            if isLoaded && content == savedContent { return }
            let loaded = ReadingRules(json: try ReplyReaderHook.terms(from: content))
            isLoading = true
            rules = loaded
            isLoading = false
            savedContent = content
            isLoaded = true
            error = nil
        } catch {
            isLoaded = false
            report(error)
        }
    }

    func addPronunciation() -> Pronunciation.ID {
        let entry = Pronunciation()
        rules.pronunciations.insert(entry, at: 0)
        return entry.id
    }

    func delete(_ id: Pronunciation.ID) {
        rules.pronunciations.removeAll { $0.id == id }
    }

    /// Ghi ngay phần đang chờ: trước khi nghe thử hoặc thoát app.
    func flush() {
        guard pendingSave != nil else { return }
        pendingSave?.cancel()
        pendingSave = nil
        save()
    }

    private func scheduleSave() {
        pendingSave?.cancel()
        pendingSave = Task {
            try? await Task.sleep(nanoseconds: 500_000_000)
            guard !Task.isCancelled else { return }
            pendingSave = nil
            save()
        }
    }

    private func save() {
        do {
            let current = try ReplyReaderHook.terms(from: ReplyReaderHook.termsContent())
            savedContent = try ReplyReaderHook.setTerms(rules.merged(into: current))
            error = nil
        } catch {
            report(error)
        }
    }

    private func report(_ error: Error) {
        NSLog("Reading rules: %@", String(describing: error))
        self.error = tr(.errRulesFile, error.localizedDescription)
    }
}
