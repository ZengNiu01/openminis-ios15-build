# 状态条／壁纸透明与 iCloud 附件改动独立审查

审查时间：2026-12-13（本会话）  
范围：`/var/minis/workspace/mdv` 中状态条皮革/原生背景、输入框/顶部壁纸透明、Irisin 安装提示、iCloud 文件附件导入与重试。只读检查；未修改 `mdv` 内任何生产源文件。独立审计脚本写在 `/var/minis/workspace/surface-cloud14-audit.py`。

## 结论

表面偏好与透明度实现整体符合预期：三项分别持久化，状态条只有底板改变透明度，输入框透明度施加在形状填充而非整个控件，导航栏透明度绑定于 toolbar 背景。壁纸不存在时 opacity 回退为 1（不透明原生背景）。命令解析和设置绑定到同一组键。附件导入在 security-scoped URL 有效期间请求云下载、等待协调读取；失败后保留原 URL 供显式重试，取消时移除注册项与占位。

**发现 1（P2，分发检查可见性）：** Irisin 安装提示目前只作为 `ProjectCheck.swift` 的 `install.service` note 输出，文案为中文“安装需要 Irisin；构建不需要 Irisin。”；但分发界面 `ProjectDistributionController.swift` 仅保留 `distribution.*` diagnostics（约 358–366 行），独立的 `DistributionCheck` 也没有 Irisin 提示。因而普通项目检查能看到这条中文 note，而“分发前检查”不会显示它。若验收要求 project 和 distribution 两处都告知 Irisin 仅用于安装，这一项尚未覆盖。建议后续确认是否把 note 纳入分发检查结果（或在分发界面另行展示），并为该入口补回归测试；本审查未改源码。

## 逐项核对

- **状态条皮革/原生背景与 opacity：通过静态核对。** `ChatRunStatusStrip` 用 `@AppStorage("chat.statusStrip.backgroundStyle")` 切换 leather/native；仅 native 胶囊填充调用 `wallpaperSurfaceOpacity`。皮革图仅作装饰底图；文本/按钮组有独立 `.foregroundColor(.white)`，闪电、状态点、圆环颜色由各自子视图指定，未对整个状态条或内容套整体 `.opacity(...)`。因此背景透明不会一起淡化标签、按钮或数据。
- **键与空壁纸默认：通过。** `ChatSurfacePreferences` 定义互不相同的 `chat.statusStrip.backgroundStyle`、`chat.composer.surfaceMode`、`chat.top.surfaceMode`。状态条默认 leather；composer/top 的属性缺省及 `@AppStorage` fallback 是 wallpaper 模式，但 `wallpaperSurfaceOpacity` 在 `hasCustomWallpaper == false` 时强制返回 1，所以没有自定义壁纸时仍是实心背景，不会透出空壁纸。
- **设置选项/自然语言命令双向同键：通过静态核对。** Appearance 设置分别绑定 statusStripStyle、composerSurfaceMode、topSurfaceMode；自然语言 `parse` 返回三类 command，`apply` 写回对应同名 key；发送路径调用 parse/apply，应用变化后由 `@AppStorage` 更新视图。三项不是互相误绑。设置提示中的快捷命令覆盖原生/壁纸方向；解析规则也包含各自 native 与 wallpaper 形式。
- **输入框和顶部透明只作用背景：通过静态核对。** `ComposerSurface` 将 opacity 放在 `shape.fill(ChatColors.inputBg.opacity(...))` 上，而不是对 content 整体 alpha；壁纸路径/原生路径分别使用 clear glass/regular glass。`NavBarStyleModifier` 仅把导航背景设为带 opacity 的 `navigationSurface`；未对标题/按钮祖先视图做全局 alpha。
- **系统红色录屏条与几何不重叠：源码结构通过，设备显示未验证。** 状态条不是顶部系统栏覆盖层，而是在 `floatingToolPreview` 的纵向内容中独占一行，位于工具预览之后；父级测量整个浮动栈，跳转/消息留白由测量高度计算。输入区由独立 bottom safe-area/inputBar 高度路径管理，没有发现用 offset/overlay 将状态条压到输入区的新增布局。顶部导航 modifier 保留系统 toolbar / safe area 机制；改动未设置隐藏系统状态栏，也未自行画录屏指示器，红色录屏指示仍由系统负责。静态代码不能证明录屏时系统红条颜色、状态栏与壁纸的实际合成层级，也不能证明所有机型/方向均不相撞，需真机确认。
- **iCloud scope、下载/协调等待：通过静态核对。** `startFileAttachmentImport` 在异步导入 Task 中先 `startAccessingSecurityScopedResource()`，整个 `await FileToolIO.run(...)` 生命周期由 defer 配对 stop；读取使用 `FileToolIO.readData(sourceURL,cancellation:)`。云文件 `requestDownload` 调用 `startDownloadingUbiquitousItem`，然后 `NSFileCoordinator.coordinate(readingItemAt:)` 的读回调取得 provider 给出的 URL 并读入 Data；不会把未水合源 URL 直接复制到缓存。下载/协调等待受 90 秒导入 timeout 限制（`FileToolIO` 自身 file I/O 默认 timeout 为 45 秒，但该导入显式传 90 秒）。协调器可由 cancellation 取消。
- **失败重试/占位取消：通过静态核对。** 失败标记为 `.failed` 且 registry 保留原 source URL；retry 从 registry 取同一 URL、同一附件 ID，把 chip 改回 loading 后重新启动 scoped import，不依赖持久 bookmark/token。成功后 forgetURL；用户移除时 registry cancel 删除 URL/task/cancellation、取消协调器并移除占位。取消分支不把 placeholder 改成 failed；缓存写入前检查附件仍存在，缓存写入失败会删目标文件。未发现取消后必然残留空占位的路径。
- **Swift 类型问题：tree-sitter 通过，类型检查未做。** 对 12 个相关 Swift 文件运行 tree-sitter Swift parser，无语法错误。tree-sitter 只解析语法，不能验证 Swift 类型推断、iOS SDK 可用性、并发/actor 诊断或链接结果。
- **Irisin 中文提示：项目检查中文覆盖已存在，分发检查未覆盖。** `ProjectCheck.swift` 输出 severity `.note` 的 `install.service`，不是 warning severity；分发检查自身无该提示，且分发 UI 会过滤掉非 `distribution.*` code，见发现 1。该文案是代码中的中文硬编码，不依赖 String Catalog，因此在该诊断路径显示中文；未见另一个对应英文 Irisin 提示需覆盖的证据。

## 实际测试

- `python3 /var/minis/workspace/surface-cloud14-audit.py`：通过。对 12 个受影响 Swift 文件执行 tree-sitter 解析，并通过偏好键、opacity 应用点、security-scope、云下载/协调、retry URL 保留/取消等源契约断言。
- `cd /var/minis/workspace/mdv && python3 test-cloud-attachment14.py`：**6/6 通过**。
- `cd /var/minis/workspace/mdv && python3 tools/test-status12-strip.py`：**7/7 通过**（仅有测试脚本资源未关闭的 `ResourceWarning`，测试通过）。
- `python3 tools/test-surface14.py`：未能作为该仓库原样回归测试运行；10 项全部在读取源文件时因脚本把 `tools/` 当仓库根目录而报 `FileNotFoundError`，且出现 `invalid escape sequence` 的 Python `SyntaxWarning`。这是测试路径/字符串告警，不代表源码失败；上述独立脚本对核心表面契约和语法另行检查通过。未改动该测试脚本。

## 验证边界

本环境没有 Apple SDK/Xcode 构建环境，也未做 Swift 类型检查、Apple File Provider/iCloud 实际下载、iOS 真机或模拟器运行。尤其 system red recording indicator 的合成、安全区键盘适配、透明材质最终可读性与 security-scope/provider 实际授权，不能由静态检查或 tree-sitter 证明；需要 Apple SDK 与真机验收。