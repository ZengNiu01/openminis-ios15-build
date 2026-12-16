# Minis 1.15.16 · 扩展附件字节与共享目录只读

基线 **1.15.15**（先装 1.15.15，再增量应用本包）。源码增量补丁，不是 DEB/IPA。

## 一、动态扩展（toolHost）附件字节

照搬 Ape 的 `AttachmentCopies` 模式：发送方描述符整读 → 临时文件 → 接收方只读描述符 → 最后一个描述符关闭即删除，附字节数与 SHA-256。

- 工具 JSON 只允许 `{"index":0}` 形式的槽位；路径、SID、host 路径、容器 URL、授权字段一律拒绝。
- 输入：App 用真实会话目录打开只读描述符（`S_IFREG`、≤200 MiB），daemon 再 `fstat`/`lstat` 复核。
- 输出：App 建 0600 独占暂存，边写边算 SHA-256；**仅扩展正常返回后**用同目录 `link()` 原子发布，不覆盖（`EEXIST` 换名），超限删除，失败清理。
- 回给模型：`attachmentDelivery.published = [{name,target,bytes,sha256,minis_url}]`，`target` 仅 `attachments` / `workspace`。
- 同一 request id 不重复发布；未知结果标记 `outcome_unknown`，不重放。
- 已对齐 daemon 侧 32 MiB → 200 MiB 上限（此前 32–50 MiB 会被拒绝）。

## 二、共享目录只读（nativeFileRead）

`nativeFileRead` 的只读范围扩展到 `/var/minis/shared`、`/var/minis/memory`、`/var/minis/skills`，以及每个已挂载的 `/var/minis/mounts/<name>`：

- 仍走 App 自己打开的只读描述符 + `pread` 分页（≤256 KiB/页，text/base64），不复制；
- 逐级 `openat` + `O_NOFOLLOW`，拒绝符号链接、硬链接、FIFO/设备、目录、隐藏文件、`..` 与越界路径；
- 单文件 ≤2 GiB 可分页读完，超出拒绝；
- 会话四目录规则一字未改；共享根是全局只读，**不含**任何会话私有数据；无写、无删除、无任意设备路径。

## 验证

- 新增专项：toolHost 附件 21 项、共享目录只读 14 项，全部通过；
- 语法：113 个 Swift 文件，新增错误 0（2 条为基线已知解析器局限）；
- 回归：`test-status12-strip` 7、`test_routed_input` 7、`test_root_authorization` 25、FD4 桥接 PASS。

**范围限制**：无 Apple SDK／Xcode／设备。以上为源码契约与真实 POSIX 夹具（ctypes 加载生产 C）证据，**不代表编译通过或真机行为已验证**。需真机确认：XPC 描述符槽位、扩展实际读写、mounts 上 iCloud/网络卷的行为、`minis://` 链接能否打开。
