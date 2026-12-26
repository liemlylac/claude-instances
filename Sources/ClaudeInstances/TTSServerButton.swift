import SwiftUI

/// Nút khởi động/dừng TTS, dùng chung cho cửa sổ chính và Cài đặt.
struct TTSServerButton: View {
    @ObservedObject private var ttsServer = TTSServer.shared
    @EnvironmentObject private var settings: AppSettings

    var body: some View {
        switch ttsServer.state {
        case .stopped, .runningElsewhere:
            Button { ttsServer.start() } label: { Label(tr(.ttsStart), systemImage: "speaker.wave.2") }
                .disabled(ttsServer.state != .stopped)
                .help(ttsServer.statusText)
        case .starting, .running, .stopping:
            Button { ttsServer.stop() } label: { Label(tr(.ttsStop), systemImage: "stop.fill") }
                .disabled(ttsServer.state == .stopping)
                .help(ttsServer.statusText)
        }
    }
}
