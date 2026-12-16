import Foundation

/// Remembers the session that was actually running when Minis last left the
/// foreground, so a cold launch can continue it after its chat has loaded.
///
/// Only a real run marks it: `isProcessing` flips on when the agent loop
/// starts and off when the turn really ends (a compaction pause keeps the
/// marker). A normal completion clears it, so a later cold launch does not
/// re-open a finished session on its own. The marker is consumed once, and
/// only when the loaded history still reports `canResume` — the chat remains
/// the authority on whether there is anything to continue.
@MainActor
final class LaunchResumeCoordinator {
    static let shared = LaunchResumeCoordinator()
    private let sessionKey = "minis.launchResume.session"
    private let stampKey = "minis.launchResume.stamp"
    /// A marker older than this is not worth auto-continuing: the user has
    /// almost certainly moved on. One day is deliberately generous.
    private let maxAge: TimeInterval = 24 * 60 * 60

    private init() {}

    func note(sessionID: String?, running: Bool) {
        let defaults = UserDefaults.standard
        guard let sessionID, !sessionID.isEmpty else { return }
        if running {
            defaults.set(sessionID, forKey: sessionKey)
            defaults.set(Date().timeIntervalSince1970, forKey: stampKey)
        } else if defaults.string(forKey: sessionKey) == sessionID {
            defaults.removeObject(forKey: sessionKey)
            defaults.removeObject(forKey: stampKey)
        }
    }

    /// The recorded session, if any, without consuming it. ContentView uses
    /// this to open the right chat on a cold launch; the chat itself decides
    /// whether it is really resumable.
    func pendingSessionID() -> String? {
        let defaults = UserDefaults.standard
        guard let sid = defaults.string(forKey: sessionKey), !sid.isEmpty else { return nil }
        let stamp = defaults.double(forKey: stampKey)
        guard stamp > 0, Date().timeIntervalSince1970 - stamp <= maxAge else { return nil }
        return sid
    }

    /// True at most once per recorded run, and only for that exact session.
    func consume(sessionID: String) -> Bool {
        let defaults = UserDefaults.standard
        guard defaults.string(forKey: sessionKey) == sessionID else { return false }
        let stamp = defaults.double(forKey: stampKey)
        defaults.removeObject(forKey: sessionKey)
        defaults.removeObject(forKey: stampKey)
        guard stamp > 0, Date().timeIntervalSince1970 - stamp <= maxAge else { return false }
        return true
    }
}
