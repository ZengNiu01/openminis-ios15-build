# 普通源码多格式原生导入与标题余额刷新（2026-12-09）

本包在完整基线 `Minis-ZN-Apelin-complete-source-attachment-native-build-20261209.zip`（SHA256 `68ba6ab8f91ae98e82e4851c42f2223ecf6391825dc7d941ed92535919d2ec01`）之上累积交付。保留上次所有文件路径、root/Irisin 单次授权、round2/round3、5 秒最多 5 次限流重试、压缩失败继续和环境入口改动。

## 准确支持范围

| 文件后缀（大小写不敏感） | 真实容器 | 压缩过滤器 | 源码入口 |
|---|---|---|---|
| `.zip` | ZIP | 外层不压缩；ZIP条目只允许stored/deflate | 支持，独立中央目录/本地头校验保留 |
| `.tar` | TAR | 无 | 支持 |
| `.tar.gz`、`.tgz` | TAR | gzip | 支持，额外使用zlib验证CRC/ISIZE/可选头CRC |
| `.tar.xz`、`.txz` | TAR | xz | 支持 |
| `.tar.bz2`、`.tbz2` | TAR | bzip2 | 支持 |
| `.tar.zst`、`.tzst` | TAR | zstd | 支持 |
| `.gz`、`.xz`、`.bz2`、`.zst`单文件 | 非目录归档 | 任意 | 明确拒绝；改名成`.tar.*`仍必须通过TAR结构验证 |
| `.7z`、`.rar`、`.cpio`、`.tar.lz4`等 | 其他 | 任意 | 明确不支持 |

后缀、压缩magic、libarchive真实容器及完整过滤器链必须一致。每次仅注册需要的容器与过滤器；源码入口没有`format_all`或`filter_all`。过滤器注册返回WARN也拒绝，不能借外部可执行文件回退。普通SDK导入原来的tar/zip/cpio与filter_all分支保留。已有原生libarchive配方包含zlib/bzip2/xz/zstd依赖；实际iOS依赖链接与设备运行仍须Xcode验证。

## 严格校验和兼容边界

导入首先从只读描述符复制私有快照，复制前后比较size/dev/inode/mode/link count/mtime/ctime，完整校验及解包读取相同快照，每个阶段明确rewind。输入上限2 GiB、展开文件总计512 MiB、100000条目（含隐式目录）、深度64不放宽。

所有源码格式共用严格路径、规范化重复项、NUL/控制字符（含DEL）/反斜杠/盘符拒绝、硬链接拒绝、特殊文件拒绝、逐条读取错误/长度检查、安全目录逐层lstat、O_EXCL/O_NOFOLLOW写入和最终TransferTree软链接链/循环/逃逸验证。合法`./`空根目录、合法目录条目、顶层仓库文件夹、包内相对软链接支持。出现损坏不会发布项目；已有同名项目绝不覆盖。

ZIP继续独立验证原始中央目录/本地头名称、长度、CRC元数据、范围、额外字段、重叠/未列出数据，ZIP条目数据由libarchive读出校验。ZIP64、分卷、加密、自解压、非UTF-8路径和不受支持额外字段继续拒绝；ZIP链接只允许有界stored目标。

TAR在libarchive解包前完整解码到有界私有临时文件，逐512字节原始头验证校验和、UTF-8原始路径/链接、类型、尺寸、实际payload及padding、PAX记录长度/关键字和GNU longname/longlink payload；不因元数据不会写文件而跳过验证。要求两个零结束块，后续只允许零padding。gzip须是单个完整member，拒绝连接member/尾随数据；其他压缩流须完整消费输入并成功关闭。压缩校验异常、截断、头与payload不一致均拒绝。

普通PAX path/linkpath及标准时间/身份/注释字符字段、GNU长名称和普通ustar/GNU/v7 TAR支持。为避免边界歧义，PAX size覆写、global path/linkpath覆写、未知厂商PAX键、稀疏TAR、硬链接及未知类型明确拒绝；有此类元数据的归档需重新导出为普通UTF-8 TAR/ZIP。元数据每项上限1 MiB、总计16 MiB，原始头另有限额，不能用扩展头绕过额度。

## 导入和构建语义

`apelin_native(operation: sourceArchiveImport, json: {"source":{"index":0},"fileName":"GitHubTweakTemplate-v1.tar.gz","projectName":"Imported Template"}, input_path: 用户消息中的准确附件path)`。

附件定位仍只用真实消息AttachmentMeta或attachmentList；不shell搜索、不以模板替代上传源码。原始内容保留在新原生工作区`Source/`，原manifest不改，不执行上传脚本。environmentAttach读取成功终态后才绑定发起会话；不会自动重放导入。返回`sourceImportedNeedsBuildConfiguration`及缺项，不承诺Theos/SwiftPM/任意源码可直接build。

模板的GitHub/Xcode编译可以作为Apelin本机无法编译时的备用路线。本轮没有推送远端、授权远端凭据、触发GitHub Actions或实现云端调度。

## 标题余额刷新

包含`DevelopmentProviderBalance.swift`与`QuotaStore.swift`的最新修改：聊天标题位于前台时，对当前provider立即尝试查询并每60秒正常刷新；切换provider、离开前台或视图销毁时取消该循环。`automaticInterval`默认nil，只给标题传60秒；普通页面/后台全局配额策略不改。失败退避、Retry-After、凭据拒绝、能力门禁和单flight保留；失败时不保证每分钟实际联网，也不通过forced绕过冷却。

## 验证与证据

- 标准回归：`python3 tools/check-development-integration.py`，291项全部通过。
- `python3 docs/verification/rate-limit-retry-20261209/test_rate_limit_retry.py -v`：19项通过。
- `python3 src/ios/MinisTests/Standalone/verify_tool_count_compaction.py`：15项源码门禁、8个语法检查通过；真实Swift控制流fixture SKIP。
- round2/round3/root review：`tools/test-round2-integration.py` 4项、`tools/test-round3-integration.py` 8项、`tools/test-root-review-fixes.py` 6项通过。
- `python3 tools/test-source-archive-multiformat.py`：13项通过，包括编译`tools/source-archive-libarchive-probe.c`并链接本机libarchive 3.8.11/zlib，执行格式/过滤器成功矩阵、错误过滤器矩阵、截断、payload损坏、尾随数据、gzip CRC/ISIZE、单文件伪装及真实样例。Python只生成fixture和调用C程序，未用Python重写生产解析器来声称Swift通过。
- 真实上传样例9,162 bytes，SHA256 `357bcd0cd3b0918fa67f668c5a12ed205a7a37f8c142982c1ebe1958a8a66783`；C原生解码读取完整38,400 bytes TAR，19条目、24,371文件字节，未执行其代码。
- 生产`SourceArchiveTests.swift`累计21个fixture（原8个+新13个），直接调用真实SourceArchiveImport/ArchiveExtractor/SourceTARDirectory。当前无swiftc/Xcode/Apple SDK，**未执行、未typecheck**，不是13项C测试的别名。Swift tree-sitter只证明语法树无新增错误，保留两项已知基线parser限制。
- 标题两文件已做语法/源码门禁检查，未声称SwiftUI生命周期或网络频率设备实测。

完整日志、native-format-results.json和专项报告在`docs/verification/source-archive-multiformat-20261209/`。标准详细报告同时刷新在`docs/verification/integration-20261208/final-review/report.json`。

在Apple测试机运行生产测试：

```sh
cd DevKit/Apelin/Packages/ApelinKit
APELIN_SOURCE_ARCHIVE_FIXTURE=/absolute/path/GitHubTweakTemplate-v1.tar.gz swift test --filter SourceArchiveTests
```

随后使用真实Xcode/iOS SDK构建，设备验证FD传递、压缩依赖实际链接、导入取消/失败清理、会话绑定、软链接与各种压缩流；标题验证前后台切换/切provider取消、60秒正常刷新和错误冷却。此环境未执行以上Apple原生构建及设备测试。

## 完整包完整性

新ZIP独立放在`/var/minis/shared/minis-apelin/source-archive-multiformat-20261209/`，不覆盖旧包。`CLOUD-SOURCE-MANIFEST.json`与`ROOT-SOURCE-MANIFEST.json`重新生成；所有成员的SHA256/CRC/权限mode/文件类型/符号链接目标/精确成员集合逐项核对，且相对于上一完整ZIP无旧路径丢失。外部`VERIFICATION.json`、`DELIVERY-INVENTORY.json`、`SOURCE-CHANGES.json`与`SHA256SUMS`记录最终结果，不能以历史manifest代替本轮证据。
