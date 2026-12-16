// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import ApelinProtocol

/// iOS Files can vend a directory as a coordinated upload archive. Only this
/// user-selected directory is read; the temporary archive is NOT an inbox path.
/// Actual import is still SDKImport(.file) through DevelopmentAPI's FD/approval.
enum DevelopmentEnvironmentFolderImport {
    private static func archive(_ url: URL) async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                var coordinationError: NSError?
                var outcome: Result<URL, Error>?
                let coordinator = NSFileCoordinator(filePresenter: nil)
                coordinator.coordinate(readingItemAt: url, options: .forUploading, error: &coordinationError) { upload in
                    do {
                        guard (try upload.resourceValues(forKeys: [.isRegularFileKey])).isRegularFile == true else {
                            throw DevelopmentEnvironmentError.invalidFile
                        }
                        let target = FileManager.default.temporaryDirectory
                            .appendingPathComponent("DevelopmentEnvironment-" + UUID().uuidString + ".zip")
                        try FileManager.default.copyItem(at: upload, to: target)
                        outcome = .success(target)
                    } catch { outcome = .failure(error) }
                }
                continuation.resume(with: outcome ?? .failure(coordinationError ?? CocoaError(.fileReadUnknown) as NSError))
            }
        }
    }
    @MainActor static func send(_ url: URL) async throws -> TaskHandle {
        let prepared = try await archive(url)
        defer { try? FileManager.default.removeItem(at: prepared) }
        try Task.checkCancellation()
        return try await DevelopmentAPI.send(SDKImportRequest(source: .file(DescriptorSlot(index: 0))), inputURL: prepared)
    }
}
