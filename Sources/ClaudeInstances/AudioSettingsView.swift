import SwiftUI

struct AudioSettingsView: View {
    @ObservedObject private var voices = VoiceStore.shared
    @ObservedObject private var store = ReadingRulesStore.shared
    @State private var page = Page.replies
    @State private var previewVoice: String?

    private enum Page: CaseIterable {
        case replies, pronunciations, rules

        @MainActor var title: String {
            switch self {
            case .replies: tr(.readReplies)
            case .pronunciations: tr(.pronunciations)
            case .rules: tr(.readingRules)
            }
        }
    }

    var body: some View {
        VStack(spacing: 12) {
            if voices.isReadingEnabled {
                Picker("", selection: $page) {
                    ForEach(Page.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }
            if page == .replies || !voices.isReadingEnabled {
                ReplyReadingView()
            } else {
                Group {
                    if page == .pronunciations {
                        PronunciationTable(store: store, voices: voices, previewVoice: previewVoice)
                    } else {
                        ReadingRulesForm(store: store)
                    }
                }
                .disabled(!store.isLoaded)
                if let error = store.error {
                    Text(error).font(.caption).foregroundStyle(.red)
                }
                Divider()
                ParagraphPreview(voices: voices, previewVoice: $previewVoice)
            }
        }
        .padding(.vertical, 12)
        .onAppear { store.load() }
    }
}

private struct PronunciationTable: View {
    @ObservedObject var store: ReadingRulesStore
    @ObservedObject var voices: VoiceStore
    let previewVoice: String?
    @State private var search = ""
    @FocusState private var focusedWord: Pronunciation.ID?

    private static let wordWidth: CGFloat = 130
    private static let languageWidth: CGFloat = 110
    private static let buttonWidth: CGFloat = 24

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                TextField(tr(.searchWord), text: $search).textFieldStyle(.roundedBorder).frame(maxWidth: 220)
                Spacer()
                Button { addWord() } label: { Label(tr(.addWord), systemImage: "plus") }
            }
            HStack {
                Text(tr(.wordColumn)).frame(width: Self.wordWidth, alignment: .leading)
                Text(tr(.spokenColumn))
                Spacer()
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 6) {
                    ForEach($store.rules.pronunciations) { $entry in
                        if isShown(entry) { row($entry) }
                    }
                }
                .padding(2)
            }
            .overlay {
                if !store.rules.pronunciations.contains(where: isShown) {
                    Text(tr(.pronunciationEmpty)).foregroundStyle(.secondary)
                }
            }
            Text(tr(.pronunciationNote)).font(.caption).foregroundStyle(.secondary)
        }
        .padding(.horizontal)
    }

    private func isShown(_ entry: Pronunciation) -> Bool {
        search.isEmpty || entry.id == focusedWord
            || entry.word.localizedCaseInsensitiveContains(search) || entry.spoken.localizedCaseInsensitiveContains(search)
    }

    private func addWord() {
        search = ""
        let id = store.addPronunciation()
        DispatchQueue.main.async { focusedWord = id }
    }

    private func row(_ entry: Binding<Pronunciation>) -> some View {
        let value = entry.wrappedValue
        return VStack(alignment: .leading, spacing: 2) {
            HStack {
                TextField(tr(.wordColumn), text: entry.word)
                    .frame(width: Self.wordWidth)
                    .focused($focusedWord, equals: value.id)
                TextField(tr(.spokenColumn), text: entry.spoken)
                Picker("", selection: entry.isEnglish) {
                    Text(tr(.inVietnamese)).tag(false)
                    Text(tr(.inEnglish)).tag(true)
                }
                .labelsHidden()
                .frame(width: Self.languageWidth)
                PreviewButton(voices: voices, key: VoiceStore.previewKey(value.id)) {
                    voices.togglePreview(of: value, voice: previewVoice)
                }
                .labelStyle(.iconOnly)
                .frame(width: Self.buttonWidth)
                .disabled(!value.isComplete)
                Button { store.delete(value.id) } label: { Image(systemName: "trash") }
                    .frame(width: Self.buttonWidth)
                    .help(tr(.delete))
                    .accessibilityLabel(tr(.delete))
            }
            .textFieldStyle(.roundedBorder)
            .buttonStyle(.borderless)
            if !value.isComplete {
                Text(tr(.pronunciationIncomplete)).font(.caption).foregroundStyle(.secondary)
            } else if store.rules.isDuplicate(value) {
                Text(tr(.pronunciationDuplicate)).font(.caption).foregroundStyle(.orange)
            }
        }
    }
}

private struct ReadingRulesForm: View {
    @ObservedObject var store: ReadingRulesStore

    var body: some View {
        Form {
            Section {
                Stepper(value: $store.rules.longestAcronym, in: ReadingRules.acronymLengths) {
                    Text(tr(.acronymLength, String(store.rules.longestAcronym)))
                    Text(tr(.acronymLengthNote))
                }
                Toggle(isOn: $store.rules.usesDictionary) {
                    Text(tr(.useDictionary))
                    Text(tr(.useDictionaryNote))
                }
            }
            Section {
                wordList(.words, title: .wordsList, note: .wordsListNote, height: 90)
                wordList(.spell, title: .spellList, note: .spellListNote, height: 44)
                wordList(.english, title: .englishList, note: .englishListNote, height: 60)
                wordList(.keep, title: .keepList, note: .keepListNote, height: 44)
            } footer: {
                Text(tr(.listHint)).font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private func wordList(_ list: ReadingRules.WordList, title: L, note: L, height: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(tr(title))
            Text(tr(note)).font(.caption).foregroundStyle(.secondary)
            BoxedTextEditor(text: Binding(get: { store.rules.lists[list] ?? "" }, set: { store.rules.lists[list] = $0 }))
                .frame(height: height)
                .accessibilityLabel(tr(title))
        }
    }
}

private struct ParagraphPreview: View {
    @ObservedObject var voices: VoiceStore
    @Binding var previewVoice: String?
    @AppStorage("previewParagraph") private var text = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(tr(.tryParagraph)).font(.headline)
                Spacer()
                Picker(tr(.voice), selection: $previewVoice) {
                    Text(tr(.voiceSameAsDefault, voices.defaultVoice ?? "–")).tag(String?.none)
                    ForEach(voices.available) { Text($0.id).tag(Optional($0.id)) }
                }
                .labelsHidden()
                .fixedSize()
                .accessibilityLabel(tr(.voice))
                PreviewButton(voices: voices, key: VoiceStore.paragraphKey) {
                    voices.toggleParagraphPreview(text, voice: previewVoice)
                }
                .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            BoxedTextEditor(text: $text)
                .frame(height: 80)
                .accessibilityLabel(tr(.tryParagraph))
            if let error = voices.previewError {
                Text(error).font(.caption).foregroundStyle(.red)
            } else if !voices.isServerOnline {
                Label(tr(.voiceServerOffline), systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
            } else {
                Text(tr(.tryParagraphPlaceholder)).font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal)
    }
}

private struct PreviewButton: View {
    @ObservedObject var voices: VoiceStore
    let key: String
    let action: () -> Void

    var body: some View {
        if voices.preview == .loading(key) {
            ProgressView().controlSize(.small)
        } else {
            let isPlaying = voices.preview == .playing(key)
            let title = tr(isPlaying ? .voicePreviewStop : .voicePreview)
            Button(action: action) { Label(title, systemImage: isPlaying ? "stop.fill" : "play.fill") }
                .help(title)
                .disabled(!voices.isServerOnline)
        }
    }
}

private struct BoxedTextEditor: View {
    @Binding var text: String

    var body: some View {
        TextEditor(text: $text)
            .font(.body)
            .scrollContentBackground(.hidden)
            .padding(4)
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color(nsColor: .separatorColor)))
    }
}
