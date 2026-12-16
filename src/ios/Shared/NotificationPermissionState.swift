import Foundation
import UIKit
import UserNotifications

/// One source of truth for "may this app post a system notification right now?"
///
/// Why this exists: `backgroundNotificationsEnabled` defaults to **true**
/// (an absent key reads as on), but the only code that ever called
/// `requestAuthorization` was a button on the background-settings page. A user
/// who never opened that page therefore had the toggle on, a `.notDetermined`
/// authorization, and every task-completion / approval / failure notice was
/// dropped by the delivery guard in `SessionAttentionCenter.notify(_:)` — with
/// no system prompt and no explanation. The same silent drop happened after a
/// denial: the settings hint only appeared if that page was opened and the
/// "allow" button pressed again.
///
/// This type asks at the first real delivery (and once at launch when the
/// toggle is on), keeps the live status for the UI, and publishes a one-time
/// in-app card when the system says no, so "notifications do nothing" becomes
/// a visible, explainable state instead of silence.
@MainActor
final class NotificationPermissionState: ObservableObject {
    static let shared = NotificationPermissionState()

    enum Status: String, Sendable {
        case unknown
        case notDetermined
        case denied
        case authorized
        case provisional
        case ephemeral

        init(_ raw: UNAuthorizationStatus) {
            switch raw {
            case .notDetermined: self = .notDetermined
            case .denied: self = .denied
            case .authorized: self = .authorized
            case .provisional: self = .provisional
            case .ephemeral: self = .ephemeral
            @unknown default: self = .unknown
            }
        }

        /// The only states in which `UNUserNotificationCenter.add` shows anything.
        var isDeliverable: Bool {
            self == .authorized || self == .provisional || self == .ephemeral
        }

        var title: String {
            switch self {
            case .unknown: return "尚未读取"
            case .notDetermined: return "尚未请求"
            case .denied: return "已被系统关闭"
            case .authorized: return "已允许"
            case .provisional: return "临时静默投递"
            case .ephemeral: return "临时允许"
            }
        }

        var explanation: String {
            switch self {
            case .unknown: return "正在读取系统通知设置。"
            case .notDetermined: return "还没有向系统请求通知权限，因此任务完成、需要确认或异常时不会出现系统通知。"
            case .denied: return "系统已拒绝本应用的通知。请在系统设置中打开“通知”→“Minis”，允许提醒；应用内提示不受影响。"
            case .authorized: return "任务完成、需要确认或异常时可以发送系统通知。"
            case .provisional: return "通知会静默进入通知中心，不会弹出横幅；可在系统设置中改为显著提醒。"
            case .ephemeral: return "系统临时允许通知；权限可能随系统状态收回。"
            }
        }
    }

    enum PromptReason {
        /// First launch with the task-notification toggle on.
        case launch
        /// A real event was about to be delivered and no decision existed yet.
        case delivery
        /// The user tapped the settings row.
        case userGesture
    }

    @Published private(set) var status: Status = .unknown
    @Published private(set) var lastChecked: Date?
    @Published private(set) var lastPrompt: Date?
    /// The system's own reason when a request was refused outright. A platform
    /// application, for example, is never listed under Settings > Notifications
    /// and answers with `UNErrorCode.notificationsNotAllowed`.
    @Published private(set) var lastError: String?

    private var requestInFlight = false
    private var didPromptAtLaunch = false
    /// A denied system notification explains itself at most once per install;
    /// the in-app card stays dismissible and the settings row keeps the state.
    private static let deniedHintKey = "notifications.permission.deniedHintShown.v1"
    /// The system can keep reporting `.notDetermined` after the user answered —
    /// a rejected registration never becomes "authorized". Remembering that we
    /// already asked is what stops the prompt from reappearing every launch.
    private static let promptedKey = "notifications.permission.prompted.v1"

    // MARK: - Reading

    func note(_ status: Status) {
        self.status = status
        self.lastChecked = Date()
    }

    func refresh(completion: ((Status) -> Void)? = nil) {
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            let resolved = Status(settings.authorizationStatus)
            DispatchQueue.main.async {
                self.note(resolved)
                completion?(resolved)
            }
        }
    }

    /// Refreshes on foreground so a change made in system Settings is picked up
    /// without relaunching the app.
    func refreshOnActivation() {
        refresh()
    }

    private var activationObserver: NSObjectProtocol?

    /// Keeps `status` honest after the user changes notifications in system
    /// Settings. Registered once from `didFinishLaunching`.
    func observeActivation() {
        guard activationObserver == nil else { return }
        activationObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    // MARK: - Asking

    /// Requests authorization only when the system has never asked, at most once
    /// per install, and never while another prompt is in flight.
    ///
    /// The system prompt may be asked once. If `usernotificationsd` still reports
    /// `.notDetermined` afterwards (rejected registration, or an entitlement the
    /// device refuses), asking again only re-shows the same alert on every launch
    /// and on every delivery, which is what this guards against: after the first
    /// ask, only an explicit settings gesture may ask again.
    /// `completion` receives the status that resulted, on the main actor.
    func ensureAuthorization(reason: PromptReason, completion: ((Status) -> Void)? = nil) {
        if reason == .launch, didPromptAtLaunch { refresh(completion: completion); return }
        if reason == .launch { didPromptAtLaunch = true }
        refresh { current in
            switch current {
            case .notDetermined, .unknown:
                let alreadyAsked = UserDefaults.standard.bool(forKey: Self.promptedKey)
                guard reason == .userGesture || (reason == .launch && !alreadyAsked) else {
                    // Delivery never prompts, and a launch after the first ask
                    // stays silent: explain once in-app instead of re-asking.
                    self.explainDeniedOnce()
                    completion?(current)
                    return
                }
                guard !self.requestInFlight else { completion?(current); return }
                self.requestInFlight = true
                UserDefaults.standard.set(true, forKey: Self.promptedKey)
                UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { granted, error in
                    DispatchQueue.main.async {
                        self.requestInFlight = false
                        self.lastPrompt = Date()
                        if let error {
                            self.lastError = "系统拒绝注册通知：\(error.localizedDescription)"
                        }
                        self.refresh { resolved in
                            if error != nil || !granted || !resolved.isDeliverable {
                                self.explainDeniedOnce()
                            }
                            completion?(resolved)
                        }
                    }
                }
            case .denied:
                self.explainDeniedOnce()
                completion?(current)
            default:
                completion?(current)
            }
        }
    }

    // MARK: - Explaining

    /// A single in-app card (no system notification — that is what is blocked)
    /// so the user learns why task notices were silent, with the fix in words.
    func explainDeniedOnce() {
        guard status == .denied || status == .notDetermined else { return }
        guard !UserDefaults.standard.bool(forKey: Self.deniedHintKey) else { return }
        UserDefaults.standard.set(true, forKey: Self.deniedHintKey)
        SessionAttentionCenter.shared.publish(
            sessionID: nil,
            kind: "permission",
            title: "系统通知未生效",
            message: "任务完成、需要确认或异常时会发送通知，但系统尚未允许本应用通知。请在系统设置中允许“Minis”的通知；应用内提示不受影响。",
            key: "notification-permission",
            system: false
        )
    }
}
