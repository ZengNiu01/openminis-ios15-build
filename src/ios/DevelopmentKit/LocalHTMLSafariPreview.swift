// Manual HTML fallback only. It does not repair or impersonate WK automation.
import Foundation
import SwiftUI
import SafariServices

// Ownership, not a transient SwiftUI onDisappear, revokes the transport.
// This non-actor holder can close its thread-safe ObjC resource during deinit.
private final class LocalHTMLPreviewTransport {
    var server: MinisLocalHTMLServer?
    func stop() { server?.stop(); server = nil }
    deinit { server?.stop() }
}

@MainActor
private final class LocalHTMLPreviewSession: ObservableObject {
    struct Request: Identifiable {
        let id = UUID()
        let url: URL
    }
    @Published private(set) var request: Request?
    @Published private(set) var error: String?
    private let transport = LocalHTMLPreviewTransport()
    let fileURL: URL
    let approvedDirectoryURL: URL
    private let hasPhysicalSelection: Bool

    init(fileURL: URL) {
        // Foundation can preserve /var aliases. Obtain the physical kernel path
        // once, before approval, and retain it across view reconstruction.
        let canonical = MinisLocalHTMLServer.canonicalFileURL(for: fileURL)
        let selected = canonical ?? fileURL
        self.fileURL = selected
        self.approvedDirectoryURL = selected.deletingLastPathComponent()
        self.hasPhysicalSelection = canonical != nil
        if canonical == nil { error = "无法解析此 HTML 的实际文件位置。请关闭后重新选择文件。" }
    }

    func start() {
        guard hasPhysicalSelection else {
            error = "无法解析此 HTML 的实际文件位置。请关闭后重新选择文件。"
            return
        }
        guard transport.server == nil, request == nil, error == nil else { return }
        let candidate = MinisLocalHTMLServer()
        guard candidate.start(fileURL: fileURL, approvedDirectoryURL: approvedDirectoryURL),
              let url = candidate.previewURL else {
            error = candidate.failureMessage ?? "无法启动本地 HTML 预览。"
            candidate.stop()
            return
        }
        transport.server = candidate
        let current = Request(url: url)
        request = current
        DispatchQueue.main.asyncAfter(deadline: .now() + 15 * 60) { [weak self] in
            guard let self, self.request?.id == current.id else { return }
            self.stop(message: "临时预览已到期。可重新打开，文件不会被修改。")
        }
    }

    func didLoad(_ succeeded: Bool, id: UUID) {
        guard request?.id == id else { return }
        // Initial navigation is not proof that the page's scripts ran.
        if !succeeded {
            stop(message: "Safari 未能加载本地 HTML，尚未验证页面可用。可重试或查看源码。")
        }
    }

    func finish(id: UUID) -> Bool {
        guard request?.id == id else { return false }
        stop()
        return true
    }

    func retry() {
        stop()
        error = nil
        start()
    }

    func stop(message: String? = nil) {
        request = nil // Revoke callbacks before shutting down their transport.
        transport.stop()
        if let message { error = message }
    }
}

@MainActor
struct LocalHTMLSafariPreview: View {
    // The session freezes the physical selection before displaying approval.
    @StateObject private var session: LocalHTMLPreviewSession
    private var fileURL: URL { session.fileURL }
    private var approvedDirectoryURL: URL { session.approvedDirectoryURL }
    @State private var showSource = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase

    init(fileURL: URL) {
        _session = StateObject(wrappedValue: LocalHTMLPreviewSession(fileURL: fileURL))
    }

    var body: some View {
        Group {
            if let request = session.request {
                LocalHTMLSafariController(
                    url: request.url,
                    token: request.id,
                    loaded: { session.didLoad($0, id: request.id) },
                    finished: { if session.finish(id: request.id) { dismiss() } }
                )
                .id(request.id)
                .ignoresSafeArea()
            } else if let error = session.error {
                VStack(spacing: 16) {
                    Text("本地 HTML 兼容预览").font(.headline)
                    Text(error).foregroundStyle(.secondary)
                    Button("重新打开") {
                        session.retry()
                    }
                    Button("查看 HTML 源码（不运行脚本）") { showSource = true }
                    Button("关闭") { session.stop(); dismiss() }
                }
                .multilineTextAlignment(.center)
                .padding(28)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        Text("本地 HTML 兼容预览").font(.headline)
                        Text(fileURL.lastPathComponent).font(.subheadline)
                        Text("确认后将执行网页脚本，并临时只读提供下列实际目录及其子目录中的网页资源。网页仍可联网，请仅打开可信 HTML。")
                        Text("本次读取范围").font(.subheadline.bold())
                        Text(approvedDirectoryURL.path)
                            .font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                        Text("关闭、转入后台或 15 分钟到期后停止服务。此模式不提供浏览器自动化，也不代表内置网页进程已修复。")
                            .font(.footnote).foregroundStyle(.secondary)
                        Button("我信任此 HTML，开始预览") {
                            session.start()
                        }
                        .buttonStyle(.borderedProminent)
                        Button("查看 HTML 源码（不运行脚本）") { showSource = true }
                        Button("关闭") { dismiss() }
                    }
                    .padding(28)
                }
            }
        }
        .onChange(of: scenePhase) { phase in
            // Inactive includes system sheets. Only a real background revokes.
            if phase == .background, session.request != nil {
                session.stop(message: "应用已转入后台，本地预览服务已关闭。可重新打开。")
            }
        }
        .sheet(isPresented: $showSource) { MinisTextPreviewView(fileURL: fileURL) }
    }
}

@MainActor
private struct LocalHTMLSafariController: UIViewControllerRepresentable {
    let url: URL
    let token: UUID
    let loaded: (Bool) -> Void
    let finished: () -> Void

    @MainActor final class Coordinator: NSObject, SFSafariViewControllerDelegate {
        let token: UUID
        let loaded: (Bool) -> Void
        let finished: () -> Void
        private var active = true
        init(token: UUID, loaded: @escaping (Bool) -> Void, finished: @escaping () -> Void) {
            self.token = token
            self.loaded = loaded
            self.finished = finished
        }
        func invalidate() { active = false }
        func safariViewController(_ controller: SFSafariViewController,
                                  didCompleteInitialLoad didLoadSuccessfully: Bool) {
            guard active else { return }
            BrowserSafariFallback.shared.recordInitialLoad(token, succeeded: didLoadSuccessfully)
            loaded(didLoadSuccessfully)
        }
        func safariViewControllerDidFinish(_ controller: SFSafariViewController) {
            guard active else { return }
            finished()
        }
    }
    func makeCoordinator() -> Coordinator {
        Coordinator(token: token, loaded: loaded, finished: finished)
    }
    func makeUIViewController(context: Context) -> SFSafariViewController {
        let controller = SFSafariViewController(url: url)
        BrowserSafariFallback.shared.recordPresentation(token)
        controller.delegate = context.coordinator
        return controller
    }
    func updateUIViewController(_ controller: SFSafariViewController, context: Context) {}
    static func dismantleUIViewController(_ controller: SFSafariViewController, coordinator: Coordinator) {
        coordinator.invalidate()
        controller.delegate = nil
    }
}
