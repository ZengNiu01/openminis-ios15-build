// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import Foundation
import ApelinCore

@MainActor final class DevelopmentCenterModel: ObservableObject {
    static let shared = DevelopmentCenterModel()
    @Published var cliEnabled = MinisDevAccess.enabled {
        didSet {
            UserDefaults.standard.set(cliEnabled, forKey: MinisDevAccess.key)
            if !cliEnabled { Task { await DevelopmentRuntime.shared.revokeProjectGrants() } }
        }
    }
    @Published var serviceState = "Not checked — isolated development service required"
    @Published var busy = false
    @Published var result = "No request sent. A task handle is not completion or installation success."
    @Published var history: [String] = []
    @Published var projectID = ""
    @Published var taskID = ""
    @Published var artifactID = ""
    @Published var artifactDigest = ""
    private var ticket: MinisDevRequest?

    func record(operation: String, envelope: NSDictionary) {
        let ok = envelope["ok"] as? Bool == true
        let error = envelope["error"] as? [String: Any]
        let code = error?["code"] as? String ?? "error"
        if operation == "hello" {
            serviceState = ok ? "Connected: com.zengniu.minis.devkit.service" : "Unavailable: \(code)"
        } else if code == "backendUnavailable" || code == "backend_unavailable" {
            serviceState = "Unavailable: isolated service did not answer"
        }
        let time = DateFormatter.localizedString(from: Date(), dateStyle: .none, timeStyle: .medium)
        history.insert("\(time)  \(operation)  \(ok ? "reply received" : code)", at: 0)
        history = Array(history.prefix(50))
    }

    func run(operation: String, json: String) {
        guard !busy else { return }
        busy = true
        let request = MinisDevRequest(cli: false) { [weak self] envelope in
            Task { @MainActor in
                guard let self else { return }
                self.busy = false; self.ticket = nil
                if let bytes = try? JSONSerialization.data(withJSONObject: envelope, options: [.sortedKeys, .prettyPrinted, .fragmentsAllowed]),
                   let text = String(data: bytes, encoding: .utf8) {
                    self.result = text.utf8.count <= 128 * 1024 ? text : String(text.prefix(128 * 1024)) + "\n[UI preview truncated; CLI returns the complete bounded response]"
                }
                if envelope["ok"] as? Bool == true, let data = envelope["data"] as? [String: Any] {
                    if let id = data["projectID"] as? String { self.projectID = id }
                    if let id = data["taskID"] as? String { self.taskID = id }
                    for event in data["events"] as? [[String: Any]] ?? [] where event["kind"] as? String == "artifact" {
                        if let artifact = event["payload"] as? [String: Any] {
                            self.artifactID = artifact["artifactID"] as? String ?? self.artifactID
                            self.artifactDigest = artifact["digest"] as? String ?? self.artifactDigest
                        }
                    }
                }
            }
        }
        ticket = request
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 110) { request.expire() }
        Task.detached {
            let reply = await DevelopmentRuntime.shared.execute(operation: operation, json: json, ticket: request)
            request.complete(reply)
        }
    }

    func invalidateCurrentWait() { ticket?.expire() }
}

/// Embed with NavigationLink("Development Center") { DevelopmentCenterView() }.
/// Registration/project/package/settings integration is deliberately external.
@MainActor struct DevelopmentManualConsoleView: View {
    @ObservedObject private var model = DevelopmentCenterModel.shared
    @State private var selected = "hello"
    @State private var requestJSON = "{}"
    @State private var templateID = ""
    @State private var projectName = "Example"
    private var operationNames: [String] {
        ((try? DevelopmentOperations.entries().map { $0.operation.rawValue }) ?? []) + DevelopmentOperations.files
    }

    private func send(_ operation: String, _ payload: [String: Any]) {
        do {
            let bytes = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys, .prettyPrinted])
            guard let text = String(data: bytes, encoding: .utf8) else { return }
            selected = operation; requestJSON = text
            model.run(operation: operation, json: text)
        } catch { model.result = error.localizedDescription }
    }

    var body: some View {
        Form {
            Section(header: Text("Runtime")) {
                Text(model.serviceState).font(.footnote)
                Toggle("Allow agents to use minis-dev", isOn: $model.cliEnabled)
                Text("Off by default. This toggle does not approve installation, imports, toolchain setup, respring or project builds. These always ask in the foreground, once per request.").font(.caption).foregroundColor(.secondary)
                HStack {
                    Button("Connect") { send("hello", [:]) }
                    Spacer()
                    Button("Toolchains") { send("toolchainStatus", [:]) }
                    Spacer()
                    Button("SDKs") { send("sdkList", [:]) }
                }.disabled(model.busy)
                Button("Templates / extensions") { send("extensionList", [:]) }.disabled(model.busy)
            }
            Section(header: Text("Manual create → check → build → install")) {
                TextField("Template ID from extensionList", text: $templateID).autocapitalization(.none).disableAutocorrection(true)
                TextField("Project folder name", text: $projectName)
                Button("Create project") { send("projectCreate", ["templateID": templateID, "name": projectName, "values": [String: String]()]) }
                    .disabled(model.busy || templateID.isEmpty || projectName.isEmpty)
                TextField("Project ID", text: $model.projectID).autocapitalization(.none).disableAutocorrection(true)
                HStack {
                    Button("Check") { send("projectCheck", ["projectID": model.projectID]) }
                    Spacer()
                    Button("Build debug") { send("buildStart", ["projectID": model.projectID, "configuration": "debug"]) }
                }.disabled(model.busy || model.projectID.isEmpty)
                TextField("Task ID (build / install)", text: $model.taskID).autocapitalization(.none).disableAutocorrection(true)
                HStack {
                    Button("Read task events") { send("buildAttach", ["taskID": model.taskID, "afterSeq": 0, "waitMilliseconds": 1000]) }
                    Spacer()
                    Button("Cancel task") { send("buildCancel", ["taskID": model.taskID]) }
                }.disabled(model.busy || model.taskID.isEmpty)
                TextField("Artifact ID from build events", text: $model.artifactID).autocapitalization(.none).disableAutocorrection(true)
                TextField("Artifact SHA-256 from build events", text: $model.artifactDigest).autocapitalization(.none).disableAutocorrection(true)
                Button("Review installation…") { send("installPackage", ["artifactID": model.artifactID, "digest": model.artifactDigest]) }
                    .disabled(model.busy || model.artifactID.isEmpty || model.artifactDigest.isEmpty)
                Button("Installed packages") { send("installationList", [:]) }.disabled(model.busy)
            }
            Section(header: Text("Operation / request")) {
                Picker("Operation", selection: $selected) {
                    ForEach(operationNames, id: \.self) { Text($0).tag($0) }
                }
                Button("Load real request example") {
                    if let entry = try? DevelopmentOperations.entries().first(where: { $0.operation.rawValue == selected }),
                       let bytes = try? JSONCoding.encoder(pretty: true).encode(entry.example),
                       let text = String(data: bytes, encoding: .utf8) { requestJSON = text }
                    else if DevelopmentOperations.files.contains(selected),
                            let schema = try? DevelopmentOperations.schema(selected),
                            let rows = schema["operations"] as? [[String: Any]],
                            let sample = rows.first?["example"],
                            let bytes = try? JSONSerialization.data(withJSONObject: sample, options: [.prettyPrinted, .sortedKeys]),
                            let text = String(data: bytes, encoding: .utf8) { requestJSON = text }
                }
                TextEditor(text: $requestJSON).font(.system(.caption, design: .monospaced)).frame(minHeight: 180)
                Button("Run request / review approval…") { model.run(operation: selected, json: requestJSON) }.disabled(model.busy)
                Button("Show schema") { model.run(operation: "schema", json: "{}") }.disabled(model.busy)
                if model.busy {
                    ProgressView("Waiting (bounded)…")
                    Button("Invalidate this local wait") { model.invalidateCurrentWait() }
                    Text("This does not cancel an already-submitted remote task. Use its explicit task cancel operation, or reconcile status before retrying.").font(.caption).foregroundColor(.secondary)
                }
            }
            Section(header: Text("Result (untrusted data)")) {
                Text(model.result).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
            }
            Section(header: Text("Recent requests (in memory only)")) {
                ForEach(Array(model.history.enumerated()), id: \.offset) { _, line in Text(line).font(.caption) }
            }
            Section {
                Text("The isolated daemon, workers, development extensions, entitlements, toolchain/SDK and installation backend must actually be present. Unsupported devices fail with their real service error. No installed original Apelin is used. No runtime capability is inferred from a build flag.").font(.caption).foregroundColor(.secondary)
            }
        }
        .navigationTitle("Development Center")
    }
}
