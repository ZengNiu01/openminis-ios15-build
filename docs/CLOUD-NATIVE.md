# 云端 macOS native 依赖准备

本入口服务 Minis × Apelin 的 GitHub Actions macOS 构建。只新增 cloud 文件，不修改现有 deps 构建脚本、PBX 或主 workflow。未在本 Linux 环境运行 Apple 编译，不代表 Xcode、链接、签名或设备运行通过。

## 调用接口

主协调器在 `CLOUD_OUTPUT/work/source` 的隔离源码副本内执行：

```sh
bash scripts/cloud-native.sh
```

当源码根目录恰为 `$CLOUD_OUTPUT/work/source` 时，成功验收后自动把生成的 `libs/include/frameworks/resources` 同步到该隔离副本的 `deps/`，供后续 PBX 相对路径引用。绝不向外层原始 checkout 同步。

直接执行默认只输出 `build/cloud-native/work/deps`；可用 `CLOUD_NATIVE_BUILD` 和 `CLOUD_NATIVE_CACHE` 覆写构建区、缓存区。需要 fresh work：存在 work 时明确失败，防止不同 SDK、配方或源码混用缓存。不使用 `--delete` 清理 source。

```sh
bash scripts/cloud-native.sh --plan    # Linux/macOS：显示锁定来源，不编译
bash scripts/cloud-native.sh --fetch   # Linux/macOS：下载并核对 SHA-256，不编译
bash scripts/cloud-native.sh --check   # 仅真正 macOS：工具/SDK/Metal/资源预检
CLOUD_NATIVE_BUILD="$RUNNER_TEMP/native-build" bash scripts/cloud-native.sh
```

`--publish` 只允许在主协调器的隔离源码路径使用。普通 `build` 在该路径也会自动同步。不要把 build 区或下载缓存作为源码提交；上传源码时必须保留已有 `deps/resources/alpine-rootfs.zip`、完整 `RootfsPatch.bundle`、`deps/rclone-mobile/go.mod` 和 `go.sum`。

## Runner 与工具

- arm64 macOS 推荐；Intel macOS 可交叉编译 arm64，但本入口不生产 x86_64 Simulator 产物，也未在 Intel Runner 验证。
- 完整 Xcode，iPhoneOS SDK >=26.2；Simulator SDK 也必须安装，因为现有 rclone 脚本始终生成 arm64 device + arm64 simulator 两个 slice。
- `DEVELOPER_DIR` 应由 workflow 选择已安装 Xcode；入口通过 `xcode-select` 和 `xcrun` 查询同一环境，不调用 sudo 切换系统配置。
- `xcrun --sdk iphoneos metal --version` 必须成功。需要时在 workflow setup 显式执行 `xcodebuild -downloadComponent MetalToolchain`，入口不会代装。
- Python >=3.12（使用 tarfile data filter）、curl、tar、make、rsync、Homebrew；`ninja llvm libarchive pkg-config meson go`。
- **需要给现有 brew setup 补充 `lld`**：当前 Homebrew 常把 ELF 链接器作为独立公式。入口先接受 LLVM 自带 `ld.lld`，否则要求 `brew --prefix lld`。`llvm` 的 clang 与 ELF linker 共同用于 guest AArch64 VDSO。不能用 Apple Mach-O ld 代替。
- native 入口不需要 dpkg/ldid/zstd；它们继续由主打包流程使用。不执行任何 install、发布、设备部署或账户认证。

Apple clang 优先用于 iSH Meson 的 host/device 构建；Homebrew clang 仅用于 guest Linux VDSO。清理继承的 `SDKROOT/CFLAGS/CXXFLAGS/LDFLAGS/CPATH/LIBRARY_PATH`，防止把移动 SDK 注入 native fakefs 等宿主工具。追加 Homebrew libarchive pkg-config 路径。

## 来源锁与缺口处理

机器可读来源：`tools/cloud-native-sources.json`。本次已真实下载并计算五份归档 SHA-256；iSH 子模块提交来自该固定 iSH commit 的 Git tree API，不跟踪 master，不使用 @latest。

| 依赖 | 固定版本 / commit | 处理 |
|---|---|---|
| iSH | `0fd17a135e78b7a0cf08a4f5831217bbb76ed22f` | 使用 OpenMinis 官方 commit 归档；本地快照与归档比较仅缺三份 benchmark 二进制，构建源码一致 |
| libapps | `b8cacae35e5b11d64bb736a053921c16ca7faf9e` | 原快照缺子模块；从 ish-app 官方归档补齐 |
| libarchive | `fc6563f5130d8a7ee1fc27c0e55baef35119f26c` | 原快照缺子模块；从 libarchive 官方归档补齐；保留代码，不与 Homebrew 宿主库混淆 |
| deps/linux | `8ec9bf17f89c6dba818f3ed2427de4223e78644a` | `kernel=ish` 不使用；上游 `update=none`，不下载整份 Linux |
| LAME | 3.100 | 从 SourceForge 官方发行包获取，避免复用可能配置过的本地源码 |
| FFmpeg | 6.1.2 | 原快照缺源码；从 ffmpeg.org 官方发行包获取，再在 build 副本应用现有补丁 |
| rclone | go.mod: v1.75.0 | 保留 SMB/WebDAV/SFTP/S3/FTP/local 和 Tailscale；go.mod/go.sum + Go checksum verification |
| Tailscale / x/net | v1.94.2 / v0.58.0 | 不降级，不删功能，先 `go mod download` 再 `go mod verify` |

上游归档哈希不符直接失败；缓存哈希每次复核；不遇错改用未锁镜像。准备源码时只在新建 work 内修改 `build_ish.sh` 的初始化函数调用，替换为确认已解包 libapps/libarchive 的检查，避免无 `.git` 快照执行 `git submodule update`。原始 deps 脚本保持原样，生成副本记录原配方 SHA-256。

rclone 的 `go.mod` 声明 Go 1.25.5。实际最小版本还受间接模块约束；保持 `GOTOOLCHAIN=auto`（可显式覆写），让 Go 按真实模块要求选择工具链；`GOFLAGS=-mod=readonly` 防止悄悄改 go.mod/go.sum。当前 Linux 到 proxy.golang.org 网络超时，尚未验证全部 Go 模块可下载；云端该步骤提前到长 native 编译之前，出错保留完整错误。

## 构建顺序与功能门禁

1. 核验工具、SDK >=26.2、Metal 编译器、已有 rootfs/Patch。
2. 校验归档缓存并解包固定源，复制 ffmpeg-patch/rclone-mobile/aot 与原始脚本到 build 副本。
3. 提前下载并校验 Go modules；真实 LLVM aarch64-linux-gnu ELF 链接探针。
4. `build_lame.sh`，要求 libmp3lame.a 已存在后才继续。
5. `build_ffmpeg.sh`，沿用原 LGPL 配置、VideoToolbox、网络协议、fftools 主函数重命名、stdio/reset 补丁。保留动态 XCFramework，而非降级成空壳。
6. `build_ish.sh`，包含原 `build_aot.sh` 调用。四份 archive 均为 arm64；不允许忽略 libish_aot.a 缺失。
7. `build_rclone_ios.sh`，保留原默认 `ts_omit_logtail,ts_omit_portmapper` tags，device+simulator arm64 XCFramework。
8. 验收产物：LAME、iSH headers、四份 archives、真实 AArch64 ELF VDSO、FFmpeg libmp3lame/VideoToolbox/Metal yadif 配置、ffmpeg_main 符号、八份 XCFramework Info.plist、rootfs/Patch 哈希。成功后才允许同步至协调器隔离源码。

现有 iSH 脚本会把 VDSO 失败当 warning，FFmpeg 会把缺失 LAME/Metal 当可选功能；本入口把这些变成最终强制门禁。由于 native 脚本中的库 deployment target 为 14.0，rclone 为 16.0，而 app 为 26.2，设备链接方向兼容；入口不擅自改原配方。

## Rootfs 和 AOT 的实际边界

复用已存在、实际通过 ZIP CRC 和 fakefs `meta.db` 存在检查的 rootfs；SHA-256：`ab3b6123f1cfdc687b3e6f2a7d25c7765b0c0e18f7049082082ad5c0a1e07612`。RootfsPatch 全树摘要算法为按相对路径排序后累积 `path UTF-8 + NUL + SHA256(file) raw digest`；锁值：`abbc64d2a7f02be21d60e3390a06fdbecc4bee584d39f1dc81397f515a561cb8`。不重复转换 Linux 宿主资源、不在本任务升级 Alpine。

当前 `deps/aot` 只有 README/工具/workloads，**没有 `aot_*.S`**。原 `build_aot.sh` 会生成带 `ish_aot_none` 的合法 archive，使 force_load 链接成立，保留 gadget interpreter 与 AOT runtime，**不表示文档中 25 份预录 AOJIT 加速图像已交付**。所有提供的 `.S` 会原样复制并编入 archive，不删减。

要交付既有预录加速效果，仍需从与固定 ish ABI/guest build-id 一致的可信来源提供这些汇编，或按 `deps/aot/README.md` 在真实 macOS iSH recorder 中重新录制。不能用其他 commit 的图像冒充，也不能把 stub 称作已完成 AOJIT 加速验收。生成输入证据 `native-inputs.json` 明确记录实际 image 列表；本次为空。

SwiftPM 由主协调器正常 resolve；允许官方发布的预编译 binary targets，native 入口不执行旧的全第三方纯源码替换器，不改 Package.swift/Package.resolved/PBX。此处仍需保证主协调器的准备步骤使用同一新政策。

## 已执行验证与未验收项目

本 Linux 已执行：

- `bash -n scripts/cloud-native.sh`、`shellcheck scripts/cloud-native.sh`：通过，无诊断。
- `python3 -m py_compile tools/cloud-native.py`：通过。
- `python3 tools/cloud-native-tests.py`：8 项通过。覆盖真实资源、篡改拒绝、已有 build 不覆盖、坏缓存下载前拒绝、越界归档拒绝、无 Xcode plan、Linux build 拒绝、模拟 macOS 正常预检/旧 SDK 拒绝/Metal 缺失拒绝。模拟不计 Apple 编译结果。
- 五份实际官方源码归档下载、SHA-256 校验：通过。
- `python3 tools/cloud-native.py stage --work /tmp/cn-work2`：实际完整源码准备通过；两个 iSH 子模块已展开；AOT builder 保留；图像数 0。
- 生成副本 `bash -n build_ish.sh`：通过。
- 对固定 FFmpeg 6.1.2 实际执行现有 `0001-ffmpeg-reset-statics.patch` dry-run：通过。

初次在 Windows-backed 深目录解包触发路径长度问题，改为解包前去掉发行包顶层前缀；回归采用短临时路径通过。归档内空子模块目录也已兼容。

未验收：macOS 原生编译、完整 Go 下载、Xcode 最终链接、Metal filter 实际运行、签名/安装/设备测试、25 份 AOJIT 预录图像。不得据此宣称云端构建 pass。
