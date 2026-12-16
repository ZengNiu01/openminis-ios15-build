# libgit2 真实源码闭包

工作范围只新增 `deps/libgit2-source/`、`tools/libgit2-source-*`、本文件；不修改原 wrapper、ApelinKit 或其他代理目录。没有下载二进制 XCFramework，没有交付 IPA/DEB。

## 原 wrapper 的实际依赖

原归档 catalog：`deps/agent-swift59/catalog.json`，identity `libgit2.xcframework`，版本 1.0.0，Lakr233/libgit2.xcframework commit `983a47947dae35495cf367cf0bf7811ae59699e2`；归档 SHA256 `87b1e5fc02b07a18d1ba42a568a0ef933278afd80ebb4c9f581edd203c663662`。

实际阅读了原 `Upstream.versions`、`Script/fetch-upstream.sh`、`build.sh`、`build-platform.sh`、`build-variant.sh`、`merge-xcframework.sh`、`Package.swift.template` 与 AGENTS.md。原文件摘要保存在 `deps/libgit2-source/wrapper-provenance.json`。

构建顺序为 build.sh → build-platform.sh → fetch-upstream.sh（只克隆 libgit2）→ build-variant.sh → merge-xcframework.sh → build-manifest.sh。上游原脚本依赖 xcrun、lipo 和 xcodebuild，不能在此 Linux 环境直接运行。本次提供独立 Python+CMake recipe，不运行这些工具，不改原脚本。

原 libgit2 pin 为 **1.9.7 / 49e408b3208bc3093757a1c2db938d3590f3f412**，实际 Apple 后端为：

- HTTPS SecureTransport；SHA256 CommonCrypto；SHA1 CollisionDetection。
- SSH `USE_SSH=exec`，调用外部 OpenSSH；原 wrapper **没有** mbedTLS/libssh2 依赖。
- iOS 正则 `REGEX_BACKEND=regcomp`，macOS 使用探测结果；PCRE2 是 libgit2 内置完整源文件，非缺失子模块。
- llhttp、xdiff、sha1dc 一起编入 libgit2.a；zlib、iconv、Security、CoreFoundation、CommonCrypto 由 Apple SDK 提供。
- NTLMCLIENT/GSSAPI 原本即为 OFF。本次沿用，不关闭 HTTPS/SSH。
- 原 platform 列表是 macosx arm64 minimum 11、iphoneos arm64/arm64e minimum 15、iphonesimulator arm64 minimum 15。本次 iOS recipe 支持 device arm64/arm64e 单架构库；没有冒称已构建 simulator/macOS/fat archive。

## 已取得的精确源

| 源码 | 版本/来源角色 | 精确 commit | SHA256 归档 |
|---|---|---|---|
| libgit2 | 1.9.7，原 wrapper 精确 pin | 49e408b3208bc3093757a1c2db938d3590f3f412 | 173c45822177d73bb1a97555d864ad04a3e0486eb0bc3455443a4669a35d8aa2 |
| mbedTLS | v2.28.10，明确新增 Linux 后端 | 2fc8413bfcb51354c8e679141b17b3f1a5942561 | 0f2e0525903a89ae1d39ce439d858be66933bda54c5b6102b72a29ed8fe7c088 |
| libssh2 | libssh2-1.11.1，明确新增 Linux 后端 | a312b43325e3383c865a87bb1d26cb52e3292641 | 82b35c61c78b475647bdc981a183c5b5ab0d979e1caee94186e8f9150f2b0d0d |
| zlib | v1.3.1，明确新增 Linux 源码压缩库 | 51b7f2abdade71cd9bb0e7a373ef2610ec6f9daf | 17e88863f3600672ab49182f217281b6fc4d3c762bde361935e436a95214d05c |

libssh2 的精确 tag 源中 `include/libssh2.h` 仍自报 `1.11.1_DEV`；本次保留原文件，不通过修改版本字符串掩盖这一事实。mbedTLS 2.28.10 是本次显式选择的兼容 Linux 验证后端，不声称是原 wrapper 的 pin，也不声称为最新版本/完成安全维护评估。

全部下载的是 GitHub codeload **source archive**；PAX comment 给出上述 commit。直接 git ls-remote 在本环境发生 connection reset，codeload 下载成功。首次取得后 sources.lock.json 固定 SHA256，重跑 fetch 不接受 tag 内容漂移。immutable_url 记录 commit 地址，但原 tag 归档命名影响压缩 bytes，保留原 source_url 用固定摘要验证。

四个根源码树均无 `.gitmodules`：无未取得的构建子模块。libgit2 tests 中 `.gitmodules` 是测试 fixture；内置 PCRE2 **10.47**、llhttp **9.2.1**、xdiff、sha1dc 与 mbedTLS bundled Everest 都是归档内普通源码，逐文件摘要覆盖。完整源包括测试、fuzz 语料、文档，没有用缩减 stub 替代。

完整性入口 `tools/libgit2-source-verify.py` 同时核对每个 archive 的 SHA256/PAX commit、所有解压文件与归档逐字节一致、额外/缺失文件。首次通过：libgit2 11,907 文件 / 20,331,505 bytes，mbedTLS 1,458 / 27,073,333，libssh2 459 / 3,002,628，zlib 257 / 4,398,621，合计 **14,081 文件 / 54,806,087 bytes**。源清单为 inventory.json，许可证为 licenses.json 与 licenses/。

## Linux 可运行 recipe

在工程根执行：

```sh
python3 tools/libgit2-source-verify.py
python3 tools/libgit2-source-build.py linux --jobs 2
python3 tools/libgit2-source-test.py
```

默认离线构建已取得的源。只有要恢复缺失归档/源目录才执行 `python3 tools/libgit2-source-fetch.py`；随后重新 verify。所需主机工具为 Python3、CMake、Ninja、clang、C/C++ 基础开发环境；test 还需要 Git、OpenSSL CLI 和系统 CA 文件 `/etc/ssl/certs/ca-certificates.crt`。OpenSSL CLI 仅生成本地临时测试证书；生产库 HTTPS 使用源码 mbedTLS，不链接系统 OpenSSL。libc、pthread、dl 是主机平台接口，不是 vendored libgit2。没有安装或链接系统 libgit2。

构建顺序为源码 zlib → mbedTLS 静态库 → libssh2 静态库（mbedTLS crypto＋zlib compression）→ libgit2 静态库（mbedTLS HTTPS＋SHA256、libssh2 SSH、CollisionDetection SHA1、builtin PCRE2、builtin llhttp）。构建器默认树外目录为 `/var/minis/workspace/completion-1556/libgit2-build/linux/`，安装到其 prefix/；可用 `--output /another/external/build-root` 配置，测试入口支持同一参数。构建器与测试器拒绝输出到工程源码树内。显式库路径与仅指向该 prefix 的 pkg-config 搜索阻止意外选中系统 libssh2。zlib 自身 CMake 也生成 shared 库，但验证可执行文件显式链接全部六个 `.a`，ldd 再检查没有 libgit2/libssh2/mbedTLS/zlib 动态依赖。

zlib 原 CMake 会把源码中的 zconf.h 改名；recipe 使用树外 linux/source-zlib 的工作拷贝，取得的 src/ 保持逐字节可验证。首次构建在本目录临时 build/ 中完成，最终已迁移至树外；早期日志中旧绝对路径如实保留。迁移后的 CMake cache 带旧路径，留作验证运行资产；若再次完整编译，应删除树外构建 cache 从 recipe 重建，不能把搬移后的 cache 当可重定位构建。

Linux 实跑结果为 **16 项 PASS**，`ldd` 仅列 musl loader/libc。确定性数据为 blob2 `788a5f76e5c8cea6145e9d2464949b4e3033befb`、commit2 `8de03196e6167e2cba888f13d6711e630ffb4b50`。这些是 Linux 主机结果，不能作为 iOS 闭包通过证明。

测试通过 C API 真实创建仓库、blob、index、tree、父子 commit、diff、annotated tag、本地 clone，负向覆盖不存在 repo/ref/object 与非法 OID；Python 用 Git 对照 HEAD/blob，独立实现 Git blob SHA1 前缀校验，再运行 `git fsck --full --strict`。HTTPS 测试启动本地 TLS smart-Git 服务，以 system Git upload-pack 作为协议对端：先验证不信任证书返回 GIT_ECERTIFICATE，再用 `GIT_OPT_SET_SSL_CERT_LOCATIONS` 信任临时证书，克隆并逐字节比较文件与 HEAD。TLS 校验未被关闭。SSH 验证源码 libssh2 后端启用及本地拒绝连接负向；没有 SSH 服务/凭证，未声称 SSH 成功认证/传输。结果写入 evidence/test-result.json，原始日志可重定向到 evidence/linux-test.log。

## Linux 主机上的 iOS 候选源码 recipe（未验证）

```sh
python3 tools/libgit2-source-build.py ios \
  --sdk /your/AppleSDKs/iPhoneOS.sdk --arch arm64 --target 15.0 \
  --clang /usr/bin/clang --ar /usr/bin/llvm-ar \
  --ranlib /usr/bin/llvm-ranlib --ld /usr/bin/ld64.lld
```

此入口使用显式绝对 SDK 路径、clang target `arm64-apple-ios15.0`、CMake iOS toolchain、LLVM archive rules、Ninja，直接输出单架构 libgit2.a＋头文件及 module.modulemap；SDK 查找限制在指定 root，不从 Linux /usr/lib 获取 Apple 库。没有 xcframework 封装、签名和 IPA。CMake 自身 Darwin 初始化可能探测缺失的 xcode-select/sw_vers，但显式 SDK 不需要它们，不依赖 xcrun/xcodebuild。可用 `--configure-only` 检查配置，但它不会产出编译库。

iOS 后端忠实对应 wrapper：SecureTransport、CommonCrypto、regcomp、exec SSH，SDK zlib/iconv/Security/CoreFoundation。外部消费者须传入 include、library 路径并链接 `-lgit2 -lz -liconv -framework Security -framework CoreFoundation`，Swift 可用生成的 libgit2 module map。它保留普通头文件树，不使用原 wrapper 的 framework include 改写（没有生成 framework 目录布局）。

**当前无 Apple SDK**，`ios` 预检已实跑返回 2，证据为 evidence/ios-preflight.log；因此 iOS CMake configure、编译、链接、设备执行全部未验证。LLVM 工具已在主机存在，不代表 SDK 存在。exec SSH 还要求运行环境具备 OpenSSH 与允许 fork/exec；普通沙盒 iOS 不满足这一条件，不能把保留原 wrapper 的编译配置描述成所有 iOS 场景均可用的 SSH。若产品要求无外部 ssh 的 iOS SSH，应另行选择并验证已收录的 libssh2＋TLS 后端，而不是声称原 wrapper 已实现。

## 许可证

libgit2 GPL-2.0-only＋无限制 linking exception；PCRE2 BSD-3-Clause；llhttp MIT；xdiff LGPL-2.1-or-later；sha1dc MIT；mbedTLS Apache-2.0 OR GPL-2.0-or-later（Everest Apache-2.0）；libssh2 BSD-3-Clause；zlib Zlib。原始许可证原文随源保留，另以工具复制到 licenses/。xdiff LGPL 全文和 sha1dc MIT 全文在 libgit2 COPYING，未只保留文件头就冒称完整通知。Apple SDK 是外部平台输入，未重新分发或重新授权其内容。
