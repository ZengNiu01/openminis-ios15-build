// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import ApelinCore
import ApelinProtocol

/// One descriptor policy shared by the native chat tool and guest CLI. Validate
/// the actual Codable source BEFORE opening anything under the caller's SID.
/// nativeFileRead alone also accepts the app's global READ-ONLY roots — shared,
/// memory, skills and each active external mount — and only ever gets a
/// read-only descriptor back: no write, no copy, no host path or inode in the
/// answer, and no other operation accepts those roots.
enum DevelopmentNativeInput {
    static let operations: Set<String> = ["toolchainSetup", "sdkImport", "transferInspect", "transferImport", "sourceArchiveImport", "nativeRunStart", "nativeFileRead", "installPackage", "toolHostCall"]

    /// Tool adapters sometimes materialize an optional string parameter as
    /// `""` even though the caller omitted it. Treat only an empty/whitespace
    /// value as absent; a nonempty path remains exact and is never trimmed or
    /// rewritten. Descriptor-bearing operations still fail below when their
    /// schema references index 0 but no real path was supplied.
    static func normalizedInputPath(_ value: String?) -> String? {
        guard let value, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return value
    }

    static func open(_ rawPath: String?, operation: String, json: String, ticket: MinisDevRequest) throws -> OwnedDescriptor? {
        let path = normalizedInputPath(rawPath)
        guard json.utf8.count <= 2 * 1024 * 1024 else {
            throw MinisDevFailure(code: "request_too_large", message: "JSON request exceeds 2 MiB.")
        }
        let value = try JSONCoding.decode(JSONValue.self, from: Data(json.utf8))
        guard case let .object(fields) = value else { throw MinisDevFailure(code: "bad_request", message: "json must be an object") }
        if operations.contains(operation) {
            let keys: Set<String>
            switch operation {
            case "nativeRunStart":
                // Decode only the tool's descriptor field before authenticated
                // runtime injection, never the full host request. executionID
                // is the existing tool UUID idempotency key, not host identity.
                keys = ["executionID", "projectID", "spec", "workingDirectory", "timeoutSeconds", "asRoot", "input", "outputName", "outputTarget"]
            // Dynamic extension tools: slots only. The descriptor is index 0,
            // the one this chat's input_path opened read-only for its session.
            case "toolHostCall": keys = ["sessionID", "tool", "arguments", "timeoutSeconds", "input", "output"]
        case "nativeFileRead": keys = ["input", "offset", "length", "encoding"]
            case "installPackage": keys = ["artifactID", "digest", "input"]
            default:
                guard let entry = try DevelopmentOperations.entries().first(where: { $0.operation.rawValue == operation }) else {
                    throw MinisDevFailure(code: "bad_request", message: "Unsupported input operation")
                }
                keys = entry.keys
            }
            guard Set(fields.keys).isSubset(of: keys) else {
                throw MinisDevFailure(code: "bad_request", message: "Unknown or host-only fields are refused before opening input.")
            }
        }
        // DescriptorSlot's synthesized decoder ignores unknown keys. The tool
        // boundary is stricter: only the exact {index:0} shape may open a file.
        if ["nativeRunStart", "nativeFileRead", "installPackage"].contains(operation), let input = fields["input"], input != .null {
            guard case let .object(slotFields) = input, Set(slotFields.keys) == ["index"],
                  case .number(0) = slotFields["index"] else {
                throw MinisDevFailure(code: "bad_request", message: "input must be exactly {index:0}")
            }
        }
        var slot: Int?
        switch operation {
        case "toolchainSetup":
            if case let .package(descriptor) = try value.decode(ToolchainSetupRequest.self).source { slot = descriptor.index }
        case "sdkImport":
            if case let .file(descriptor) = try value.decode(SDKImportRequest.self).source { slot = descriptor.index }
        case "transferInspect":
            if case let .file(descriptor) = try value.decode(TransferInspectRequest.self).source { slot = descriptor.index }
        case "transferImport":
            if case let .file(descriptor) = try value.decode(TransferImportRequest.self).source { slot = descriptor.index }
        case "sourceArchiveImport": slot = try value.decode(SourceArchiveImportRequest.self).source.index
        case "installPackage": slot = try value.decode(InstallPackageRequest.self).input?.index
        case "nativeRunStart":
            if case let .object(input) = fields["input"], case .number(0) = input["index"] { slot = 0 }
        case "nativeFileRead":
            let read = try value.decode(NativeFileReadRequest.self)
            guard read.offset >= 0, read.length > 0, read.length <= NativeFileReadRequest.maximumLength,
                  read.offset <= Int64.max - Int64(read.length) else {
                throw MinisDevFailure(code: "bad_request", message: "offset must be nonnegative and length must be 1...262144 without overflow")
            }
            slot = read.input.index
        case "toolHostCall":
            // Dynamic tools declare input attachments as [{index: 0}] on the
            // outer operation. This is the schema authority for whether this
            // call actually needs the optional input_path.
            let slots = try DevelopmentToolHostAttachments.slots(fields["input"])
            guard slots.count <= 1 else {
                throw MinisDevFailure(code: "bad_request", message: "一次toolHostCall最多接受一个input_path（descriptor index 0）。")
            }
            slot = slots.first?.index
        default: break
        }
        guard (slot == nil || slot == 0), (path != nil) == (slot != nil) else {
            throw MinisDevFailure(code: "bad_request", message: "input_path/--input is required exactly for a supported operation referencing descriptor index 0; other sources refuse it.")
        }
        guard let path else { return nil }
        guard !path.isEmpty, operations.contains(operation) else {
            throw MinisDevFailure(code: "bad_request", message: "input_path must name this chat's exact workspace/attachments/offloads/browser file, or for nativeFileRead a file under /var/minis/shared, /var/minis/memory, /var/minis/skills or an active /var/minis/mounts/<name>.")
        }
        // Pagination bounds allocation by the requested range, not file size.
        // Imports/install retain their existing 2 GiB input policy.
        let maximum: UInt64 = operation == "nativeFileRead" ? UInt64(Int64.max)
            : operation == "toolHostCall" ? UInt64(ToolHostBytesLimits.inputBytes) : 2 * 1024 * 1024 * 1024
        // nativeFileRead alone also accepts the app's global READ-ONLY roots:
        // shared/memory/skills and the user's mounted folders. They are opened
        // read-only and paged with pread (no copy, no host path, no inode in the
        // reply); no write, import, install or run descriptor accepts them, and
        // the per-chat four-bucket scope below is unchanged for everything else.
        if operation == "nativeFileRead", DevelopmentReadOnlyRoots.claims(path) {
            return try DevelopmentSessionInput.openReadOnly(path, ticket: ticket)
        }
        return try DevelopmentSessionInput.open(path, ticket: ticket, maximumBytes: maximum)
    }
}
