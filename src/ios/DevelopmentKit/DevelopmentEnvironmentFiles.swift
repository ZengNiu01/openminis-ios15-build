// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Darwin
import ApelinCore
import ApelinProtocol

/// Installed by the route owner. This is NOT an alternate transport: the closure
/// must call the same DevelopmentAPI/runtime validation and approval path.
@MainActor enum DevelopmentEnvironmentFileBridge {
    typealias InputSender = @MainActor (AppOperation, JSONValue, OwnedDescriptor) async throws -> JSONValue
    static var sendWithInput: InputSender?
    /// Optional host override; it must retain runtime approval and use the
    /// selected security scope. The default below coordinates a temporary ZIP.
    static var importSDKFolder: (@MainActor (URL) async throws -> TaskHandle)?
    static func importFolder(_ url: URL) async throws -> TaskHandle {
        if let custom = importSDKFolder { return try await custom(url) }
        return try await DevelopmentEnvironmentFolderImport.send(url)
    }

    static func send<R: OperationRequest>(_ request: R, file: DevelopmentEnvironmentOpenedFile) async throws -> R.Response {
        if let sender = sendWithInput {
            guard let duplicate = OwnedDescriptor.duplicating(file.descriptor.rawValue) else { throw DevelopmentEnvironmentError.invalidFile }
            let result = try await sender(R.operation, JSONValue(encoding: request), duplicate)
            return try result.decode(R.Response.self)
        }
        // The main thread's facade opens/transfers the real FD through its runtime.
        // An installed descriptor hook above avoids reopening altogether.
        try file.validateURLIdentity()
        return try await DevelopmentAPI.send(request, inputURL: file.inputURL)
    }
}

/// Retains the selected file and security scope between inspection and import.
/// Descriptor hooks reuse this FD; the standard URL facade revalidates identity.
final class DevelopmentEnvironmentOpenedFile {
    let descriptor: OwnedDescriptor
    let fileName: String
    let transferKind: TransferKind?
    let inputURL: URL
    private let scoped: Bool

    init(url: URL) throws {
        let scoped = url.startAccessingSecurityScopedResource()
        let fd = Darwin.open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else {
            if scoped { url.stopAccessingSecurityScopedResource() }
            throw DevelopmentEnvironmentError.invalidFile
        }
        let owned = OwnedDescriptor(adopting: fd)
        var metadata = stat()
        guard fstat(fd, &metadata) == 0, metadata.st_mode & S_IFMT == S_IFREG else {
            if scoped { url.stopAccessingSecurityScopedResource() }
            throw DevelopmentEnvironmentError.invalidFile
        }
        self.descriptor = owned
        self.fileName = url.lastPathComponent
        self.transferKind = TransferKind(fileName: url.lastPathComponent)
        self.inputURL = url; self.scoped = scoped
    }
    func validateURLIdentity() throws {
        var held = stat(), current = stat()
        guard fstat(descriptor.rawValue, &held) == 0, lstat(inputURL.path, &current) == 0,
              current.st_mode & S_IFMT == S_IFREG, held.st_dev == current.st_dev, held.st_ino == current.st_ino else {
            throw DevelopmentEnvironmentError.invalidFile
        }
    }
    deinit { if scoped { inputURL.stopAccessingSecurityScopedResource() } }
}

@MainActor enum DevelopmentEnvironmentFiles {
    /// Export paths are untrusted service data. Share only a regular file inside
    /// THIS linked environment's real Exports directory, never an arbitrary path.
    static func shareURL(_ export: TransferExport) -> URL? {
        let folder = DataFolder(home: RoothideRoot.mobileHome(for: Bundle.main.bundlePath))
        let base = folder.exports.resolvingSymlinksInPath().standardizedFileURL
        let url = URL(fileURLWithPath: export.path).resolvingSymlinksInPath().standardizedFileURL
        guard url.path.hasPrefix(base.path + "/"),
              url.lastPathComponent == export.fileName,
              (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { return nil }
        return url
    }
}
