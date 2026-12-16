import ApelinCore
import Foundation

/// Ordinary ZIP/TAR source archives are not Apelin transfer files. Imported bytes live in
/// the bound project's Source/ folder, or a new workspace only when unbound.
public struct SourceArchiveImportRequest: OperationRequest {
    public typealias Response = TaskHandle
    public static let operation = AppOperation.sourceArchiveImport
    public var source: DescriptorSlot
    public var fileName: String
    public var projectName: String
    /// Injected by the Minis host from the issuing chat, never by model JSON.
    public var targetProjectID: String?

    public init(source: DescriptorSlot, fileName: String, projectName: String, targetProjectID: String? = nil) {
        self.source = source
        self.fileName = fileName
        self.projectName = projectName
        self.targetProjectID = targetProjectID
    }
}

public struct SourceArchiveResult: Codable, Sendable, Equatable {
    public var projectID: String
    public var name: String
    public var path: String
    public var sourceRoot: String
    public var entries: Int
    public var detectedFiles: [String]
    /// Imported is not built. Only an existing reviewed declaration can enable build.
    public var buildState: String
    public var missing: [String]
}

public extension ApelinService {
    func sourceArchiveImport(_ request: SourceArchiveImportRequest,
                             descriptors: [OwnedDescriptor]) async throws -> TaskHandle {
        try await send(request, descriptors: descriptors)
    }
}
