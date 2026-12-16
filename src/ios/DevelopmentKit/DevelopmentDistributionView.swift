// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import Foundation
import UIKit
import ApelinCore
import ApelinProtocol

@MainActor struct DevelopmentDistributionView: View {
    let projectID: String
    @State private var project: DevelopmentDistributionArtifacts.Snapshot?
    @State private var linked: DistributionRepository?
    @State private var selected: Set<String> = []
    @State private var target = "roothide"
    @State private var check: ProjectCheckResponse?
    @State private var busy = false
    @State private var failure: String?
    @State private var handle: TaskHandle?
    @State private var showTask = false
    @State private var taskPresentation: DevelopmentTaskPresentation = .general
    @State private var taskPrecheckCompleted = false
    @State private var shareURL: URL?
    @State private var showShare = false
    @State private var repository = ""
    @State private var notes = ""
    @State private var confirmBuild = false
    @State private var publication: DevelopmentDistributionIntent?
    @State private var confirmPublication = false
    @State private var resultText = ""
    private var chosen: [DevelopmentDistributionPackage] { project?.packages.filter { selected.contains($0.id) } ?? [] }
    private var buildable: Bool { project != nil && project?.blocker == nil && check?.passed == true && check?.diagnostics.contains(where: { $0.severity == .error }) == false }
    var body: some View {
        Form {
            Section {
                ApeCard("构建目标", symbol: "hammer.fill") {
                    if let blocker = project?.blocker { Text(blocker).foregroundColor(.orange) }
                    Picker("构建格式", selection: $target) {
                        Text("roothide").tag("roothide")
                        Text("rootless").tag("rootless")
                    }
                    .disabled(busy)
                    .onChange(of: target) { _ in check = nil; Task { await refreshCheck() } }
                    ApeAction("重新检查分发条件", disabled: busy || project?.blocker != nil) {
                        Task { await refreshCheck() }
                    }
                    if let check {
                        if !check.diagnostics.contains(where: { $0.code == "install.service" }) {
                            Label("安装需要 Irisin；构建不需要 Irisin。", systemImage: "info.circle")
                                .foregroundColor(.secondary)
                        }
                        ForEach(Array(check.diagnostics.enumerated()), id: \.offset) { _, item in
                            Label(item.message, systemImage: item.severity == .error ? "xmark.octagon" : "exclamationmark.triangle")
                                .foregroundColor(item.severity == .error ? .red : .orange)
                        }
                        if check.diagnostics.isEmpty { Label("可以构建", systemImage: "checkmark.seal").foregroundColor(.green) }
                    }
                    ApeAction("构建 Release / 重新构建", disabled: busy || !buildable) { confirmBuild = true }
                    Text("打开页面和切换目标不启动构建。警告可确认继续，错误必须修复；宿主原生支持性和运行时审批仍是最终判断。")
                        .font(.caption).foregroundColor(.secondary)
                }
            }.listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
            // Ape-style: one dark rounded card per stage, blue action labels,
            // monospaced status values. Built packages sit above project identity.
            if let project, !project.packages.isEmpty {
                Section {
                    ApeCard("已构建 RELEASE 包", symbol: "shippingbox.fill") {
                        ForEach(project.packages) { package in
                            HStack {
                                Button { if !selected.insert(package.id).inserted { selected.remove(package.id) } } label: {
                                    Label("\(package.bootstrap) · \(package.version)",
                                          systemImage: selected.contains(package.id) ? "checkmark.circle.fill" : "circle")
                                }.buttonStyle(.plain).foregroundColor(.accentColor)
                                Spacer()
                                Text(package.published ? "已发布" : shared(package) ? "已分享" : "已构建")
                                    .font(.caption.monospaced())
                                    .foregroundColor(package.published ? .green : .secondary)
                                Button { Task { await share(package) } } label: { Image(systemName: "square.and.arrow.up") }
                                    .buttonStyle(.plain).foregroundColor(.accentColor)
                            }
                        }
                        Divider()
                        ApeAction("发布所选包到关联软件源", disabled: chosen.isEmpty || busy) {
                            Task { await preparePublish(release: false) }
                        }
                        TextField("Release 仓库 owner/name", text: $repository)
                            .textInputAutocapitalization(.never).minisAutocorrectionDisabled()
                            .textFieldStyle(.roundedBorder)
                        MinisMultilineTextField("Release 说明（可选）", text: $notes, axis: .vertical)
                            .minisMultilineLimit(3...6)
                        ApeAction("发布所选包为 GitHub Release", disabled: chosen.isEmpty || busy) {
                            Task { await preparePublish(release: true) }
                        }
                        Text("分享和发布都使用构建产物原始字节，不重新构建或安装。摘要不匹配会拒绝。")
                            .font(.caption).foregroundColor(.secondary)
                    }
                }.listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
            }
            Section {
                ApeCard("项目", symbol: "folder.fill") {
                    Text(project?.title ?? projectID)
                    Text(project?.projectID ?? projectID).font(.caption.monospaced()).textSelection(.enabled)
                    NavigationLink("软件源 / 发布仓库设置") { DevelopmentDistributionRepositoryView() }
                    if let linked {
                        Text(linked.fullName)
                        Text(linked.sourceURL).font(.caption).textSelection(.enabled)
                    }
                }
            }.listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
            Section {
                ApeCard("进度和结果", symbol: "waveform.path.ecg") {
                    if busy { ProgressView("等待原生响应…") }
                    if let failure { Text(failure).foregroundColor(.red).textSelection(.enabled) }
                    if !resultText.isEmpty { Text(resultText).font(.caption.monospaced()).textSelection(.enabled) }
                    if handle != nil {
                        ApeAction("查看 / 重新连接最近任务") { showTask = true }
                    }
                    ApeAction("刷新包与仓库", disabled: busy) { Task { await reload() } }
                }
            }.listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
        }
        .navigationTitle("构建与分发")
        .task { await reload(); await refreshCheck(); await inferRepository() }
        .sheet(isPresented: $showTask, onDismiss: { Task { await reload() } }) {
            if let handle { MinisNavigationStack { DevelopmentGitTaskView(handle: handle, presentation: taskPresentation, precheckCompleted: taskPrecheckCompleted) { result, _ in resultText = DevelopmentGitJSON.text(result) } } }
        }
        .sheet(isPresented: $showShare) { if let shareURL { DevelopmentDistributionShareView(url: shareURL) { completed in
            if completed, let package = project?.packages.first(where: { $0.path == shareURL.path }) {
                var digests = UserDefaults.standard.stringArray(forKey: "development.distribution.sharedDigests") ?? []
                digests.removeAll { $0 == package.digest }; digests.append(package.digest)
                UserDefaults.standard.set(Array(digests.suffix(200)), forKey: "development.distribution.sharedDigests")
                Task { await reload() }
            }
        } } }
        .confirmationDialog("为 \(target) 构建 Release？", isPresented: $confirmBuild, titleVisibility: .visible) {
            Button("构建") { Task { await startBuild() } }
        } message: { Text("将运行项目构建描述或脚本；不会安装包。上方分发建议不会自动修复，运行时将再次复核并审批。") }
        .confirmationDialog("确认发布这些原始构建包？", isPresented: $confirmPublication, titleVisibility: .visible) {
            Button("发布") { if let publication { Task { await submit(publication) } } }
        } message: { Text(publication?.summary ?? "") }
    }

    private func reload() async {
        guard !busy else { return }; busy = true; failure = nil
        defer { busy = false }
        do {
            linked = try await DevelopmentAPI.send(DistributionRepositoryListRequest(repositories: false)).linked
            let id = projectID; let repository = linked
            let snapshot = try await Task.detached { try DevelopmentDistributionArtifacts.snapshot(projectID: id, repository: repository) }.value
            let old = Set(project?.packages.map(\.id) ?? [])
            selected = selected.intersection(snapshot.packages.map(\.id))
            selected.formUnion(snapshot.packages.filter { !old.contains($0.id) && !$0.published }.map(\.id))
            project = snapshot
        } catch { failure = DevelopmentGitJSON.error(error) }
    }
    private func refreshCheck() async {
        guard !busy, project?.blocker == nil else { return }; busy = true; failure = nil
        let checkedTarget = target
        defer { busy = false }
        do {
            let result = try await DevelopmentAPI.send(ProjectCheckRequest(projectID: project?.projectID ?? projectID, purpose: .distribution, bootstrap: checkedTarget == "roothide" ? .roothide : .rootless))
            if checkedTarget == target { check = result }
        } catch { check = nil; failure = DevelopmentGitJSON.error(error) }
    }
    private func startBuild() async {
        guard !busy, project?.blocker == nil else { return }
        // Always check conditions before submitting a build. The button is
        // gated on a passed check, but a stale/absent result must never let a
        // script run first and leave the "检查条件" stage marked waiting.
        if check == nil { await refreshCheck() }
        guard buildable else {
            failure = "构建前条件检查未通过；请先修复诊断后再构建。"
            return
        }
        taskPrecheckCompleted = check?.passed == true
        busy = true; failure = nil
        defer { busy = false }
        do {
            handle = try await DevelopmentAPI.send(BuildStartRequest(projectID: project?.projectID ?? projectID, configuration: .release, bootstrap: target == "roothide" ? .roothide : .rootless))
            taskPresentation = .build
            showTask = true
        } catch { failure = DevelopmentGitJSON.error(error) }
    }
    private func inferRepository() async {
        guard repository.isEmpty else { return }
        do {
            let response = try await DevelopmentAPI.send(GitRemoteListRequest(projectID: projectID))
            // Use Codable representation so no credential-bearing URL is synthesized.
            let data = try JSONCoding.encode(response)
            if let object = try JSONSerialization.jsonObject(with: data) as? [String: Any], let rows = object["remotes"] as? [[String: Any]] {
                let sorted = rows.sorted { ($0["name"] as? String == "origin") && ($1["name"] as? String != "origin") }
                for row in sorted {
                    for key in ["pushURL", "url", "fetchURL"] {
                        guard let value = row[key] as? String, let url = URLComponents(string: value), url.host?.lowercased() == "github.com", url.user == nil, url.password == nil else { continue }
                        var path = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                        if path.hasSuffix(".git") { path.removeLast(4) }
                        if path.split(separator: "/").count == 2 { repository = path; return }
                    }
                }
            }
        } catch { /* Optional discovery. A user can name owner/repository explicitly. */ }
    }
    private func preparePublish(release: Bool) async {
        guard !busy, !chosen.isEmpty else { return }; busy = true; failure = nil
        defer { busy = false }
        do {
            let packages = chosen
            try await Task.detached { for item in packages { _ = try DevelopmentDistributionArtifacts.verify(path: item.path, digest: item.digest) } }.value
            if release {
                guard let first = packages.first, packages.allSatisfy({ $0.version == first.version && $0.packageID == first.packageID }),
                      let tag = DistributionReleaseRequest.tag(forVersion: first.version) else {
                    throw ApelinError(.badRequest, "Release 必须为同一包、同一版本，且版本可用作 v 标签。")
                }
                let status = try await DevelopmentAPI.send(GitStatusRequest(projectID: project?.projectID ?? projectID))
                guard let commit = status.head else { throw ApelinError(.conflict, "先提交并推送项目，然后发布 Release。") }
                let request = DistributionReleaseRequest(projectID: project?.projectID ?? projectID,
                    repository: repository.trimmingCharacters(in: .whitespacesAndNewlines), files: packages.map(\.path), digests: packages.map(\.digest), tag: tag, commit: commit, notes: notes.isEmpty ? nil : notes)
                if let reason = request.problem { throw ApelinError(.badRequest, reason) }
                publication = .release(request, packages)
            } else {
                guard let linked else { throw ApelinError(.badRequest, "尚未关联软件源。请打开软件源设置，创建或关联后再发布；已有构建包会保留。") }
                publication = .repository(DistributionPublishRequest(files: packages.map(\.path), digests: packages.map(\.digest), repository: linked.fullName), packages)
            }
            confirmPublication = true
        } catch { failure = DevelopmentGitJSON.error(error) }
    }
    private func submit(_ intent: DevelopmentDistributionIntent) async {
        guard !busy else { return }; busy = true; failure = nil
        defer { busy = false; publication = nil }
        do {
            switch intent {
            case let .repository(request, _):
                taskPresentation = .repositoryPublish
                handle = try await DevelopmentAPI.send(request)
            case let .release(request, _):
                taskPresentation = .githubRelease
                handle = try await DevelopmentAPI.send(request)
            }
            showTask = true
        } catch { failure = DevelopmentGitJSON.error(error) }
    }
    private func share(_ package: DevelopmentDistributionPackage) async {
        guard !busy else { return }; busy = true; defer { busy = false }
        do {
            shareURL = try await Task.detached { try DevelopmentDistributionArtifacts.verify(path: package.path, digest: package.digest) }.value
            showShare = true
        } catch { failure = DevelopmentGitJSON.error(error) }
    }
    private func shared(_ item: DevelopmentDistributionPackage) -> Bool {
        UserDefaults.standard.stringArray(forKey: "development.distribution.sharedDigests")?.contains(item.digest) == true
    }
}

/// ape-style grouped card: dark rounded surface, small symbol + blue title,
/// monospaced values inside. Used by the distribution build/publish screens.
private struct ApeCard<Content: View>: View {
    let title: String
    let symbol: String?
    let content: Content

    init(_ title: String, symbol: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.symbol = symbol
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                if let symbol { Image(systemName: symbol) }
                Text(title).font(.headline)
            }
            .foregroundColor(.accentColor)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color(.secondarySystemBackground))
        )
    }
}

private struct ApeAction<Label: View>: View {
    let action: () -> Void
    let disabled: Bool
    let label: Label

    init(_ title: String, disabled: Bool = false, action: @escaping () -> Void) where Label == Text {
        self.action = action
        self.disabled = disabled
        self.label = Text(title)
    }

    var body: some View {
        Button(action: action) { label.foregroundColor(.accentColor) }
            .buttonStyle(.plain)
            .disabled(disabled)
            .opacity(disabled ? 0.45 : 1)
    }
}

private enum DevelopmentDistributionIntent {
    case repository(DistributionPublishRequest, [DevelopmentDistributionPackage])
    case release(DistributionReleaseRequest, [DevelopmentDistributionPackage])
    var summary: String {
        let destination: String
        let packages: [DevelopmentDistributionPackage]
        switch self {
        case let .repository(request, items): destination = request.repository ?? "关联软件源"; packages = items
        case let .release(request, items): destination = "\(request.repository)\n标签 \(request.tag ?? "")\n提交 \(request.commit ?? "")"; packages = items
        }
        return destination + "\n\n" + packages.map { "\($0.packageID) \($0.version) \($0.bootstrap)\n\($0.digest)" }.joined(separator: "\n\n")
    }
}

private struct DevelopmentDistributionShareView: UIViewControllerRepresentable {
    let url: URL
    let completion: (Bool) -> Void
    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        controller.completionWithItemsHandler = { _, completed, _, _ in completion(completed) }
        return controller
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
