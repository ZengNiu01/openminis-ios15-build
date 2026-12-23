// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import UIKit

/// [T-wallpaper-light-dark] 会话背景壁纸：浅色 / 深色两套，各自独立的图与透明度。
///
/// 1.15.63 之前只有一张 `background.original` 和一条 `chat.background.opacity`。
/// 现在两套分开存：`background.light.original` + `background.dark.original`，
/// 各自一条透明度键。旧的那张继续保留，作为"某一套没设置"时的回退——升级后
/// 用户看到的东西不变，直到他真的给另一套换了图。
enum ChatWallpaperLibrary {
    enum Variant: String, Sendable {
        case light
        case dark
        var title: String { self == .light ? "浅色" : "深色" }
        var fileName: String {
            self == .light ? "background.light.original" : "background.dark.original"
        }
    }

    /// 旧版单张壁纸。两套都为空时用它，保证老用户升级后画面不变。
    static let legacyFileName = "background.original"
    static let lightOpacityKey = "chat.background.opacity"
    static let darkOpacityKey = "chat.background.darkOpacity"
    static let revisionKey = "chat.background.revision"

    static var root: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ChatAppearance", isDirectory: true)
    }

    static func url(_ variant: Variant) -> URL {
        root.appendingPathComponent(variant.fileName)
    }

    static var legacyURL: URL { root.appendingPathComponent(legacyFileName) }

    static func exists(_ variant: Variant) -> Bool {
        FileManager.default.fileExists(atPath: url(variant).path)
    }

    /// 当前外观下真正该画的那张：本套优先，其次旧单张，都没有返回 nil。
    static func displayURL(for scheme: ColorScheme) -> URL? {
        let primary = url(scheme == .dark ? .dark : .light)
        if FileManager.default.fileExists(atPath: primary.path) { return primary }
        if FileManager.default.fileExists(atPath: legacyURL.path) { return legacyURL }
        return nil
    }

    static func save(_ data: Data, as variant: Variant) throws {
        guard UIImage(data: data) != nil else { throw CocoaError(.fileReadCorruptFile) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try data.write(to: url(variant), options: .atomic)
        bumpRevision()
    }

    static func remove(_ variant: Variant) throws {
        let target = url(variant)
        if FileManager.default.fileExists(atPath: target.path) {
            try FileManager.default.removeItem(at: target)
        }
        bumpRevision()
    }

    /// 背景视图用 `@AppStorage(revisionKey)` 监听它重载图片。
    static func bumpRevision() {
        let defaults = UserDefaults.standard
        defaults.set(defaults.integer(forKey: revisionKey) + 1, forKey: revisionKey)
    }

    /// 两套各自一条透明度，默认 100%。不再互相回退：这是两份独立设置。
    static func opacity(for scheme: ColorScheme) -> Double {
        let key = scheme == .dark ? darkOpacityKey : lightOpacityKey
        let defaults = UserDefaults.standard
        guard defaults.object(forKey: key) != nil else { return 1 }
        return clamp(defaults.double(forKey: key))
    }

    /// 当前生效的外观（`appearanceMode` 1=浅色 / 2=深色 / 0=跟随系统）。
    /// 原生面透明、状态条文字对比度都按它判断，不能只看 `ColorScheme`，
    /// 因为这两处不是 SwiftUI 环境里求值的。
    static var isDarkMode: Bool {
        switch UserDefaults.standard.integer(forKey: "appearanceMode") {
        case 1: return false
        case 2: return true
        default: return UITraitCollection.current.userInterfaceStyle == .dark
        }
    }

    static var currentOpacity: Double {
        opacity(for: isDarkMode ? .dark : .light)
    }

    /// 任意一套（含旧单张）有图即算"有自定义壁纸"。
    static var hasAnyWallpaper: Bool {
        let fm = FileManager.default
        return fm.fileExists(atPath: url(.light).path)
            || fm.fileExists(atPath: url(.dark).path)
            || fm.fileExists(atPath: legacyURL.path)
    }

    private static func clamp(_ value: Double) -> Double {
        value.isFinite ? min(1, max(0, value)) : 1
    }
}