// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import ApelinProtocol

/// Preferences belong to the app, never the tool payload. Missing values match
/// the native settings. Full is saved only by the owner-verified settings UI.
enum DevelopmentNativePermissions {
    struct Snapshot: Equatable, Sendable {
        let mode: ApprovalMode
        let asksBeforeScreen: Bool
    }

    static var current: Snapshot {
        let defaults = UserDefaults.standard
        return Snapshot(mode: ApprovalMode(rawValue: defaults.string(forKey: "agent.permissionMode") ?? "") ?? .relaxed,
            asksBeforeScreen: (defaults.object(forKey: "agent.asksBeforeScreen") as? Bool) ?? true)
    }

    static func checkUnchanged(_ snapshot: Snapshot) throws {
        guard current == snapshot else {
            throw MinisDevFailure(code: "permissions_changed", message: "权限设置在操作准备期间已变化，请重新提交；此次操作未发送。")
        }
    }

    static func isScreen(_ operation: String) -> Bool {
        ["captureScreen", "readUITree", "uiAction"].contains(operation)
    }
}
