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
//  Why the old path could fail there: SwiftUI's `.fileImporter` opens the
//  document picker in IN-PLACE mode. The URL it hands back is the file's
//  original location inside `com~apple~CloudDocs`, reachable only through a
//  security-scoped grant that the app must activate itself and then read
//  through `NSFileCoordinator`. Every one of those steps can fail on a cloud
//  file — a grant that does not stick in an async task, provider metadata that
//  still says "not downloaded", a coordinated read that never materializes —
//  and the chip reports all of them with the same "下载失败" text, so a working
//  file looks broken.
//
//  `asCopy: true` removes the whole class of failures: the picker copies the
//  selection into the app's own container, and for an iCloud item iOS
//  downloads it first, showing its own progress in the picker. What the
//  delegate receives is a plain local file the app already owns — no security
//  scope, no provider metadata, no coordination, nothing to time out.
//
//  (Reference: TrollFools, which injects dylibs picked from iCloud Drive, uses
//  the same SwiftUI `.fileImporter`. What actually makes its cloud reads work
//  is the `com.apple.private.security.storage.iCloudDrive` entitlement —
//  a TrollStore-only privilege this app cannot carry. Copying through the
//  picker is the public-API equivalent.)
//

import SwiftUI
import UniformTypeIdentifiers

/// `UIDocumentPickerViewController` in copy mode, as a SwiftUI sheet.
///
/// The picker is presented inside `.sheet`, so `onPick` / `onCancel` both run
/// while the picker is still up; the caller dismisses by clearing the binding.
struct DocumentPickerAsCopy: UIViewControllerRepresentable {
    let contentTypes: [UTType]
    var allowsMultipleSelection: Bool = true
    let onPick: ([URL]) -> Void
    let onCancel: () -> Void

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        // `asCopy: true` is the entire point of this wrapper — see the file
        // header. `forOpeningContentTypes:asCopy:` is iOS 14+.
        let controller = UIDocumentPickerViewController(
            forOpeningContentTypes: contentTypes,
            asCopy: true
        )
        controller.allowsMultipleSelection = allowsMultipleSelection
        controller.delegate = context.coordinator
        return controller
    }

    func updateUIViewController(_ controller: UIDocumentPickerViewController, context: Context) {
        // The selection set is fixed for the lifetime of one presentation.
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        private let parent: DocumentPickerAsCopy

        init(_ parent: DocumentPickerAsCopy) { self.parent = parent }

        func documentPicker(_ controller: UIDocumentPickerViewController,
                            didPickDocumentsAt urls: [URL]) {
            parent.onPick(urls)
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            parent.onCancel()
        }
    }
}