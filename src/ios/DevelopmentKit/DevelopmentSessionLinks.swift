import Foundation
import UIKit

/// Known IDs only. Merely looking like a UUID never asserts a conversation exists.
enum DevelopmentSessionLinks {
    static func link(_ source: NSAttributedString) -> NSAttributedString {
        let known = Set((UserDefaults.standard.dictionary(forKey: "developmentKit.sessionProjects") as? [String: String] ?? [:]).keys)
            .union(UserDefaults.standard.dictionary(forKey: "development.knownSessionIDs")?.keys.map { $0 } ?? [])
        guard !known.isEmpty, let regex = try? NSRegularExpression(pattern: "(?i)\\b[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\\b") else { return source }
        let result = NSMutableAttributedString(attributedString: source)
        for match in regex.matches(in: source.string, range: NSRange(location: 0, length: source.length)) {
            let id = (source.string as NSString).substring(with: match.range)
            guard known.contains(where: { $0.caseInsensitiveCompare(id) == .orderedSame }), result.attribute(.link, at: match.range.location, effectiveRange: nil) == nil,
                  let url = URL(string: "zengniu-minis://sessions/" + id) else { continue }
            result.addAttribute(.link, value: url, range: match.range)
        }
        return result
    }
    static func register(_ id: String) {
        var known = UserDefaults.standard.dictionary(forKey: "development.knownSessionIDs") as? [String: Double] ?? [:]
        known[id] = Date().timeIntervalSince1970
        if known.count > 5000 { for key in known.sorted(by: { $0.value < $1.value }).prefix(known.count - 5000).map(\.key) { known.removeValue(forKey: key) } }
        UserDefaults.standard.set(known, forKey: "development.knownSessionIDs")
    }
}
