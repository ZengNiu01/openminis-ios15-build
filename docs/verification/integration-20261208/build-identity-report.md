# 云构建修补 / 独立安装身份整合报告

记录日期：2026-12-08（本地 Linux 恢复工程 `/var/minis/workspace/mdv`）。

## 结论与验收边界

- 已把交接包 run #9 的构建修补落入真实源码，不再依赖 workflow 临时 heredoc 修改源码；保留 `actions/checkout@v4` 构建提交源码，没有恢复旧 Release 源码资产下载流程。
- 构建、签名、DEB 文件布局、launchd、DevKit 数据/凭证命名配置已隔离为新身份。**B 项运行时迁移尚未完成**：按文件所有权，没有改主线程独占 UI 或 `DevelopmentRuntime.swift`。只更新了获授权的 `DevelopmentProjectFiles.swift` scope namespace 单行。
- 自本次子任务执行的 9 组测试共 **133 项通过**；身份静态链 77 项通过，原 `cloud-validate.py` 原样执行为 26 项通过。它们不是 Xcode 编译、AMFI 或设备验收。
- 完整运行时身份门禁仍明确失败：79 个检查中 2 项失败，42 个文件有 78 条旧 namespace/scheme 字面量命中，另需处理 `Shared/DeepLinkRouter.swift` 的外部 scheme。命中含日志等非安全关键字面量，不等同于 78 个独立安全缺陷。门禁已接入云端及显式本地构建入口，未完成迁移前不会悄悄产出新身份却访问旧容器的包。
- 没有 Xcode，未重新运行云 CI，未产出可供安装的真实新版本 DEB；未推送、发布、触发付费 CI、连接或操作设备，未读取任何凭证。

## A. run #9 修补逐项整合

依据 `BUILD-HANDOFF.md`、`baseline/cloud-build.yml`、patches/00–06 和 baseline/source 六个文件逐项移植。历史成功基准为 `ce40ccf0b83d437584eb178c3cb76d16bff373b3`、Actions run `47777856709`，不是本次新源码成功证明。

1. **DevelopmentKit Tests 排除**：在 `src/ios/Minis.xcodeproj/project.pbxproj` 的唯一同步根组 `D3E000000000000000000020` 设置 `explicitFolders = (Tests, );`，保留 `D3E000000000000000000021` 中的 membershipExceptions。没有替换其他组的首个空 explicitFolders。
2. **lipo 修补**：`tools/cloud-native.py` 不只保留 run5 参数顺序变更，而是采用成功资产的 `xcrun lipo -archs <file>` + 显式包含 arm64 断言；新增负向测试拒绝只有 x86_64 的结果。
3. **Swift compatibility runtime**：新增持久源码 `scripts/cloud-thin.py`，从当前 `xcrun --sdk iphoneos --find swiftc` 选中的 toolchain 唯一匹配 CompatibilitySpan；复制到 `cloud-output/work/swift-runtime-arm64` 后实际切片，原 toolchain 文件不变。协调器传 `--swift-runtime-dir "$RUNTIME_DIR"`。打包器继续检查 `/usr/lib/swift/libswiftCompatibilitySpan.dylib` install name。
4. **app + engine 真实瘦化**：协调器在两次成功 xcodebuild 后、任何打包签名前，遍历两套 `Release-iphoneos` 产品，包括 app 内 framework/appex 和 engine 库，实际调用 lipo 抽取 arm64。一次单 slice FAT 也去掉 FAT 头。缺失根目录、缺 arm64、lipo 失败、输出不为 thin arm64 和符号链接均 fail closed，不再跳过后假成功。
5. **签名顺序**：清理仅在 staged copy 中的旧 `_CodeSignature` / embedded.mobileprovision；库/framework 先签、嵌套扩展和 engine entry 接着签、主应用可执行文件最后签。保留每个 Mach-O entitlement read-back、最终再次 read-back、dyld 路径闭包、实际 DEB 字节清单验证。本地 `tools/minis-stage.py` 同步库优先/主应用最后顺序。
6. **真实环境准备**：workflow 保留 macos-26、setup-xcode、brew 的 ninja/LLVM/lld/libarchive/pkg-config/meson/go/dpkg/ldid/zstd、LLVM PATH 和 MetalToolchain 检查/下载。加入 setup-go@v5 固定 1.25.5、GOTOOLCHAIN=go1.25.5、GOEXPERIMENT=nojsonv2；`scripts/cloud-native.sh` 同样默认并验证这些值。
7. **来源与日志**：新增 `tools/cloud-source-evidence.py` 保存真实 checkout commit/tree（本地无 .git 时为 null）、关键构建输入哈希和输入集 SHA-256；保留独立 resolver lock、xcresult、native/app/engine、cloud-thin 和 swift-runtime 日志上传。保留只读权限和手动触发；没有 Release 写权限和自动发布步骤。
8. Linux 平台拒绝移到 bash process-substitution 日志之前，避免当前 Alpine `/dev/fd/63` 缺失在平台检查前出错；最终 Linux `--check` 返回明确 69，不执行 Xcode。

`handoff-file-comparison.json` / `handoff-targeted-comparison.diff` 保存 baseline/source 六文件与最终源码的逐文件哈希/差异；`tools/devkit-dyld.py` 与交接基准字节一致。没有用小基准 pbxproj 覆盖大工程。

## B. 新应用的权威配置与安装布局

权威配置为 `Packaging/MinisDevKit/profiles.json`，身份审计为 `tools/build-identity.py`。

| 项 | 新值 |
|---|---|
| 主 app bundle ID / DEB Package | `com.zengniu.minis.app` |
| 产品 bundle / 可执行文件 | `ZengniuMinis.app` / `ZengniuMinis` |
| 安装显示名 / Swift module | `增牛Minis` / `Minis`（主体 UI 未改） |
| app group | `group.com.zengniu.minis.app` |
| CloudKit / ubiquity | `iCloud.com.zengniu.minis.app` |
| 分享、文件、活动 extensions | `.ShareExtension`、`.FileProvider`、`.AgentWidget`（均以主 bundle ID 为前缀） |
| 系统 URL schemes | `com.zengniu.minis.app`、`zengniu-minis`、`zengniu-minis-mcp` |
| engine namespace | `com.zengniu.minis.devkit` |
| launchd label / Mach service | `com.zengniu.minis.devkitd` / `com.zengniu.minis.devkit.service` |
| client entitlement | `com.zengniu.minis.devkit.client` |
| 允许的客户端路径 | `/Applications/ZengniuMinis.app/ZengniuMinis` |
| daemon | `/usr/libexec/zengniu-minis-devkitd` |
| 五 worker 目录 | `/usr/libexec/zengniu-minis-devkit/` |
| 开发扩展目录 | `/usr/share/zengniu-minis-devkit/development/` |
| shell profile | `/etc/profile.d/com.zengniu.minis.devkit.sh` |
| mobile 数据根 | `/var/mobile/Documents/com.zengniu.minis.devkit` |
| root 状态根 | `/var/lib/zengniu-minis-devkit` |
| 工具链安装根 / 包前缀 | `/usr/lib/zengniu-minis-devkit/toolchains` / `com.zengniu.minis.devkit.toolchain.` |

Rootless 对安装路径加 `/var/jb`；RootHide 使用空 prefix，不猜随机 jbroot。五个 worker basename 保留 `apelin-{environment,build,agent,diagnostics,log-reader}`，因父目录已唯一，不会覆盖原同名文件。六个 engine 产品的 PBX bundle/signing identifier 分别为 `com.zengniu.minis.devkitd` 与 `com.zengniu.minis.devkit-{environment,build,agent,diagnostics,log-reader}`。

三个扩展、主应用与 daemon/worker entitlement、通知 bundle target、worker keychain service/access group 均同步；DataFolder、ApelinDataRoot、WorkerRole 路径、daemon executable suffix、SessionHost 状态根、ExtensionCatalog/FileScopes/ToolManifest、工具链 packager/pruner/安装桥同步。只改隔离常量/路径，不改 Apelin wire schema、操作枚举或协议数据结构。

两套 pbxproj、主 scheme、Info/entitlements/xcconfig、cloud-package、minis-stage、minis-compile、devkit-build、minis-device-build 同链更新。普通测试宿主 bundle ID 也改为独立前缀；保留 Swift module 为 Minis 避免改变 import 和桥接模块。

### DEB 共存保证的测试范围

- 实际由 dpkg-deb 生成并读取的 rootless/roothide **夹具包**中，Package 为新 ID，没有 Conflicts/Replaces。
- 直接检查实际 data.tar/control.tar：没有 `Applications/Minis.app`、旧 libexec/share 树、旧 launchd plist 或旧 shell profile。新增 `isolated_layout()` 对任意旧路径、设备全局 `/usr/bin/minis` / `/usr/local/bin/minis-open` 等别名 fail closed。
- 不安装设备全局 CLI 别名。app 内 default_mount 的 guest 命令位于唯一 bundle 的独立 guest filesystem，不是设备 `/usr/bin`；不应盲改所有内部 `minis://` 或 guest 命令。
- postinst/prerm/postrm 仅停止新 label，创建新数据根，卸载/purge 不删用户数据；服务生命周期测试的 launchctl/uicache 都是临时目录中的桩，不操作设备。
- 旧应用/Apelin 的 reserved package 和 protected-state 防护名单保留，并额外保护新 namespace，不因改名解除对旧应用的保护。
- 上游模板 IDs、第三方包、licenses、provenance 不做全树替换。旧参考 `DevKit/Apelin/Scripts/package-deb.sh` 本来就以 reference-only 返回 78，仍保持不可产包；没有把它重新启用为第二套冲突打包路径。

## Source 恢复与 provenance

- 实际 `source-latest.tar.gz` SHA-256：`02c329933e3491c0a7e6346fbffecfce7bf4961347d418bb1014814ae1465c94`。
- 重新读取 TAR 得到 **47,512 entries、40,286 regular files、7 symlinks、0 hardlinks**。7 个 symlink 在当前源码中都仍为 symlink，link text 与 TAR 一致。
- 另行读取历史 `Minis-Apelin-GitHub-Cloud-source.zip`，其清单确有 **19 symlinks**。这是另一份历史 ZIP 的事实，不拿来伪造当前 TAR 多出的 12 个链接；旧“40281+19”不是本次恢复数量。
- 原路径缺失的两项是有记录的身份模板改名：`Packaging/dev.openminis.devkitd.plist` → `Packaging/com.zengniu.minis.devkitd.plist`、`Packaging/profile.d/dev.openminis.devkit.sh` → `Packaging/profile.d/com.zengniu.minis.devkit.sh`，均在 `DevKit/Apelin/` 下。没有丢失模板或用普通文件冒充符号链接。
- `source-recovery-audit.json` / `source-recovery-summary.json` 记录实际链接、历史 ZIP 清单、改名映射与改动路径。原 `SOURCE-MANIFEST.json`、上游 provenance 和历史 catalog 不被伪装成新恢复清单。
- 实际执行旧主 catalog 校验，返回 **2**：`catalog stale/tampered or coverage incomplete: provenance`。日志保留为 `old-source-catalog-check.log`，没有改校验器来消掉失败，也没有覆盖原 `Packaging/MinisDevKit/main-source-catalog.json`。
- 另以只读真实源生成 `actual-source-catalog-observed.json`，仍承认缺 main resolved lock / semantic closure 未验收；不是把 candidate lock 伪称 resolver 成功。真正云构建才生成并存档真实 resolver lock。
- 本地恢复目录没有 .git，`source-checkout.json` 的 sourceCommit/sourceGitTree 为 null；不得拿历史 run9 SHA 冒充本次提交。实际 checkout runner 会记录它自己的 commit/tree 与关键输入哈希。

## 已执行测试

| 命令 / 测试组 | 数量 | 结果 |
|---|---:|---|
| `python3 -m unittest discover -s tools/cloud-prepare-tests -v` | 12 | 通过 |
| `python3 tools/cloud-native-tests.py` | 9 | 通过 |
| `python3 -m unittest discover -s tools/cloud-thin-tests -v` | 7 | 通过 |
| `python3 -m unittest discover -s tools/cloud-package-tests -v` | 17 | 通过 |
| `python3 -m unittest discover -s tools/build-identity-tests -v` | 7 | 通过 |
| `python3 -m unittest discover -s tools/stage-tests -v` | 19 | 通过 |
| `python3 -m unittest discover -s tools/devkit-build-tests -v` | 28 | 通过 |
| `python3 -m unittest discover -s tools/minis-compile-tests -v` | 12 | 通过 |
| `python3 -m unittest discover -s tools/source-catalog-tests -v` | 22 | 通过 |
| 合计 | **133** | 全通过 |

另执行 bash -n、py_compile、77 项基础身份检查与原 cloud-validate 的 26 项检查。

瘦化测试使用真实 **LLVM llvm-lipo 19.1.4** 处理有实际 Mach-O 内容的 FAT app/framework/appex/engine 和 Swift runtime 夹具，比较实际文件字节与输出架构，并验证 install name 和原文件不变；不是只断言脚本出现 lipo 字样。规范 FAT32/FAT64 的实际切片通过；LLVM 不支持的 swapped FAT 字节序验证为保留原输入、明确失败，不能据此声称 Darwin lipo 已验收。

DEB 使用真实 dpkg-deb 生成/流式读取；ldid 是显式 mock entitlement signer，所以只证明打包结构、顺序、read-back 控制和共存约束，不证明真实签名有效。dyld 测试含 SDK-free clang/lld arm64-iOS 夹具，也不等于应用真实 Xcode 编译。

## 主线程必须接续的运行时身份迁移

未修改 `DevelopmentRuntime.swift` / `DevelopmentOperations.swift` / `DevelopmentCenterView.swift` 或其他 UI。`DevelopmentProjectFiles.swift` 仅 namespace 单行已改。

`DevelopmentRuntime.swift` 的 guard 新值必须为：

```swift
AppProtocol.serviceName == "com.zengniu.minis.devkit.service"
AppProtocol.clientEntitlement == "com.zengniu.minis.devkit.client"
AppProtocol.clientPaths == ["/Applications/ZengniuMinis.app/ZengniuMinis"]
DataFolder.bundleIdentifier == "com.zengniu.minis.devkit"
```

另一个 health/connect 服务比较也要改；中心 UI 状态文字建议直接引用 AppProtocol.serviceName。

不能只改这四值。`runtime-identity-pending.json` 的 78 个命中分布在以下 42 个现有文件（均相对 `src/ios/`）：

- `MinisApp.swift`
- `DevelopmentKit/{DevelopmentRuntime,DevelopmentCenterView}.swift`
- `FileProvider/{AppGroupChangeWatcher,FPSyncTraceLog,FileProviderBootHealth,FileProviderEnumerator,FileProviderExtension}.swift`
- `Shared/{AppLogger,AudioTogglePlaybackIntent,DeviceIdentity,EnvVarStore,SharedContainerStore}.swift`
- `Debug/{DebugJSONRPC,StreamingHangLogger}.swift`
- `Agent/Background/BackgroundKeepAliveManager.swift`
- `Agent/Backup/BackupDelivery.swift`、`Agent/Backup/Remote/RcloneRemoteStore.swift`
- `Agent/Session/MCPOAuthController.swift`
- `Agent/Sync/{CloudSyncEngine,ICloudBackupManager}.swift`、`Agent/Sync/V2/ICloudSharedZoneTransport.swift`
- `Providers/Anthropic/AnthropicModelsAPI.swift`、`Providers/Anthropic/OAuth/ClaudeOAuthManager.swift`
- `Providers/Antigravity/AntigravityModelsAPI.swift`
- `Providers/Gemini/GeminiModelsAPI.swift`、`Providers/Gemini/OAuth/GeminiOAuthManager.swift`
- `Providers/ModelsDevAPI.swift`
- `Providers/OpenAI/OpenAIModelsAPI.swift`、`Providers/OpenAI/OAuth/CodexOAuthManager.swift`
- `Providers/OpenRouter/OpenRouterModelsAPI.swift`
- `Providers/{ProviderConfigStore,ProviderInstance,ProviderMigration}.swift`、`Providers/Voice/VoiceActivityDetector.swift`
- `ShareExtension/ShareViewController.swift`
- `Views/Rootfs/FileBrowserView.swift`
- `Views/Settings/{MemoryManagementView,MountDetailView,SharedFolderVisibility,SharedFoldersSettingsView,StorageManagementView}.swift`

还须让 `Shared/DeepLinkRouter.swift` 接收已注册的 `zengniu-minis` 外部 scheme。精确迁移规则：

1. app 自己的 `com.openminis.app` 前缀 → `com.zengniu.minis.app`，包括 iCloud/App Group、keychain service、BGTask/FileProvider domain、Darwin notification。ProviderMigration 等 legacy credential 读取不得继续读/自动导入原应用凭证。
2. 系统 MCP OAuth callback `minis-mcp://oauth/callback` → `zengniu-minis-mcp://oauth/callback`；Claude app callback → `com.zengniu.minis.app://...`。第三方提供商是否允许新 redirect URI 未测试，不能承诺旧 OAuth client 自动兼容新应用。
3. **高风险独立共存点**：MinisApp.swift 的旧 `contains("com.openminis")` FileProvider 清理必须限制到新 namespace，不能清理原应用 domain。
4. 不要盲替换所有内部 `minis://` 资源 URL、上游模板 ID 或第三方来源；外部 OS scheme 与内部 browser/resource scheme 分别处理。

详细单行位置由运行时门禁实时输出；`runtime-identity-handoff.md` 亦记录相同接续要求。当前预期这条命令返回非零，不能删检查或改旧 UI 预期来“变绿”：

```sh
python3 tools/build-identity.py --runtime-audit --output docs/verification/integration-20261208/runtime-identity-pending.json
```

## 后续可用命令与未验收项

在 Linux 可重复执行上述 133 项测试以及：

```sh
python3 tools/build-identity.py
python3 scripts/cloud-validate.py
bash -n scripts/cloud-build.sh scripts/cloud-native.sh
python3 tools/cloud-source-evidence.py --output /tmp/source-checkout.json
```

主线程完成运行时迁移后，先重新执行 `tools/build-identity.py --runtime-audit`，再由用户授权在真实 macOS/Xcode 上执行（本任务没有执行）：

```sh
bash scripts/cloud-build.sh --check
CLOUD_BOOTSTRAP=roothide CLOUD_PACKAGE_VERSION=1.15+devkit.cloud1 bash scripts/cloud-build.sh
```

Mac 必须重新验收 app + engine 实际编译、xcresult、arm64 runtime 和 framework 瘦化、真实 ldid/AMFI、dyld 与实际 DEB、source SHA/runner/Xcode/SDK/Go 证据、非空安装包上传，并取得新 run 链接。CloudKit/新 App Group 的服务端或 provisioning 资格、OAuth redirect registry、RootHide 重写、与旧 Minis 同时安装/启动/卸载不相互影响、设备上的六进程与数据/通知/凭证隔离仍未验收。历史 run9 绿灯、这里的 133 项离线测试和 mock 签名都不能替代这些验收。

### 最后补充：测试宿主脚本

同步了 `scripts/ios-unit-tests.sh` 与 `scripts/ios-unit-tests/data_guard.py` 的 HOST_ID 为 `com.zengniu.minis.MinisTestHost`，并让 `.xctestrun` 防护同时拒绝旧 `com.openminis.app` / `Minis.app` 与新 `com.zengniu.minis.app` / `ZengniuMinis.app`。保留原应用的容器/偏好快照防护，没有通过替换原保护对象来掩盖数据访问。只做 bash 语法、Python 语法与四个拒绝模式测试，未执行 macOS snapshot、实际 XCTest 或 containermanagerd 查询；证据为 `test-host-identity.log`。
