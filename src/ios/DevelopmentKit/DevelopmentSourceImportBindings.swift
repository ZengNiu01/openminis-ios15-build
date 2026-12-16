// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import ApelinProtocol

/// Persistent ownership survives a view closing or app restart. The caller SID
/// is from MinisDevRequest, never a JSON project/session argument.
@MainActor enum DevelopmentSourceImportBindings {
    private static let key = "developmentKit.sourceImportTasks"
    static func remember(_ handle: TaskHandle, sid: String, previous: String?) {
        var rows = UserDefaults.standard.dictionary(forKey: key) as? [String: [String: String]] ?? [:]
        rows[handle.taskID.rawValue] = ["sid": sid, "previous": previous ?? ""]
        UserDefaults.standard.set(rows, forKey: key)
        DevelopmentTaskStore.shared.add(handle, title: "导入聊天源码归档", projectID: previous)
    }
    static func inspect(_ batch: TaskEventBatch, sid: String?) throws -> [String: Any]? {
        guard let rows = UserDefaults.standard.dictionary(forKey: key) as? [String: [String: String]],
              let owner = rows[batch.taskID.rawValue] else { return nil }
        // Manual Development Center may observe tasks, but never adopts a
        // chat's imported project. Only the original scoped chat can bind it.
        guard let sid else { return nil }
        guard owner["sid"] == sid else {
            throw MinisDevFailure(code: "import_task_scope", message: "源码导入任务只能由真实发起会话读取和绑定。")
        }
        // A handle or intermediate result is never enough. The successful
        // terminal state's own result must carry the committed project identity.
        guard batch.state == .succeeded,
              let payload = batch.events.last(where: { $0.kind == "state" && $0.payload?["state"]?.stringValue == "succeeded" })?.payload,
              let result = payload["result"]?["sourceArchive"],
              let id = result["projectID"]?.stringValue,
              let name = result["name"]?.stringValue else { return nil }
        if result["importedIntoExistingProject"]?.boolValue == true {
            guard id == owner["previous"] else {
                throw MinisDevFailure(code: "import_project_scope", message: "导入结果与原项目身份不符；会话保持原绑定。")
            }
            // Existing project's kind, display name, settings and selection are
            // already authoritative. Do not replace its record or bind anew.
            return ["projectID": id, "bound": false, "bindingUnchanged": true,
                    "importedIntoExistingProject": true, "sessionID": sid,
                    "buildState": result["buildState"]?.stringValue ?? "sourceImportedNeedsBuildConfiguration"]
        }
        if let previous = owner["previous"], !previous.isEmpty, previous != id {
            // A task started by an older worker must not move a bound chat to
            // its newly-created project after the client has been updated.
            return ["projectID": id, "bound": false, "bindingUnchanged": true,
                    "reason": "旧导入任务返回了其他项目；会话保持原项目，请更新原生服务后在当前项目重新导入。"]
        }
        let store = DevelopmentWorkspaceStore.shared
        let current = store.projectID(for: sid) ?? ""
        guard current == (owner["previous"] ?? "") || current == id else {
            return ["projectID": id, "bound": false, "reason": "会话绑定已改变，保留较新的绑定；导入项目仍可通过projectList读取。"]
        }
        let project = DevelopmentProject(id: id, name: name, path: result["path"]?.stringValue ?? "",
                                         displayName: name, kind: "workspace", automaticallyNamed: false,
                                         created: Date().timeIntervalSince1970)
        store.acceptImported(project)
        store.bind(sessionID: sid, projectID: id)
        return ["projectID": id, "bound": true, "sessionID": sid,
                "buildState": result["buildState"]?.stringValue ?? "sourceImportedNeedsBuildConfiguration"]
    }
    static func checkOwner(taskID: String, sid: String?) throws {
        let rows = UserDefaults.standard.dictionary(forKey: key) as? [String: [String: String]] ?? [:]
        if let owner = rows[taskID], owner["sid"] != sid {
            throw MinisDevFailure(code: "import_task_scope", message: "不能读取或取消另一会话的源码导入任务。")
        }
    }
}
