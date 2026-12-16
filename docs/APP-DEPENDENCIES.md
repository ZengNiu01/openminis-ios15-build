# 主应用依赖与编译资源缓存生产

`tools/minis-cache-build.py` 为 `minis-compile.py` 的**实际来源配方执行与缓存组装器**，不是已完成的自动依赖解析器。它要求真实、经审核并固定摘要的配方：每个 Swift/native 包列出源码目录、配方输入、实际编译 argv 和期望产物；资源列出实际编译工具 argv。脚本在设备逐项执行，只有真实产物满足消费方 `Cache` 与完整 `Driver` 的规划检查后，才发布 `app-cache.json`。

**本源码包仍缺完整可用的默认应用配方和资源编译环境。** 裸复制 `.xcassets` / `.storyboard` / `.xcstrings`、复制已编译 Minis.app、或只填写 `builtFromSource:true` 都不是可接受的缓存生产路线。没有真实 actool/ibtool 或等价资源生产器时，此部分仍是明确阻断；没有在本环境执行主应用依赖的完整 iOS 构建。

## 配方协议

与 `DEVICE-DRIVER.md` 的缓存 v1 相同，额外为每个模块和资源条目添加：

```json
{
  "commands": [
    {
      "argv": ["@SWIFTC@", "<真实编译参数>", "-o", "@CACHE@/lib/libDependency.a"],
      "cwd": "@ROOT@/deps/REAL_SOURCE",
      "environment": {}
    }
  ]
}
```

示例仅说明 JSON 结构，不是一条有效 Swift 编译命令。`@ROOT@`、`@CACHE@`、`@SDKROOT@`、`@SWIFTC@`、`@CC@`、`@CXX@` 由实际环境替换。argv 以参数数组执行，不经 shell 拼接；源构建脚本或 Package.swift 本身仍是受信任可执行源码，本工具不是恶意配方沙箱。

每个模块还要有：`id`、`kind`、`provides`、`sourceRoots`、`inputs`、`producer`；产物字段 `includePaths`、`frameworkPaths`、`linkInputs`、`packageBundles` 的文件哈希在实际构建后重新计算。native 配方保留原 `deps/build_*.sh` 作为参考输入，同时把真实 `deps/apelin-*.py` 配方及 flags 一并纳入 `inputs`/`producer`，避免只绑定过时的 Mac 脚本。

包 `provides` 必须覆盖真实工程的全部 `package:<product>`，由真实 PBX 解析，不是任意 glob。`package` 的 repository/revision/version/referenceSha256 仍按消费方严格校验。`compiledResources` 需要完整的输入源码哈希、`contextSha256`、实际工具生产者、全部资源输出、生成 Swift 源和部分 Info.plist。

## 命令

```sh
python3 tools/minis-cache-build.py --plan \
  --recipe /device/reviewed/app-recipe.json \
  --recipe-sha256 REAL_64_HEX_DIGEST \
  --cache-dir /device/builds/app-cache-new

python3 tools/minis-cache-build.py --build \
  --recipe /device/reviewed/app-recipe.json \
  --recipe-sha256 REAL_64_HEX_DIGEST \
  --cache-dir /device/builds/app-cache-new \
  --sdk "$SDKROOT" \
  --swiftc "$APELIN_TOOLCHAIN_BIN/swiftc" \
  --clang "$APELIN_TOOLCHAIN_BIN/clang" \
  --clangxx "$APELIN_TOOLCHAIN_BIN/clang++"
```

构建仅接受原生 iOS arm64 Python；默认不向编译子进程传入 provider/API 环境变量；Go/Git 下载默认关闭。配方如有显式环境覆盖，必须经过人工审核。脚本不下载 SDK/工具链，不调用 `xcodebuild`/`xcrun`，不签名、不安装；它输出的是依赖缓存，而非应用编译成功。

失败时不会将 `app-cache.pending.json` 发布为最终清单。旧 workspace 不复用；成功后还需要真正运行 `minis-compile.py` 编译主应用与三个扩展。

## 主应用固定源码目录与锁门禁

已新增 `tools/minis-source-catalog.py` 与 checked-in `Packaging/MinisDevKit/main-source-catalog.json`，详见 [MAIN-SOURCE-CATALOG.md](MAIN-SOURCE-CATALOG.md)。它覆盖真实主工程七个 package products、区分本地 ApelinCore/ApelinProtocol 与外部包、核验主/内嵌锁 identity/location/revision 冲突，并可只读扫描固定 commit 的公开 manifest。构建前可独立运行 `python3 tools/minis-source-catalog.py --validate-lock`。

当前恢复工程没有主应用 `Package.resolved`，因此该门禁真实返回 exit 2；四个直接远端包的实际 Git revision 不会从 PBX 最低版本或 Apelin 内锁猜出。`--allow-partial` 仅允许生成/核验证据，**不是构建就绪**。此目录不等于完整 source checkout catalog 或可执行缓存 recipe，没有解除以下全部阻断，也未自动接入旧编译器使其信任新目录。

## 当前未解决的自动化

- 一套覆盖所有包和传递依赖、真实版本及 SDK 约束的默认 recipe。
- SwiftPM binary targets 的源码移植或经验证的 device 产物处理。
- Apple 资源工具的设备可执行版本，或与全部输入绑定的资源缓存。
- 宏／plugin／Swift overlay 与用户实际 Apelin Swift/SDK 的兼容性。

这些是原需求“导入 Apelin 后编译完整 Minis”的剩余工作，不因配方执行器与测试存在而视为已完成。
