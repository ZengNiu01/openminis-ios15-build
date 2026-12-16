import UIKit
import QuartzCore

/// Accessible material confirmation card; actions and authorization remain unchanged.
@MainActor final class DevelopmentConfirmationController: UIViewController {
    private let expiresAt: Date
    private let countdown = UILabel()
    private let countdownRing = CAShapeLayer()
    private var totalSeconds: TimeInterval = 1
    private var ticker: Timer?
    private var deadlineObserver: NSObjectProtocol?
    private let heading: String
    private let detail: String
    private let decision: (Bool) -> Void
    private let allowSession: (() -> Void)?
    private let awaitChatAgreement: (() -> Void)?
    init(title: String, detail: String, expiresAt: Date = Date().addingTimeInterval(InteractionTiming.confirmationSeconds), allowSession: (() -> Void)? = nil, awaitChatAgreement: (() -> Void)? = nil, decision: @escaping (Bool) -> Void) {
        self.expiresAt = expiresAt
        totalSeconds = max(1, expiresAt.timeIntervalSinceNow)
        heading = title; self.detail = detail; self.decision = decision; self.allowSession = allowSession; self.awaitChatAgreement = awaitChatAgreement
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .overFullScreen
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor.black.withAlphaComponent(0.28)
        let card = UIVisualEffectView(effect: UIAccessibility.isReduceTransparencyEnabled ? nil : UIBlurEffect(style: .systemUltraThinMaterial))
        if UIAccessibility.isReduceTransparencyEnabled { card.backgroundColor = .secondarySystemBackground }
        card.layer.cornerRadius = 26; card.clipsToBounds = true
        card.layer.borderWidth = 0.5; card.layer.borderColor = UIColor.separator.withAlphaComponent(0.3).cgColor
        card.translatesAutoresizingMaskIntoConstraints = false; view.addSubview(card)
        let title = UILabel(); title.text = heading; title.textColor = .label
        title.font = .preferredFont(forTextStyle: .title3); title.adjustsFontForContentSizeCategory = true; title.numberOfLines = 0
        let body = UITextView(); body.text = detail; body.textColor = .secondaryLabel; body.backgroundColor = .clear
        body.font = .preferredFont(forTextStyle: .body); body.adjustsFontForContentSizeCategory = true
        body.isEditable = false; body.isSelectable = true
        body.textContainerInset = UIEdgeInsets(top: 8, left: 0, bottom: 8, right: 0)
        let cancel = button("取消", color: .secondaryLabel) { [weak self] in self?.decision(false) }
        let allow = button("同意一次", color: .systemBlue) { [weak self] in self?.decision(true) }
        let buttons = UIStackView(arrangedSubviews: [cancel, allow]); buttons.axis = .horizontal
        buttons.distribution = .fillEqually; buttons.spacing = 10
        countdown.font = .monospacedDigitSystemFont(ofSize: 13, weight: .medium)
        countdown.textColor = .secondaryLabel
        var rows: [UIView] = [title, countdown, body]
        if let allowSession { rows.append(button("本会话始终允许", color: .systemBlue, action: allowSession)) }
        if let awaitChatAgreement { rows.append(button("回复同意后此会话不再弹窗确认", color: .systemBlue, action: awaitChatAgreement)) }
        rows.append(buttons)
        let stack = UIStackView(arrangedSubviews: rows); stack.axis = .vertical; stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false; card.contentView.addSubview(stack)
        let preferredBodyHeight = body.heightAnchor.constraint(equalTo: view.heightAnchor, multiplier: 0.28)
        preferredBodyHeight.priority = .defaultHigh
        let preferredCardWidth = card.widthAnchor.constraint(equalTo: view.widthAnchor, multiplier: 0.9)
        preferredCardWidth.priority = .defaultHigh
        NSLayoutConstraint.activate([
            card.centerXAnchor.constraint(equalTo: view.centerXAnchor), card.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            preferredCardWidth, card.widthAnchor.constraint(lessThanOrEqualToConstant: 600),
            card.topAnchor.constraint(greaterThanOrEqualTo: view.safeAreaLayoutGuide.topAnchor, constant: 12),
            card.bottomAnchor.constraint(lessThanOrEqualTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -12),
            stack.leadingAnchor.constraint(equalTo: card.contentView.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: card.contentView.trailingAnchor, constant: -20),
            stack.topAnchor.constraint(equalTo: card.contentView.topAnchor, constant: 22),
            stack.bottomAnchor.constraint(equalTo: card.contentView.bottomAnchor, constant: -18),
            body.heightAnchor.constraint(greaterThanOrEqualToConstant: 80), preferredBodyHeight
        ])
    }
    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        updateDeadline()
        ticker?.invalidate()
        ticker = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.updateDeadline() }
        }
        deadlineObserver = NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification,
            object: nil, queue: .main) { [weak self] _ in Task { @MainActor in self?.updateDeadline() } }
    }
    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        ticker?.invalidate(); ticker = nil
        if let deadlineObserver { NotificationCenter.default.removeObserver(deadlineObserver) }
        deadlineObserver = nil
    }
    private func updateDeadline() {
        let remaining = max(0, Int(ceil(expiresAt.timeIntervalSinceNow)))
        countdown.text = String(format: "剩余 %d:%02d", remaining / 60, remaining % 60)
        countdown.textColor = remaining <= 10 ? .systemOrange : .secondaryLabel
        countdownRing.strokeColor = (remaining <= 10 ? UIColor.systemOrange : UIColor.systemTeal).cgColor
        countdownRing.strokeEnd = CGFloat(min(1, max(0, Double(remaining) / max(1, totalSeconds))))
        if remaining == 0 { ticker?.invalidate(); ticker = nil; decision(false) }
    }
    private func button(_ title: String, color: UIColor, action: @escaping () -> Void) -> UIButton {
        let control = UIButton(type: .system)
        control.setTitle(title, for: .normal); control.setTitleColor(color, for: .normal)
        control.titleLabel?.font = .preferredFont(forTextStyle: .headline)
        control.titleLabel?.adjustsFontForContentSizeCategory = true
        control.titleLabel?.numberOfLines = 0; control.titleLabel?.textAlignment = .center
        control.contentEdgeInsets = UIEdgeInsets(top: 14, left: 12, bottom: 14, right: 12)
        control.heightAnchor.constraint(greaterThanOrEqualToConstant: 50).isActive = true
        control.layer.cornerRadius = 16; control.clipsToBounds = true
        control.layer.borderWidth = 0.5; control.layer.borderColor = UIColor.separator.withAlphaComponent(0.25).cgColor
        if UIAccessibility.isReduceTransparencyEnabled { control.backgroundColor = .tertiarySystemBackground }
        else {
            let glass = UIVisualEffectView(effect: UIBlurEffect(style: .systemThinMaterial))
            glass.isUserInteractionEnabled = false; glass.translatesAutoresizingMaskIntoConstraints = false
            control.insertSubview(glass, at: 0)
            NSLayoutConstraint.activate([glass.leadingAnchor.constraint(equalTo: control.leadingAnchor),
                glass.trailingAnchor.constraint(equalTo: control.trailingAnchor), glass.topAnchor.constraint(equalTo: control.topAnchor),
                glass.bottomAnchor.constraint(equalTo: control.bottomAnchor)])
        }
        control.addAction(UIAction { _ in action() }, for: .touchUpInside)
        return control
    }
}
