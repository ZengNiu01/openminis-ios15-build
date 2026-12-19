import Darwin
import MachO
import Foundation

/// Self-report for apelind's address space.
///
/// The app cannot inspect this daemon: `task_for_pid` returns
/// KERN_PROTECTION_FAILURE without the right entitlement, `proc_pid_rusage`
/// has no per-tag breakdown, and `proc_pidinfo`'s region flavour needs a
/// privileged caller on iOS 17. So the daemon describes itself into a file the
/// app can read — no new operation, no protocol change.
///
/// Two views, because they answer different questions:
///   - `task_vm_info`: phys_footprint vs resident vs compressed. This is the
///     number the jetsam report quotes.
///   - `mach_vm_region_recurse`: virtual size per vm tag, so MALLOC and IOKIT
///     can be told apart. Virtual size is NOT dirty memory — a large IOKIT
///     region with few dirty pages is reclaimable, which is exactly the
///     distinction that was missing.
enum VMRegions {

    static let fileName = "vm-summary.json"

    static func snapshot() -> [String: Any] {
        var out: [String: Any] = [:]
        out["generatedAt"] = ISO8601DateFormatter().string(from: Date())
        out["pid"] = Int(getpid())

        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(
            MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size
        )
        let kr = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { rebound in
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), rebound, &count)
            }
        }
        let mb = 1_048_576.0
        if kr == KERN_SUCCESS {
            out["physFootprintMB"] = round(Double(info.phys_footprint) / mb * 10) / 10
            out["residentMB"] = round(Double(info.resident_size) / mb * 10) / 10
            out["compressedMB"] = round(Double(info.compressed) / mb * 10) / 10
            // wire_count is already in bytes on task_vm_info_data_t; the other
            // two fields (internal / external) are not reliably present across
            // SDKs, so they are left out rather than risking a compile error.
            out["wiredMB"] = round(Double(info.wire_count) / mb * 10) / 10
        } else {
            out["taskInfoError"] = Int(kr)
        }

        let tags = tagBreakdown()
        out["tags"] = tags.map { ["name": $0.key, "vsizeMB": round(Double($0.value) / mb * 10) / 10] }
            .sorted { ($0["vsizeMB"] as? Double ?? 0) > ($1["vsizeMB"] as? Double ?? 0) }
        return out
    }

    static func write(into root: URL) {
        let directory = root.appendingPathComponent("diagnostics", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent(fileName)
        guard let data = try? JSONSerialization.data(
            withJSONObject: snapshot(), options: [.prettyPrinted, .sortedKeys]
        ) else { return }
        try? data.write(to: url, options: .atomic)
    }

    // MARK: - Per-tag virtual size

    private static func tagBreakdown() -> [String: Int] {
        var summary: [String: Int] = [:]
        var address: vm_address_t = 0
        var guardCount = 0
        while guardCount < 200_000 {
            guardCount += 1
            var size: vm_size_t = 0
            var depth: mach_msg_type_number_t = 0
            var info = vm_region_submap_info_data_64_t()
            var count = mach_msg_type_number_t(
                MemoryLayout<vm_region_submap_info_data_64_t>.size / MemoryLayout<integer_t>.size
            )
            let kr = withUnsafeMutablePointer(to: &info) { pointer in
                pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { rebound in
                    mach_vm_region_recurse(mach_task_self_, &address, &size, &depth, rebound, &count)
                }
            }
            if kr != KERN_SUCCESS || size == 0 { break }
            summary[tagName(info.user_tag), default: 0] += Int(size)
            address = address &+ vm_address_t(size)
        }
        return summary
    }

    /// The tags iOS actually uses for a process like this one. Anything else
    /// keeps its raw number so nothing is silently dropped.
    private static func tagName(_ tag: UInt32) -> String {
        switch tag {
        case 0: return "NONE"
        case 1: return "MALLOC"
        case 2: return "TRACKED"
        case 3: return "STACK"
        case 4: return "GUARD"
        case 5: return "MALLOC_SMALL"
        case 6: return "MALLOC_LARGE"
        case 7: return "MALLOC_HUGE"
        case 8: return "REALLOC"
        case 9: return "BORROWED"
        case 10: return "DYLD"
        case 11: return "DYLD_STATIC"
        case 12: return "SHARED"
        case 13: return "OBJC"
        case 16: return "IOKIT"
        case 17: return "TAGGED"
        case 18: return "CORE_ANON"
        case 20: return "GPU"
        case 23: return "JIT"
        case 24: return "IMAGE"
        case 30: return "SWIFT_METADATA"
        default: return "TAG_\(tag)"
        }
    }
}