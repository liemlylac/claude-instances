import SwiftUI
import AppKit

struct SettingsView: View {
    @EnvironmentObject private var settings: AppSettings
    @ObservedObject private var voices = VoiceStore.shared
    @ObservedObject private var ttsServer = TTSServer.shared
    @State private var serverDraft = ""
    @State private var serverTest: ServerTest?
    @State private var loginError: String?

    private enum ServerTest: Equatable {
        case testing, succeeded(voiceCount: Int), failed(String)
    }

    var body: some View {
        Form {
            Section(tr(.general)) {
                Picker(tr(.language), selection: $settings.language) {
                    ForEach(Language.allCases) { Text($0.displayName).tag($0) }
                }
                Toggle(tr(.hideDock), isOn: $settings.hideDock)
                Toggle(tr(.hideMenuBar), isOn: $settings.hideMenuBar)
                Toggle(tr(.launchAtLogin), isOn: Binding(
                    get: { settings.launchAtLogin },
                    set: { loginError = settings.setLaunchAtLogin($0) }
                ))
                Toggle(tr(.startHidden), isOn: $settings.startHidden)

                if let loginError {
                    Text(loginError).font(.caption).foregroundStyle(.red)
                }
                if settings.hideDock && settings.hideMenuBar {
                    Label(tr(.warnBothHidden), systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }

            Section(tr(.readReplies)) {
                Toggle(isOn: Binding(get: { voices.isReadingEnabled }, set: { voices.setReadingEnabled($0) })) {
                    Text(tr(.readRepliesToggle))
                    Text(tr(.readRepliesNote))
                }
                if voices.isReadingEnabled { queueRows }
                if voices.isReadingEnabled { speedRows }
                if voices.isReadingEnabled { serverRow }
                if let error = voices.readingError {
                    Text(error).font(.caption).foregroundStyle(.red)
                } else if voices.isReadingEnabled && !voices.isServerOnline {
                    Label(tr(.voiceServerOffline), systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }

            ttsSection

            Section(tr(.claudeApp)) {
                Toggle(isOn: $settings.hideClaudeMenuBar) {
                    Text(tr(.hideClaudeMenuBar))
                    Text(tr(.hideClaudeMenuBarNote))
                }
                HStack {
                    TextField("", text: $settings.claudeAppPath)
                        .labelsHidden()
                        .font(.system(.body, design: .monospaced))
                    Button(tr(.choose)) { chooseApp() }
                    Button(tr(.reset)) { settings.claudeAppPath = Paths.claudeApp }
                        .disabled(settings.claudeAppPath == Paths.claudeApp)
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 480)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var ttsSection: some View {
        Section(tr(.ttsServer)) {
            HStack {
                Text(ttsServer.statusText)
                Spacer()
                if ttsServer.state == .starting { ProgressView().controlSize(.small) }
                Button(tr(.showLog)) { NSApp.sendAction(#selector(AppDelegate.showTTSLog), to: nil, from: nil) }
                TTSServerButton()
            }
            Toggle(isOn: $settings.loadSTT) {
                Text(tr(.ttsLoadSTT))
                Text(tr(.ttsLoadSTTNote))
            }
            .disabled(ttsServer.state != .stopped)
            if let error = ttsServer.error {
                Text(error).font(.caption).foregroundStyle(.red)
            }
        }
    }

    @ViewBuilder
    private var queueRows: some View {
        let queue = voices.readingQueue
        Picker(selection: Binding(get: { queue.whenOthersSpeak }, set: { voices.setWhenOthersSpeak($0) })) {
            Text(tr(.queueWait)).tag(ReadingQueue.WhenOthersSpeak.wait)
            Text(tr(.queueStop)).tag(ReadingQueue.WhenOthersSpeak.stop)
            Text(tr(.queueOverlap)).tag(ReadingQueue.WhenOthersSpeak.overlap)
        } label: {
            Text(tr(.whenOthersSpeak))
        }
        Toggle(isOn: Binding(get: { queue.announcesProfile }, set: { voices.setAnnouncesProfile($0) })) {
            Text(tr(.announceProfile))
            Text(tr(.announceProfileNote))
        }
    }

    @ViewBuilder
    private var speedRows: some View {
        let speed = voices.readingSpeed
        Toggle(isOn: Binding(get: { speed.enabled }, set: { voices.setFasterReading($0) })) {
            Text(tr(.readFaster))
            Text(tr(.readFasterNote))
        }
        if speed.enabled {
            Picker(tr(.readSpeed), selection: Binding(get: { speed.speed }, set: { voices.setSpeed($0) })) {
                ForEach(Set(ReadingSpeed.choices + [speed.speed]).sorted(), id: \.self) {
                    Text("\($0.formatted())×").tag($0)
                }
            }
        }
    }

    private var serverRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(tr(.voiceServer))
            HStack {
                TextField("", text: $serverDraft, prompt: Text(ReplyReaderHook.defaultServer))
                    .labelsHidden()
                    .font(.system(.body, design: .monospaced))
                    .onSubmit(saveServer)
                    .onChange(of: serverDraft) { _ in serverTest = nil }
                Button(tr(.testServer), action: testServer)
                    .disabled(serverTest == .testing)
                Button(tr(.save), action: saveServer)
                    .disabled(serverDraft == voices.server)
                Button(tr(.reset)) {
                    serverDraft = ReplyReaderHook.defaultServer
                    saveServer()
                }
                .disabled(voices.server == ReplyReaderHook.defaultServer && serverDraft == voices.server)
            }
            if let error = voices.serverError {
                Text(error).font(.caption).foregroundStyle(.red)
            } else {
                Text(tr(.voiceServerNote)).font(.caption).foregroundStyle(.secondary)
            }
            switch serverTest {
            case .testing:
                Text(tr(.testServerTesting)).font(.caption).foregroundStyle(.secondary)
            case .succeeded(let voiceCount):
                Label(tr(.testServerOK, String(voiceCount)), systemImage: "checkmark.circle").font(.caption).foregroundStyle(.green)
            case .failed(let reason):
                Label(tr(.testServerFailed, reason), systemImage: "xmark.circle").font(.caption).foregroundStyle(.red)
            case nil:
                EmptyView()
            }
        }
        .onAppear { serverDraft = voices.server }
        .onReceive(voices.$server.removeDuplicates()) { serverDraft = $0 }
    }

    /// Thử địa chỉ đang nhập, kể cả khi chưa lưu.
    private func testServer() {
        let tested = serverDraft
        serverTest = .testing
        Task {
            let result: ServerTest
            do {
                result = .succeeded(voiceCount: try await voices.testServer(tested))
            } catch {
                result = .failed(voices.describe(error))
            }
            if serverDraft == tested { serverTest = result }
        }
    }

    private func saveServer() {
        voices.setServer(serverDraft)
        if voices.serverError == nil { serverDraft = voices.server }
    }

    private func chooseApp() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.message = tr(.chooseApp)
        panel.prompt = tr(.choose)
        if panel.runModal() == .OK, let url = panel.url {
            settings.claudeAppPath = url.path
        }
    }
}
