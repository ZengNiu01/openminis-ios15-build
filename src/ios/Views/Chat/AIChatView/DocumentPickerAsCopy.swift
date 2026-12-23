//
//  DocumentPickerAsCopy.swift
//  Minis - chat attachments
//
//  [T-attachment-icloud-copy] Attachment picking must let iOS do the cloud
//  work.
//
//  Reported: picking a file from iCloud Drive in the composer still showed
//  "下载失败" even though that file was already downloaded to the device.
//
//  `asCopy: true` removes the whole class of failures: the picker copies the
//  selection into the app's own container, and for an iCloud item iOS
//  downloads it first, showing its own progress in the picker. What the
//  delegate receives is a plain local file the app already owns — no security
//  scope, no provider metadata, no coordination, nothing to time out.
//
//  [T-attachment-picker-present] The picker must be PRESENTED, not embedded.
//
//  The first cut wrapped `UIDocumentPickerViewController` in a
//  `UIViewControllerRepresentable` and put it inside SwiftUI's `.sheet`. iOS
//  showed the browsing UI and the bottom "打开" button, but tapping that button
//  did nothing at all — for local files as well as cloud ones.
//
//  Reason: the picker's confirm button runs its commit through the controller's
//  own presentation context (`presentingViewController`). Embedded as a sheet's
//  content view controller, that property is nil, so the commit path has
//  nowhere to go and the tap is swallowed. Presenting the picker the normal way
//  (a real modal from a live host) restores it.
//
//  So this file no longer exposes a representable. It presents the controller
//  itself from the top-most window controller, with a short retry because the
//  trigger is a SwiftUI `Menu` / `confirmationDialog` whose dismissal still
//  owns the presentation stack for a few frames.
//

import UIKit
import UniformTypeIdentifiers

private let pickerLog = AppLogger(category: "Picker")

final class DocumentPickerCoordinator: NSObject, UIDocumentPickerDelegate {
    private var onPick: (([URL]) -> Void)?
    private var onCancel: (() -> Void)?

    init(onPick: @escaping ([URL]) -> Void, onCancel: @escaping () -> Void) {
        self.onPick = onPick
        self.onCancel = onCancel
        super.init()
    }

    func documentPicker(_ controller: UIDocumentPickerViewController,
                        didPickDocumentsAt urls: [URL]) {
        let handler = onPick
        onPick = nil
        onCancel = nil
        DocumentPickerPresenter.release()
        pickerLog.info("[Picker] picked \(urls.count) item(s)")
        handler?(urls)
    }

    /// Presentation never landed (no window, or a modal that never cleared).
    /// Report it as a cancel so the caller's sheet flag cannot stay stuck true.
    func abort() {
        let handler = onCancel
        onPick = nil
        onCancel = nil
        handler?()
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        let handler = onCancel
        onPick = nil
        onCancel = nil
        controller.presentingViewController?.dismiss(animated: true)
        DocumentPickerPresenter.release()
        pickerLog.info("[Picker] cancelled")
        handler?()
    }
}

enum DocumentPickerPresenter {
    /// Strong reference: `UIDocumentPickerDelegate` is weak, and the picker
    /// outlives the SwiftUI view that asked for it.
    private static var coordinator: DocumentPickerCoordinator?

    static func present(contentTypes: [UTType],
                        allowsMultipleSelection: Bool = true,
                        onPick: @escaping ([URL]) -> Void,
                        onCancel: @escaping () -> Void) {
        guard coordinator == nil else {
            pickerLog.error("[Picker] present ignored: a picker is already up")
            return
        }
        let coord = DocumentPickerCoordinator(onPick: onPick, onCancel: onCancel)
        coordinator = coord
        attemptPresent(coord,
                       contentTypes: contentTypes,
                       allowsMultipleSelection: allowsMultipleSelection,
                       attempt: 0)
    }

    static func release() {
        coordinator = nil
    }

    private static func attemptPresent(_ coord: DocumentPickerCoordinator,
                                       contentTypes: [UTType],
                                       allowsMultipleSelection: Bool,
                                       attempt: Int) {
        guard coordinator === coord else { return }
        guard attempt < 24 else {
            pickerLog.error("[Picker] gave up: no host accepted the presentation")
            coordinator = nil
            coord.abort()
            return
        }
        guard let host = topPresentableHost() else {
            // The trigger menu / action sheet is still on its way out.
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 100_000_000)
                attemptPresent(coord, contentTypes: contentTypes,
                               allowsMultipleSelection: allowsMultipleSelection,
                               attempt: attempt + 1)
            }
            return
        }
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: contentTypes,
                                                    asCopy: true)
        picker.allowsMultipleSelection = allowsMultipleSelection
        picker.delegate = coord
        // Full screen avoids the iPad popover geometry and gives the picker the
        // whole window, exactly like Files does.
        picker.modalPresentationStyle = .fullScreen
        host.present(picker, animated: true)

        // UIKit refuses silently when the host is already presenting; verify
        // the modal really landed and retry on the next turn if it did not.
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 200_000_000)
            guard coordinator === coord else { return }
            if picker.presentingViewController == nil, picker.view.window == nil {
                attemptPresent(coord, contentTypes: contentTypes,
                               allowsMultipleSelection: allowsMultipleSelection,
                               attempt: attempt + 1)
            }
        }
    }

    /// Top-most controller that can actually take a modal. An alert (a SwiftUI
    /// `confirmationDialog` is one) means a dismissal is in flight: report
    /// "not ready" and let the caller retry instead of fighting it.
    private static func topPresentableHost() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        var window = scenes.first(where: { $0.activationState == .foregroundActive })?
            .windows.first(where: { $0.isKeyWindow })
        if window == nil {
            window = scenes.flatMap { $0.windows }.first(where: { $0.isKeyWindow })
        }
        if window == nil {
            window = scenes.flatMap { $0.windows }.first
        }
        guard var top = window?.rootViewController else { return nil }
        while let presented = top.presentedViewController {
            if presented is UIAlertController { return nil }
            if presented is UIDocumentPickerViewController { return nil }
            top = presented
        }
        return top
    }
}