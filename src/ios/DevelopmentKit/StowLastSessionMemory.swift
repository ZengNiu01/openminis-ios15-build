// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// Per-project memory of the last chat the user left while that project was
/// selected. The docked mode in the compact layout is a place, not a single
/// chat: leaving a project and coming back should put the strip back on the
/// chat that was there, and only fall back to the project's first session when
/// nothing was ever opened (or the remembered one is gone).
///
/// UserDefaults on purpose: this is a small UI preference, it must survive the
/// app being killed while a background agent runs, and it must not take part in
/// iCloud sync (per-device reading position is noise on other devices).
enum StowLastSessionMemory {
    private static let prefix = "stow.lastSession."
    /// Project id key for "no project selected" (the General Chat scope).
    private static let generalScope = "__general__"
    private static let maxAge: TimeInterval = 60 * 60 * 24 * 90

    private static func key(_ projectID: String?) -> String {
        prefix + (projectID?.isEmpty == false ? projectID! : generalScope)
    }

    private struct Record: Codable {
        let sessionID: String
        let savedAt: Date
    }

    static func remember(_ sessionID: String, for projectID: String?) {
        guard !sessionID.isEmpty, !sessionID.hasPrefix("remote:") else { return }
        let record = Record(sessionID: sessionID, savedAt: Date())
        guard let data = try? JSONEncoder().encode(record) else { return }
        UserDefaults.standard.set(data, forKey: key(projectID))
    }

    /// The remembered chat, if it is still around. `isKnown` is supplied by the
    /// caller (it owns the loaded session list) so a deleted session silently
    /// falls through to the caller's fallback instead of showing a dead route.
    static func recall(for projectID: String?, isKnown: (String) -> Bool) -> String? {
        guard let data = UserDefaults.standard.data(forKey: key(projectID)),
              let record = try? JSONDecoder().decode(Record.self, from: data) else { return nil }
        guard Date().timeIntervalSince(record.savedAt) < maxAge else {
            UserDefaults.standard.removeObject(forKey: key(projectID))
            return nil
        }
        guard isKnown(record.sessionID) else { return nil }
        return record.sessionID
    }

    static func forget(for projectID: String?) {
        UserDefaults.standard.removeObject(forKey: key(projectID))
    }
}