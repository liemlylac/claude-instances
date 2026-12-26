import AppKit
import SwiftUI

struct TTSLogView: View {
    @ObservedObject private var ttsServer = TTSServer.shared
    @EnvironmentObject private var settings: AppSettings

    var body: some View {
        VStack(spacing: 0) {
            if ttsServer.state == .runningElsewhere {
                Label(tr(.ttsLogElsewhere), systemImage: "info.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
                Divider()
            }
            LogTextView(file: TTSServer.logFile, placeholder: tr(.ttsLogEmpty))
        }
        .frame(minWidth: 420, minHeight: 240)
    }
}

/// Hiện phần cuối của file log và tự cập nhật khi cửa sổ đang mở.
private struct LogTextView: NSViewRepresentable {
    let file: URL
    let placeholder: String

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        if let text = scroll.documentView as? NSTextView {
            text.isEditable = false
            text.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
            text.textContainerInset = NSSize(width: 6, height: 6)
            context.coordinator.follow(file, in: text)
        }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.placeholder = placeholder
        context.coordinator.reload()
    }

    static func dismantleNSView(_ scroll: NSScrollView, coordinator: Coordinator) {
        coordinator.stop()
    }

    @MainActor
    final class Coordinator {
        var placeholder = ""
        private static let maxBytes: UInt64 = 256 * 1024
        private var file: URL?
        private weak var textView: NSTextView?
        private var timer: Timer?

        func follow(_ file: URL, in textView: NSTextView) {
            self.file = file
            self.textView = textView
            timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.textView?.window?.isVisible == true else { return }
                    self.reload()
                }
            }
        }

        func stop() { timer?.invalidate() }

        func reload() {
            guard let textView, let file else { return }
            let content = Self.tail(of: file)
            let shown = content.isEmpty ? placeholder : content
            guard textView.string != shown else { return }
            let isAtBottom = textView.visibleRect.maxY >= textView.bounds.maxY - 20
            textView.string = shown
            textView.textColor = content.isEmpty ? .secondaryLabelColor : .textColor
            if isAtBottom { textView.scrollToEndOfDocument(nil) }
        }

        private static func tail(of file: URL) -> String {
            guard FileManager.default.fileExists(atPath: file.path) else { return "" }
            do {
                let handle = try FileHandle(forReadingFrom: file)
                defer { try? handle.close() }
                let size = try handle.seekToEnd()
                try handle.seek(toOffset: size > maxBytes ? size - maxBytes : 0)
                return collapseProgress(String(decoding: try handle.readToEnd() ?? Data(), as: UTF8.self))
            } catch {
                return error.localizedDescription
            }
        }

        /// Thanh tiến độ tải model ghi đè dòng bằng "\r": chỉ giữ lần ghi cuối.
        private static func collapseProgress(_ text: String) -> String {
            text.replacingOccurrences(of: "\r\n", with: "\n")
                .components(separatedBy: "\n")
                .map { $0.components(separatedBy: "\r").last { !$0.isEmpty } ?? "" }
                .joined(separator: "\n")
        }
    }
}
