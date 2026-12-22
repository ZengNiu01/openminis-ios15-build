// SPDX-License-Identifier: MIT
// Copyright (c) 2026 OwnGoal Studio. See LICENSE.Apelin.
/// The XPC side of the wire between the app and apelind. The operations,
/// their request and response types and the envelope are in
/// `Packages/ApelinKit/Sources/ApelinProtocol` (`AppOperation`, `Wire`), so
/// the workers and the Mac tests share them; this is what only the two XPC
/// peers need.
enum AppProtocol {
    static let serviceName = "com.zengniu.minis.devkit.service"
    static let clientEntitlement = "com.zengniu.minis.devkit.client"
    /// Executables allowed to connect, relative to the install root. The app
    /// is the only public peer: workers reach the session host through the
    /// socketpair it made for them, never through this service.
    static let clientPaths = ["/Applications/ZengniuMinis.app/ZengniuMinis"]
    /// [T-trollstore-client] 除上面的固定安装路径，也接受正常 Bundle 安装。
    ///
    /// TrollStore 把 app 装到 /var/containers/Bundle/Application/<UUID>/，UUID 每次
    /// 安装都不同，无法列举，只能比对后缀。第一层信任仍是那三个 entitlement
    /// （devkit client + no-sandbox + platform-application），伪造它们必须动签名，
    /// 路径只是第二层。
    static let clientPathSuffix = "/ZengniuMinis.app/ZengniuMinis"
}
