# Minis 1.15.14 · 增量源码补丁

基线 **1.15.13**（先应用 1.15.12、1.15.13，再应用本包）。这是源码增量补丁，不是 DEB/IPA，也不是可直接安装的产物。

应用顺序（在每个包自己的目录执行，`ROOT` 指同一个工程根目录）：

```sh
python3 apply_patch.py check  --root "ROOT"
python3 apply_patch.py apply  --root "ROOT"
python3 apply_patch.py verify --root "ROOT"
```

撤销按反序执行各包 `rollback`。预像冲突时保留本地修改，不强行覆盖。应用后需重新构建，并沿用匹配的原生引擎。

## 本包内容

### 1. Ape 内置技能完整内置（15 项）

- 保留上游 15 个技能、4 个原始附件（`ApelinBootstrap.h`、`Tool.entitlements`、`depiction.json`、`apelin-project.schema.json`）。
- 每项正文顶部新增「Minis 执行适配」段：当前 Minis 工具入口、实时 schema 优先、权限与 root/screen 边界、附件直读与 `nativeRunStart`、Irisin 终态核对、未知结果不重放。
- 每项附带 `references/upstream-source.swift`（逐字上游源码，供对照）与 `references/minis-native-usage.md`（统一调用说明）。
- 上游正文中的 `apelin_*`、`shell_run`、Ape 审批与路径规则明确标为「仅用于对照，不是可调用工具」，执行以 Minis 实时 schema 为准。
- 生成器与技能库存同步，`SkillStore` 升级时保留用户技能与启用状态（静态核对，未做设备安装验证）。

### 2. 真实网络异常恢复七次倒计时

- `NSURLErrorDomain -1005` 等真实传输错误重新进入既有倒计时 `[5, 5, 10, 5, 10, 20, 10]`，与 429／外层失败共用连续失败预算。
- 仅完整有效响应重置预算；纯思考、慢首包、NWPath 抖动不触发重试；已完成的工具与原生变更不重放。
- 1.15.13 移除的 10 秒竞速、60+5 自动暂停、health 主动断流保持移除。

### 3. 状态条外观与壁纸透明度

- 状态条背景可选**皮革**／**原生**（`chat.statusStrip.backgroundStyle`）。
- 输入框与顶部导航可选**原生**／**跟随壁纸透明**（`chat.composer.surfaceMode`、`chat.top.surfaceMode`），透明度读取现有「背景透明度」。
- 透明度只作用于背景层，文字、按钮、状态点、圆环保持不透明；无自定义壁纸时回退为不透明原生背景。
- 支持聊天指令：`状态条换成皮革背景`、`状态条换成原生背景`、`输入框跟随壁纸透明`、`输入框恢复原生`、`顶部栏跟随壁纸透明`、`恢复顶部栏原生背景` 等（闭集正则，拒绝混合/否定句）。

### 4. 输出指标对调与单项关闭

- 两处位置固定：消息区玻璃徽标、状态条右端。
- 可**对调**两处各显示的值：徽标显示 Token 数 / 状态条右端显示速度，或反之（`chat.statusStrip.outputMetricPlacement`）。
- 可**单独关闭** Token 数或输出速度（`outputTokensVisible` / `outputSpeedVisible`），但两项至少保留一项：UI 拒绝同时关闭并给出原因，启动时也会自愈为「Token 数开、速度关」，不会持久化双关。
- 关闭后该处不占位、不留多余分隔线，状态条自动收缩；两行模式仍成立。
- 数值全部来自本轮真实数据（`outputTokens`、`tokensPerSecond`，估算带 `≈`）；无数据显示 `—`，不显示 0，不做旋转动画。
- 入口：点击状态条 →「运行指标」页 →「状态条输出显示」段（两个开关 + 交换按钮 + 说明）。

### 5. iCloud 文件附件

- 系统文件选择器选中云盘文件后，先插入加载占位，等待 File Provider 下载与协调读取完成再导入，保留选择顺序。
- 单项失败只标该项失败并显示「下载失败 · 点击重试」，可原位重试；超过 100 MiB、空文件、下载或读取错误给出中文原因。
- 移除附件会取消对应导入任务与协调读取；不写入书签、不修改 iCloud 账户或系统设置。

### 6. 内置浏览器 WebContent 进程终止

- 终止回调不再直接加载已死亡对象：保留标签身份、URL、UA 与 `WKWebsiteDataStore`（Cookie 保留），切换到新的 `WKProcessPool`，由用户点击重试加载原地址，不自动重放页面操作。
- 迟到的回调按实例身份丢弃；重试使用真实失败地址。
- 新增持久诊断 `Library/Logs/BrowserDiagnostics/webcontent-terminations.log`，记录时间、标签、host 哈希、应用内存、出现次数，并在设置「崩溃诊断」中列出、纳入导出 ZIP；面板显示期间每秒探测 URL/标题，空白状态以弱信号记录（每分钟每标签一次）。
- 聊天内网页预览（sheet 与全屏）同样处理：终止后**重建 WKWebView 实例**（共用配置与 Cookie 数据存储），再显示可重试错误；重试在存活实例上加载原地址，不再对已死亡对象 `reload()`。
- 明确区分「WebKit 报告进程终止」与「终止原因」：公共 API 不提供 WebContent PID 与内存，诊断中标注 `webcontent_memory=unavailable_via_public_api`，不臆断为内存杀进程。

### 7. 原生产物 FD4 桥接（ZIP／日志／JSON）

- `nativeRunStart` 新增 `outputName` + `outputTarget`（仅 `attachments`／`workspace`）。App 在**真实会话 SID** 目录创建 0600 独占暂存文件并以 FD4 传给原生脚本；模型 JSON 不能提供主机路径、SID 或授权字段。
- 扩展名白名单 `.zip .json .log .txt .tar .deb`，单文件上限 50 MiB（daemon 侧超限截断并结束进程组，App 发布前再校验）。
- 仅任务终态 `.succeeded` 才发布：流式复制 + SHA-256 + CRC32 校验、`fsync`、同目录硬链接原子提交（不覆盖已存在目标）；失败、取消、中断清理暂存。
- `nativeRunAttach` 回执附带 `publishedOutput`（`path`、`minis_url`、`bytes`、`sha256`、`crc32`），链接形如 `minis://attachments/<name>`。
- 不再依赖 daemon 的 `/tmp`：脚本应写入 FD4／`/dev/fd/4`。重复 attach 不重复发布；App 重启后不猜测 SID、不重放。

### 8. 构建分发页中文提示

- 「安装需要 Irisin；构建不需要 Irisin。」同时出现在项目检查与构建分发页（原有英文警告已替换）。

## 验证

- 累计回归：**346 项通过，0 失败**（`tools/check-project-picker-direct.py`）。
- 本次新增专项：输出指标对调 12 项、外观/壁纸 11 项、iCloud 6 项、浏览器恢复 5 项 + 诊断 7 项、网络重试 8 项 + 调度 10 项、技能 11 项、FD4 桥接 POSIX 探针与 11 条源码契约，全部通过。
- 语法：`check-development-syntax.py` 覆盖 111 个 Swift 文件，新增错误 0。
- 包完整性：成员 CRC/SHA-256、基线 + 补丁清单一致、应用/回滚/冲突保护测试。

**范围限制**：本环境无 Apple SDK、Xcode、Swift 编译器与 iOS 设备。上述是源码契约、POSIX 探针与语法树证据，**不代表 Xcode 编译通过或真机行为已验证**。需真机确认：透明度与材质可读性、iCloud 实际下载、WKWebView 进程恢复、XPC 描述符传递、技能升级安装与偏好保持。
