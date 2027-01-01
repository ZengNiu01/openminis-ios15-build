import Foundation

/// Defaults for generated content, never an edit to the user's project.
public enum MinisBranding {
    public static let packageIconURL = "https://gcore.jsdelivr.net/gh/ZengNiu01/openminis-ios15-build@318484bc6b6c22d3da28928396ceec6dc9f0c210/assets/branding/minis-cow-package-icon.png"

    /// Match only URLs actually emitted by the original templates. An omitted
    /// Icon is intentional, as is a different path or even a query string.
    public static func packageIcon(_ configured: String?) -> String? {
        guard let configured else { return nil }
        return legacyPackageIcons.contains(configured) ? packageIconURL : configured
    }

    private static let legacyPackageIcons: Set<String> = [
        "https://owngoal-dev.github.io/Apelin/icons/wiki.qaq.apelin.dev.app.png",
        "https://owngoal-dev.github.io/Apelin/icons/wiki.qaq.apelin.dev.cli.png",
        "https://owngoal-dev.github.io/Apelin/icons/wiki.qaq.apelin.dev.preferences.png",
        "https://owngoal-dev.github.io/Apelin/icons/wiki.qaq.apelin.dev.tweak.png",
    ]

    /// Unknown or unreadable existing icons belong to the repository owner.
    public static func isLegacySourceIcon(sha256: String) -> Bool {
        sha256 == "14a2ea2039cf83f6375ed4de208dd719185ad7a267ef07f2bf79df571c939ab4"
    }
}
