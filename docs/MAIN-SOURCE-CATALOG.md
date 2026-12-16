# 主应用固定源码目录与锁文件门禁

`tools/minis-source-catalog.py` 是 stdlib-only、默认离线、只读的主应用 SwiftPM 证据生成器/门禁。它复用 `apelin-preflight.py` 的 OpenStep/PBX 解析器与 `Minis / Release` 实际 target closure，而非用正则猜工程成员。它不执行 `Package.swift`、不运行 resolver、不会选取最新版本，也不生成编译 recipe。

## 当前真实结论

恢复的工程 **没有主应用的 `Package.resolved`**。`SOURCE-MANIFEST.json` 也只有内嵌 Apelin 的七份独立锁。主工程默认锁路径是：

```
src/ios/Minis.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved
```

若原锁在主工程另一 workspace 路径，可显式传 `--lock src/ios/.../Package.resolved`；不能传 `DevKit/Apelin/...` 冒充主锁。本工具绝不将 PBX 的最低版本当成解析结果，也不借用内嵌 Apelin 的 swift-cmark 0.9.0 当成主应用实际 pin。

当前实际主应用依赖的七个产品、五个包引用：

| identity | 主工程 location | requirement / 本地来源 | 产品 |
|---|---|---|---|
| apelinkit | `../../DevKit/Apelin/Packages/ApelinKit` | 本地源码；没有伪造 revision | ApelinCore、ApelinProtocol |
| realtimecutvadlibrary | `https://github.com/helloooideeeeea/RealTimeCutVADLibrary.git` | upToNextMajorVersion 1.0.0；**缺实际 version/revision pin** | RealTimeCutVADLibrary |
| swiftanthropic | `https://github.com/jamesrochabrun/SwiftAnthropic` | exactVersion 2.2.0；**仍缺实际 revision pin** | SwiftAnthropic |
| swift-cmark | `https://github.com/swiftlang/swift-cmark` | upToNextMajorVersion 0.4.0；**缺实际 version/revision pin** | cmark-gfm、cmark-gfm-extensions |
| swiftmath | `https://github.com/mgriebling/SwiftMath` | upToNextMajorVersion 1.7.3；**缺实际 version/revision pin** | SwiftMath |

本地 manifest 的字面 target 图显示 `ApelinProtocol → ApelinCore`，这两个选中产品没有第三方 product 边。`ApelinKit` 的整个 manifest 仍声明 `ApelinFormats`、`ApelinToolchain`、libgit2、libarchive 等依赖；SwiftPM 可能仍读取/解析它们。目录同时保留这些声明，但**不把所有 Apelin worker 依赖说成主应用实际链接依赖**，也没有删减任何原功能。

七份内嵌锁中确有 `libarchive.xcframework` 冲突：Apelin/ApelinKit/ApelinFormats/ApelinToolchain 使用 1.0.0 (`82687c75e530917b7fbeb15cd5f9369524637155`)，ApelinAgent/ApelinDiagnostics 使用 1.0.1 (`554c59260965ac6afac43cfa6e813ea73917ac9d`)。它们是独立 workspace 证据；脚本报告冲突而不合锁、不升级。若同 identity 的主锁与内锁 revision/location 冲突，主锁门禁失败；仅独立内锁的差异不被冒称当前主应用已经发生链接冲突。

## 可运行入口

```sh
# 生成当前 blocked/partial 证据；exit 0 仅表示报告已生成。
python3 tools/minis-source-catalog.py --allow-partial \
  --output Packaging/MinisDevKit/main-source-catalog.json

# 当前返回 exit 2：主锁缺失，不代表编译失败或成功。
python3 tools/minis-source-catalog.py --validate-lock \
  --output /tmp/main-lock-check.json

# 核验 checked-in 目录没有漏产品、篡改 pins、隐藏限制或过期来源。
# 当前仍 blocked；--allow-partial 仅允许核验证据，不放宽锁门禁。
python3 tools/minis-source-catalog.py --check-catalog \
  Packaging/MinisDevKit/main-source-catalog.json --allow-partial \
  --output /tmp/main-catalog-check.json

# 可选网络只读：仅向已锁定 commit 读取 Package.swift，每份 <= 1 MiB。
# 不下载 xcframework、模型或其他 artifact。
python3 tools/minis-source-catalog.py --fetch-manifests --timeout 6 \
  --manifest-cache /device/reviewed/main-manifest-evidence --allow-partial \
  --output /tmp/main-catalog-network.json

python3 -m unittest discover -s tools/source-catalog-tests -v
```

不要把 `--allow-partial` 当构建前置成功条件。构建 orchestration 应用 `--validate-lock` 并检查退出码。若要更严格要求语义完整闭包，使用 `--require-closure`；当前实现是静态扫描器，该命令明确返回 exit 2，不承诺自动完成 SwiftPM 语义解析。

## 证据与限制

- 锁 v1/v2/v3：校验 canonical identity、HTTPS location、40/64 位小写 Git revision、重复 identity、主工程 exact/range/revision/branch requirement 与 location；不擅改锁。
- 本地引用：只允许仓库中 `DevKit/Apelin/Packages` 子路径；允许真实 `../../` 与 sibling `../`，但最终不得逃逸、不得绝对路径/变量/反斜杠/符号链接。
- `provenance.inputs` 保存实际读取的工程、解析器、工具、锁和本地 manifest 的 SHA-256。没有源码 checkout 时 `sourceTreeSha256:null`，绝不假造源码树 checksum。
- 远端仅支持固定 GitHub commit 的 `Package.swift`。缓存记录 URL/revision/实际字节 SHA-256；这是 manifest 字节摘要，不是 Git checkout 验证或 binary checksum。
- 若取到 manifest，读取字面 `.package` 边，仅用已存在的主锁 pins 跟进；缺传递 pin、URL/版本不符均报告阻断。计算依赖、conditional manifest、`Package@swift-*.swift` 变体等没有被完整求值。
- `.binaryTarget`、`.macro`、`.plugin` 记录名称、声明 URL/path/checksum 和限制，但不执行/下载、不冒称适配成功。manifest 不可读时 `restrictions:null`，含义是**未知**，不是“没有二进制或宏”。
- 当前真实网络尝试没有取到两份 pinned libarchive/libgit2 manifest；目录 `manifestReads` 保留 `attempted:true/status:unavailable`。主应用四个远端没有主锁 revision，因此不猜 commit、不发起伪固定 fetch。
- `sourceBuildReady`、`sourceGraphComplete`、`compilationSucceeded`、`completeBuildRecipe` 当前始终 false。完整源码 checkout、真实传递语义图、二进制替代、宏/plugin host、Swift/SDK 兼容、资源编译和全部 native 构建配方仍待完成。

此目录不是 `devkit-cache-build.py --sources` 所需的已验证 Git checkout 目录，也不是 `minis-cache-build.py` 的执行配方。现有 `minis-compile.py` / `minis-cache-build.py` 未被改为自动信任本报告；此工具是可独立前置执行的锁门禁，不能替代它们的 source/artifact/recipe 哈希检查。
