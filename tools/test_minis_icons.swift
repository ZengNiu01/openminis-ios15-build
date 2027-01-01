// Run together with the standalone MinisBranding.swift via the build workflow.
let expected = "https://gcore.jsdelivr.net/gh/ZengNiu01/openminis-ios15-build@318484bc6b6c22d3da28928396ceec6dc9f0c210/assets/branding/minis-cow-package-icon.png"
precondition(MinisBranding.packageIconURL == expected)
precondition(MinisBranding.packageIcon(nil) == nil)
precondition(MinisBranding.packageIcon(expected) == expected)
for kind in ["app", "cli", "tweak", "preferences"] {
    let old = "https://owngoal-dev.github.io/Apelin/icons/wiki.qaq.apelin.dev.\(kind).png"
    precondition(MinisBranding.packageIcon(old) == expected)
    precondition(MinisBranding.packageIcon(old + "?custom") == old + "?custom")
}
let custom = "https://example.org/my-icon.png"
precondition(MinisBranding.packageIcon(custom) == custom)
precondition(MinisBranding.isLegacySourceIcon(sha256: "14a2ea2039cf83f6375ed4de208dd719185ad7a267ef07f2bf79df571c939ab4"))
precondition(!MinisBranding.isLegacySourceIcon(sha256: String(repeating: "0", count: 64)))
precondition(!MinisBranding.isLegacySourceIcon(sha256: "4443b58ea8bcbe70c5ff2a883e874f94cbd11372b6d3ece7313ff37dd5d5a06b"))
print("Minis icon rules OK")
