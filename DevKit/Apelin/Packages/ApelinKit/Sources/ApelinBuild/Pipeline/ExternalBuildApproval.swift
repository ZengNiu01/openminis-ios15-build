import ApelinCore
import ApelinProject
import ApelinProtocol
import Foundation

/// An external build has no declarative compiler recipe. Bind its reviewed
/// manifest, interpreter, arguments and entry script bytes instead. The script
/// can still read project dependencies, just like a normal build reads sources.
enum ExternalBuildApproval {
    static func digests(manifest: JSONDocument, root: URL) throws -> DescriptionDigests {
        guard let declaration = try ExternalBuildDeclaration.read(manifest, root: root) else {
            throw ApelinError(.badRequest, "workspace declares no external build script")
        }
        let script = try ProjectFiles.read(declaration.script, in: root)
        var members = JSONObject()
        members["format"] = .string("minis.external-build-approval.v1")
        members["manifest"] = manifest
        members["scriptSHA256"] = .string(CanonicalJSON.sha256Tag(script))
        members["interpreter"] = .string(declaration.interpreter.rawValue)
        members["arguments"] = .array(declaration.arguments.map { .string($0) })
        let binding: JSONDocument = .object(members)
        let build = CanonicalJSON.digest(binding)
        var packageMembers = JSONObject()
        packageMembers["format"] = .string("minis.external-package-intent.v1")
        packageMembers["manifest"] = manifest
        return DescriptionDigests(build: build, packaging: CanonicalJSON.digest(.object(packageMembers)))
    }
    static func verify(_ approved: String?, root: URL) throws {
        guard let approved else { return } // native interactive callers retain their existing approval path
        guard let manifest = Workspace.manifest(at: root), try digests(manifest: manifest, root: root).build == approved else {
            throw ApelinError(.denied, "The external build manifest or entry script changed after approval. Check and approve the new description before building.")
        }
    }
}
