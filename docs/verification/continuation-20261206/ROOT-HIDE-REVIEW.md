# Minis × Apelin：RootHide 支持边界独立审查

## 一、结论与证据口径

**当前可认定为“有 RootHide 打包配置和部分运行时适配的源码检查点”，不能认定为“已完成 RootHide 移植、可在目标手机安装运行的完整 Minis”。**

- 单看 `tools/minis-stage.py`，`--bootstrap roothide` 的专有分支确实主要是**空安装前缀、Debian 架构 `iphoneos-arm64e`、对应 plist/脚本路径**。它不负责 RootHide bootstrap 的安装时二进制补丁、运行信任和设备验收。
- 但整个源码并非只有改架构和移动目录：已存在随机 jbroot 名称校验、由自身可执行文件推导安装根、移动后路径重定位、独立 XPC 身份和移动用户 HOME 等真实适配。因此“纯改名冒充”的定性过重；**把现有配置/夹具通过宣传成完整可用，则超出了证据。**
- `iphoneos-arm64e` 是这里的 Debian bootstrap 架构标记，不要求每个 Mach-O 都编成 arm64e。现有 arm64 编译目标本身不是“假 RootHide”的证据。上游也采用这套包布局，见 `DevKit/Apelin/Packages/ApelinFormats/Sources/ApelinDebian/PackageLayout.swift:3–9,20–29,47–70`。

审查对象为 `/var/minis/workspace/mdv` 当前文件；以下路径均相对此根目录。只读取源文件并执行 Linux 本地六项既有打包夹具及 `sh -n`；未安装或运行设备代码，未运行维护脚本，未编译 ObjC 探针，未联网下载，未修改源码。审查报告单独写在源码树外。

### 设备与工具链事实不能混用

用户给定背景：iPhone 13 Pro Max / iOS 16.1.1，曾报告 Dopamine rootless，之后明确要求“需要弄成roothide的 我才可以安装”，并已交付 RootHide 官方 testing Swift 5.9.2 `iphoneos-arm64e` 包。这只证明需求和交付目标；**当前已安装的 RootHide bootstrap 具体版本、安装根、dpkg/launchctl 包版本和补丁行为仍无设备证据**。5.7.2 能启动但 SDK17.2 SwiftUI 检查失败；5.9.2 尚无设备启动输出，不能写成验证成功。

仓库 `Packaging/MinisDevKit/compatibility.json:3–15` 和 `swift-ios16-candidate.json:3–13,23–35` 仍记录旧的 rootless 情境/Procursus 候选。它们不能充当上述 RootHide testing 包的摘要、依赖、安装或启动证明，尤其不能把两种同名版本包视为同一工件。`docs/CHECKPOINT2.zh-CN.md:9–15` 也是历史证据，不应覆盖本轮背景。

## 二、已实现：可由当前源码直接确认

| 能力 | 精确位置 | 可确认边界 |
|---|---|---|
| 双 bootstrap 包布局 | `Packaging/MinisDevKit/profiles.json:22–30`；`tools/minis-stage.py:80–82,110–113,143–160` | RootHide 包未写入随机 jbroot，使用无前缀 Applications/Library/usr 路径和 `iphoneos-arm64e`；rootless 用 `/var/jb`。生成 control、维护脚本、launchd plist，不仅改输出文件名。 |
| 源码/产物绑定和失败阻断 | `tools/minis-stage.py:16–57,95–108` | 校验成功标志、输入/输出摘要、完整文件集合、必需 Mach-O 和来源目录；拒绝未报告文件、符号链接等。摘要绑定不等于经过独立认证的编译证明。 |
| 签名分工与回读 | `tools/minis-stage.py:73–77,114–139` | 嵌套 Mach-O 先签，主程序、三扩展、daemon、五 worker 使用不同 entitlement；用 `ldid -e` 读回并比较。尚不是设备加载验证。 |
| 独立服务身份 | `DevKit/Apelin/Shared/Protocol/AppProtocol.swift:6–12`；`Packaging/MinisDevKit/Minis.entitlements:82–85,113–120`；`Daemon.entitlements:15–18` | Minis 专用服务/客户端身份，不借已安装 Apelin 的 UI；daemon 带 Irisin 客户端权限，workers 不共用主应用身份。 |
| 不硬编码随机安装根 | `DevKit/Apelin/Apelind/main.swift:14–31`；`Apelind/System.swift:27–38`；`Apelind/Session/WorkerSupervisor.swift:157–172` | 从自身规范化可执行路径推导根，再拼 worker 路径、HOME/PATH；不是固定 `/var/jb`。 |
| RootHide 随机根和移动用户目录 | `DevKit/Apelin/Shared/RoothideRoot.swift:19–49`；客户端副本 `src/ios/DevelopmentKit/Upstream/RoothideRoot.swift:21–51`；`Apelind/Session/SessionHost.swift:43–53` | 校验 `.jbroot-` 后 16 位十六进制及校验字节；按包路径定位 `<jbroot>/var/mobile`，避免误用主应用容器 HOME。 |
| 根改名后的记录恢复 | `DevKit/Apelin/Packages/ApelinKit/Sources/ApelinCore/BootstrapRootPath.swift:17–29`；`Sources/ApelinBuild/Packaging/Packager.swift:99–106`（同一 ApelinKit 包） | 有旧 jbroot 名到当前根的重定位逻辑；覆盖范围和重启实际行为未验收。 |
| 文件访问与 XPC 对端约束 | `src/ios/DevelopmentKit/DevelopmentProjectFiles.swift:56–81`、`DevelopmentRuntime.swift:181–188`；`DevKit/Apelin/Apelind/PeerAuthenticator.swift:17–26` | 检查工程身份、应用/服务根一致、客户端 entitlement、实际路径和 root-owned executable，非只信客户端自报。 |
| 不主动删除原数据 | `Packaging/MinisDevKit/postinst:14–18`、`prerm:11`、`postrm:9–10`；`Minis.entitlements:51–54` | 只准备独立引擎目录、保留 App Group，不加 no-container。保留意图不等于升级/迁移验收。 |

`Packaging/MinisDevKit/profiles.json:32–37` 自己仍把 installer compatibility、完整 native driver、云能力列为未验证/未完成，releaseState 为 `source-integration-checkpoint`；`docs/DEVICE-BUILD.zh-CN.md:3,49–68` 也明确未完成完整设备构建。当前文档并未提供“完整 RootHide 可用”的依据。

## 三、实际缺口与风险

### R1｜高：服务注册把“存在一个同标签 job”误当成本次更新成功

`Packaging/MinisDevKit/postinst:23–36` 只做一次按 plist 的 bootout，然后立即 bootstrap。`loaded()` 只检查 system、user/501、gui/501 任一域中标签是否可 print；不等待旧 job 消失、不核对 ProgramArguments/新程序版本，也没有 XPC hello 健康检查。**若旧 job 尚未卸完，bootstrap 返回失败但 `loaded` 仍能看到旧 job，脚本可直接 exit 0**。这是代码可推导的成功条件缺口，不是本次已在手机重现的问题。

相较之下，参考实现 `DevKit/Apelin/Packaging/DEBIAN/postinst:60–94` 清理多个域的旧标签，等待卸载完成，再重试并保留失败输出。Minis 当前版本遗漏这些处理。`Packaging/MinisDevKit/prerm:5–9` 只尝试 system+plist，`postrm:4–8` 只更新 uicache；参考 `DevKit/Apelin/Packaging/DEBIAN/prerm:19–24` 和 `postrm:19–24` 还清理 user/gui 标签。RootHide 是否把 system+plist 重定向至前台用户域取决于实际 launchctl 包；不能据此认定当前卸载流程一定失败，但它缺少显式兜底和验收。

`DevKit/Apelin/Packaging/dev.openminis.devkitd.plist:4–13,17–33` 是按需启动，不设置 RunAtLoad/KeepAlive。因此 print 成功也**不证明 daemon 已执行过**。客户端使用普通 Mach service lookup，见 `src/ios/DevelopmentKit/Upstream/DaemonClient.swift:119–122`；真正需验证的是注册域、客户端可见性、对端鉴权、session 和全部 workers 的闭环，而不是仅 plist 存在。

### R2｜高：包路径正确依赖 bootstrap 的补丁/信任链，当前未建立端到端证据

RootHide 的空前缀是预期包格式，不应改成构建机猜出的 `.jbroot-*`。`tools/minis-stage.py:143–154` 为自有 daemon 写 `/usr/libexec/minis-devkitd`，维护脚本调用 `/usr/bin` 工具；这假设 RootHide 的 dpkg、shell、launchctl 和 uicache 正常处理虚拟根及路径重定向。脚本没有识别/绑定正在使用的 bootstrap 版本，也不验证安装后 `.jbroot` 链接、Mach-O 路径补丁、实际 cdhash/系统接受状态。

**不能把“未在 staging 中调用 libroothide 或重写 install_name”本身认定为缺陷。** 上游 `DevKit/Apelin/Packages/ApelinFormats/Sources/ApelinCodeSign/CodeSigner.swift:1–7` 明说 install name/rpath 重写属于 RootHide patcher，不属于构建签名器。`Shared/RoothideRoot.swift:9–15` 也说明 `.jbroot` 链通常由 dpkg hook/越狱加载过程创建。缺口是对目标 bootstrap 的实际安装契约和后处理结果未验收，而不是应随意往每个程序加 RootHide dylib 或自行重做 patcher。

同理，自有 daemon 注册在 bootstrap 域没有一概加 `/rootfs` 的理由；`PackageLayout.swift:64–70`（上列 ApelinFormats 路径）把 `/rootfs` 明确用于访问真正系统路径。当前 profile/stager 只实现 `@PREFIX@`，没有通用 `@ROOTFS@` 展开（`tools/minis-stage.py:154`）。**现有自有服务模板不需要该占位符，故这是扩展边界，不是已证实的启动根因。**

### R3｜高：运行库闭包门禁不足，daemon 与 workers 的相对位置不一致

`tools/minis-stage.py:16–24` 主要检查 Mach-O 头、CPU/filetype 和命令区域长度，不审计 `LC_LOAD_DYLIB`、`LC_RPATH`、minOS、系统符号可用性，也不做 rootless 路径残留检查。主应用编译器另有 Mach-O platform/minOS 检查（`tools/minis-compile.py:226–250`），所以不能说所有路径都毫无检查；但 staging 没有对整个最终包做 dyld 闭包验收。

`tools/devkit-build.py:261–290` 对六个工具统一加入 `@executable_path` rpath；runtimeCopies 则只复制到 `usr/libexec/minis-devkit/`（`:398–409`）。daemon 位于 `usr/libexec/minis-devkitd`（`tools/minis-stage.py:128–131`），与 workers 不同目录。**如果 daemon 引用了随包分发的 `@rpath` 兼容库，这种布局不能仅靠其 `@executable_path` 找到 worker 目录中的库。** 当前没有真实 daemon load commands，故这是条件成立时的明确路径缺口，不是已经证明必然缺某一 dylib。

仓库已有参考检查器 `DevKit/Apelin/Scripts/check-rpath-dependencies.py:1–20,104–134`，参考打包器在 `Scripts/package-deb.sh:316–319` 调用；当前 Minis stager 没有接入。即使各库都被哈希、签名，也不保证它们在 iOS16.1.1 被 dyld 找到和加载。

### R4｜中高：entitlement 回读不是系统信任、扩展与数据迁移验收

`tools/minis-stage.py:73–77` 证明 ldid 命令成功且回读权限与源 plist 相等，不证明代码页哈希完整验签、RootHide 后处理后的权限、AMFI 接受、App Group/Keychain 实际获准或三扩展可发现。`Minis.entitlements:5–8,22–40,51–54,115–120` 保留 application identity、推送、云、分组和钥匙串声明；这些声明不会自动授予原 App Store 身份/云服务凭据。

`tools/minis-stage.py:156` 的 root-owned 包元数据有助于通过 `PeerAuthenticator.swift:22–26` 的对端约束，但安装后的路径/属主/权限、越狱签名接受仍没有证据。保留 `com.openminis.app` 与 `group.com.openminis.app` 不意味着与已装官方 Minis 可以安全共存或迁移。`postinst:16–18` 对现有目录也不重新校验其 owner/可写性；这是非破坏策略，但仍需处理“目录已存在而 mobile 无法写”的清晰诊断。

### R5｜中：参考安装内容没有完全迁移；目标系统还有独立门槛

- 参考打包器复制 `etc/profile.d/dev.openminis.devkit.sh`（`DevKit/Apelin/Scripts/package-deb.sh:222–226`）；文件 `Packaging/profile.d/dev.openminis.devkit.sh:1–10` 用于 login shell 重设 PATH 后恢复 `APELIN_TOOLCHAIN_BIN`。Minis stager 的内容复制流程 `tools/minis-stage.py:110–154` 未打包该文件。未验证这在目标 shell 是否触发，但终端工具链选择不能宣称完整等价于上游。
- 根目录匹配依赖路径以真实 jbroot 名呈现。客户端 `DevelopmentRuntime.swift:184` 对 `RoothideRoot.containing` 结果直接相等比较；它不是完整 installRoot/hello.bootstrap 证明，两个非 RootHide 路径都可能得到 nil。已有 daemon 对端路径鉴权弥补一部分，但当前 RootHide 路径别名/隐藏路径行为尚无设备验收，不能把字符串夹具等同实际文件命名空间。
- `src/ios/Minis.xcodeproj/project.pbxproj:4255,4282` 的 AgentWidget deployment target 为 **16.2**，高于目标 **16.1.1**；stager 又强制三扩展都存在（`tools/minis-stage.py:88–95`），control 却仅声明 firmware >=16.0（`:149`）。这不等于已证明整包无法安装，但“小组件可用/全功能适配16.1.1”不能成立，需单独做低版本设计和安装兼容性判断。


## 四、追加更正：并发更新后的候选元数据（第二次只读复核）

本节保留第一轮历史观察，不抹除或改写前文。第一轮审查读取到的是更新前版本；并发写入后重新读取，**不得再将候选清单概括为“当前仍只有旧 rootless 候选”。**

`Packaging/MinisDevKit/swift-ios16-candidate.json` 当前已明确区分：

- `:3–4`：候选性质、历史 Dopamine rootless、最新 RootHide 安装要求，以及当前 bootstrap 版本尚未验证。
- `:23–42`：独立 `rootHideCandidate`，架构 `iphoneos-arm64e`、testing / `iphoneos-arm64e/1900`、包大小360066068字节、索引SHA256 `2e537e935dd7d1095d96f7085fd0e17ef602972d18a2ff868f08fd93f4a3ef81`、RootHide 包地址、包含 `roothide (>= 0.1.0)` 的依赖和无前缀归档路径。
- `:34–41`：先前会话已下载并验摘要；本轮未重新计算、当前工作区无该包、依赖未全量下载验证、设备安装/编译器启动/SDK导入均未验证，未接受为构建工具链。
- `:44–49`：恢复的5.7.2启动成功与SDK17.2 SwiftUI失败证据，以及5.9.2尚未收到设备结果；注明原截图本轮未重读。
- `:51–65`：原 `iphoneos-arm64` 候选的下载验证另行标明作用范围，不混同 RootHide 工件。

这些新增字段和 `docs/verification/continuation-20261206/recovered-device-toolchain.json` 的恢复记录一致地提高了**历史工件来源/下载摘要证据**，但未把设备运行升级为通过。本次只读审查未持有或重新验算该360MB包，报告应表述为“恢复记录证明此前验过摘要”，而非“本审查独立重验了包”。

`Packaging/MinisDevKit/compatibility.json:3–15` 仍是有名的 `dopamine-rootless-clt15.3` profile，其 rootless 架构与前缀对该历史 profile 本身正确，**不能仅因保留它而定性为当前 RootHide 适配错误**。它也不能作为新的 RootHide profile。前文第一节将它与候选清单一起概括成“仍记录旧情境”的措辞需以上述分层解释为准。

更正后，总体结论不变：已有 RootHide 支持基础；尚无5.9.2设备启动、完整构建和 RootHide 安装运行闭环。

## 五、夹具证据与未验证边界补记

第一轮实际执行既有 `tools/stage-tests/test_stage.py` 六项，结果6/6通过；并对三个维护脚本执行 `sh -n`，语法通过。未运行真实 stage、ldid、dpkg 安装或维护脚本。第二轮按委托要求**不执行维护脚本，也不执行会运行它们的新夹具**，只读源码及主代理保存的日志。

`tools/stage-tests/test_stage.py:7–22` 只核对 profile/源码字符串和 entitlement 源plist；`:23–34` 用40字节手工Mach-O及手填成功字段检查摘要绑定，注释亦写明 fixture validation only；`:35–48` 覆盖文件集合和坏头拒绝；`:49–53` 覆盖参考打包器reference-only拒绝。均不证明真实产品链接、签名、RootHide安装后处理、服务或worker启动。

Swift5.9.2启动即使以后通过，也不能越过完整源码闭包的独立约束：`DevKit/Apelin/Packages/ApelinAgent/Package.swift:1–3,114` tools6.1/语言6，`ApelinFormats/Package.swift:1,70` tools6.0/语言6，`ApelinDiagnostics/Package.swift:1` tools5.10。当前未知bootstrap、完整原生依赖/资源缓存、系统信任、XPC/Irisin、重启根改名及原Minis数据迁移仍应保持未验证。

## 六、R1服务生命周期：最小修复建议（交主代理实现，未修改源码）

目标是修复旧job假成功，**同时保留 RootHide 的 system+plist → user/gui 重定向兼容**；不是把成功域强制限制到system，也不是要求root daemon必须已有PID。

1. **保留路径式卸载，补标签兜底。** 对 `Packaging/MinisDevKit/postinst:23–24`：先保留 `bootout system "$plist"`，再尽力清理 `system/$label`、`user/501/$label`、`gui/501/$label`。不要仅改为标签式bootout；参考 `DevKit/Apelin/Packaging/DEBIAN/postinst:61–67` 已说明RootHide路径式重定向与标签式并不等价。
2. **设置“旧job完全不可见”的硬隔离点。** bootstrap之前，有界轮询同三个域；只要任一仍可print，继续等待，超时必须非零退出，且不得进入bootstrap成功分支。所有域均不可print后才允许注册新job。这是本问题的最小可靠修复；不必为此加入不稳定的launchctl输出解析或把XPC健康检查塞进维护脚本。print调用失败的原因仍只能解释为本机launchctl不可观察，不能提升成独立的系统真实性证明。
3. **隔离点之后接受跨域注册，但不盲信退出码。** 继续先 `bootstrap system "$plist"`，检查三个域；必要时再 `bootstrap user/501 "$plist"`，再检查三个域。有界重试。RootHide bootstrap可能返回非零却已在user/gui注册，故不能把“bootstrap exit0且system可print”作为唯一成功条件。相反，只有bootstrap exit0但三个域均不可print也必须失败。保留最终/最近失败输出；按需job注册成功不等于执行成功。
4. **移除时对称清理，删除后只做标签兜底。** `prerm`在plist尚存在时保留system+plist卸载，并补三域标签清理；`postrm`在remove/purge时只做三域标签兜底（plist可能已被删除），保留原uicache刷新，不bootstrap、不删用户目录。是否对prerm使用相同有界等待由主代理明确策略，至少configure不得绕过隔离点；不要因RootHide重定向而遗漏user/gui。
5. **夹具锁定状态机，不只匹配命令文本。** 最少覆盖：旧job永久可print（失败且零bootstrap）；异步消失（消失前零bootstrap）；无旧job后system请求实际注册gui/user（可成功，即使bootstrap非零）；bootstrap exit0但三域不可print（失败）；永久注册失败（有界且有诊断）；rootless/RootHide前缀正确；remove/purge有域兜底而无bootstrap/无数据删除。可选记录每次调用的状态，证明成功路径必须先经过“所有域缺席”。这些是Linux mock行为证据，不是设备验收。

后续复审门槛：本轮读到的三脚本仍为旧实现，R1尚未修复；待共享工作区出现主代理修改后，仅只读复核脚本、夹具及保存日志，再追加修复判定，不提前宣称通过。

## 七、R1修改后源码复审（共享工作区后续版本）

回读已捕获主代理写入的新版本，覆盖前节“尚未修复”的时间点结论。仅只读检查，未执行维护脚本。

### 判定：旧job残留导致postinst假成功的控制流缺口已最小修复

- **`Packaging/MinisDevKit/postinst:23–43`**：`loaded()`继续检查system/user/501/gui/501；先保留system+plist卸载，再清理三域标签，新增有界卸载等待。旧job仍可print时不会执行任何bootstrap，达到15轮则报错exit1。故原先“bootstrap失败但旧标签仍存在就exit0”的成功路径已被隔离点阻断。
- **`:44–55`**：隔离点后才enable/bootstrap。仍先system+plist，再user/501+plist；每次都检查三个域，而非强制system域或要求bootstrap退出0，保留RootHide重定向兼容。只有注册请求退出0但三域都不可见仍继续重试并最终失败；新增最后失败输出。这里的成功含义仍只能是“新注册阶段观察到job”，不是daemon/session/worker健康。
- **`Packaging/MinisDevKit/prerm:5–12`**：保留路径式bootout，补齐三域标签卸载，未引入bootstrap或数据删除。为尽力清理且不等待；不妨碍postinst内强制等待的核心修复。若要把“卸载彻底完成”也作为承诺，仍需另行验收，不能由命令提交推导。
- **`Packaging/MinisDevKit/postrm:4–18`**：remove/purge下新增三域标签兜底，保留uicache，未bootstrap或删数据。`:8`额外路径式bootout在plist已删时会失败但被明确忽略，之后仍执行标签兜底；这是冗余的尽力操作，不构成本轮阻断。

### 保留的边界

此最小修复未核对launchctl print文本里的工件版本，也没有在postinst强制拉起按需daemon；对本轮旧job假成功问题，先证明旧job消失再注册已是合适的最小范围。没有发现必须为了R1新增通用rpath/签名/探针代码的理由。无法从本次源码检查推导RootHide具体版本上launchctl的实际重定向、有效UID、XPC域可见性或安装成功。

此刻尚未读到主代理新增的行为夹具或运行日志；下一次仅据共享文件追加夹具复核结果，不执行维护脚本。

## 八、R1新增夹具只读复审与最终限定结论

新增 `tools/stage-tests/test_service_lifecycle.py` 已读完（107行）；**本审查没有运行它**。该夹具会执行重定向后的脚本副本，因此按本轮禁止运行维护脚本的要求，仅静态审查。既有 `apelin-qa-continuation-20261206/TEST-RESULTS.json` 生成时间早于本轮修改，stage仍为6项，不能拿来给新增9项背书。

### 夹具覆盖（源码确认，而非本审查执行通过）

- `:10–45`：新临时目录、mock launchctl/uicache/sleep、用户数据sentinel；`:47–56` 将脚本前缀和 `/var/mobile/Documents` 重定向，不触碰设备工具。
- `:63–69`：三个域旧job清理后新注册，确认bootout在bootstrap之前。
- `:70–74`：旧gui job永久可print，必须失败且没有任何bootstrap——直接锁定R1原始假成功。
- `:75–78`：异步卸载后再注册。
- `:79–82`：system bootstrap返回5但实际注册gui，仍成功——保留RootHide核心兼容。
- `:83–86`：bootstrap返回成功但无job，必须失败并有30次有界尝试。
- `:87–89`：注册失败保留诊断。
- `:90–107`：prerm多域清理、postrm remove/purge清理且保留数据/uicache、postrm upgrade不停止替换job。

未发现需阻断本轮最小R1修复的夹具设计问题。仍有小范围后续覆盖空间：mock将所有包前缀统一换成临时路径，未独立验证空前缀与/var/jb的实际模板生成；gui重定向已测，但user重定向和system失败后user fallback成功未单列。它们是增量夹具建议，**不是已发现源码失效**，也不应为补这几项去扩展生产实现。

### 复审版本绑定

以下为本次只读复审版本SHA256，供主代理将后续日志绑定到同一输入；这些值不是设备工件签名：

| 文件 | SHA256 |
|---|---|
| `Packaging/MinisDevKit/postinst` | `4a05221e38bba34fe551b716fcc0e729a06f834ffea8e51a5f9c00df8a7bd134` |
| `Packaging/MinisDevKit/prerm` | `3b5e1ddf972a6b5e708e53cd9f18114f613fd90cebda073add6dc079e7ec615f` |
| `Packaging/MinisDevKit/postrm` | `be16f93360176fb94b052a5116cf80f77f22d19bb7b52399edbda28ab57ad20a` |
| `tools/stage-tests/test_service_lifecycle.py` | `c0d25d03e59377b11b0a96a999283458c4bd2083406506c2632fd80988c6899f` |

**最终限定结论：R1“旧job尚可print就被当作安装成功”的源码控制流已修复，RootHide plist重定向兼容仍保留；新增夹具设计覆盖核心回归，但本审查未执行、未获其新运行日志，不能写成独立运行通过。**全量RootHide适配结论仍维持源码检查点：运行库闭包、签名信任、目标bootstrap、5.9.2启动/SDK检查及设备安装运行闭环未验收。后续若主代理实际运行夹具，可将其日志作为主代理执行证据追加，不应改写为本审查执行。
