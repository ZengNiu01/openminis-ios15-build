# Minis 1.15.11 原生执行与文件直读补丁

适用基线：1.15.10源码（1.15.9完整源码应用已发布1.15.10补丁后的状态）。本包是源码增量，不是DEB或IPA。必须同时重新构建App与原生引擎并安装匹配产物，旧daemon不认识新增协议；仅替换提示词不会得到本轮功能。

## 应用与回滚

解压补丁后，将下述ROOT替换为现有1.15.10源码根目录，在补丁目录执行：

```sh
python3 apply_patch.py check --root "ROOT"
python3 apply_patch.py apply --root "ROOT"
python3 apply_patch.py verify --root "ROOT"
# 撤回本补丁（仅在文件仍匹配本补丁时）
python3 apply_patch.py rollback --root "ROOT"
```

check会核对全部被修改文件的原始SHA256。遇到用户改动冲突会在写入前停止，不覆盖自定义修改。payload是修改后的文件，before用于回滚，PATCH-MANIFEST.json逐项记载前后摘要。未修改的文件保持不动。包内SHA256SUMS用于核对成员，外层SHA256SUMS用于核对ZIP。

## 本次修复

1. 模型推理由当前Minis会话负责。新增nativeRunStart/nativeRunAttach/nativeRunList/nativeRunCancel，直接复用原生进程执行器，无需Apelin模型账号，不查询provider，不复制Minis密钥。执行拥有持久task、真实退出码/stdout/stderr，executionID与命令/目录/输入版本指纹绑定；断连先查原任务，主机重启不重放命令。
2. 引擎设置agent.permissionMode和agent.asksBeforeScreen真正接入，不再写死Confirm/true。完全模式按上游Ape语义允许root免逐条确认；严格/宽松的root命令保留精确确认与设备所有者验证。屏幕询问独立生效。权限设置仍由用户选择，本补丁不自动提升模式，不把模型登录当root权限。
3. installedPackageList读取实际设备包，包括外部安装；removeInstalledPackage使用真实packageID及expectedVersion，通过Irisin事务卸载，不依赖旧installationID。明确卸载指令的一次性授权绑定精确包ID或唯一真实名称，错目标不消费。跟踪到回执并核对包实际已移除；未知结果保原事务核对，不重发，不把删除历史当卸载，也不暗中注销SpringBoard。
4. nativeFileRead直接对当前会话workspace/attachments/offloads/browser的原文件分页读（text或base64，每页最多256KiB）。C路由逐级openat，不建立中转副本；原生脚本input={index:0}直接继承同一个只读文件到stdin和FD3，MINIS_INPUT_PATH=/dev/fd/3。SDK/归档也继续用描述符，不必模型搬运。
5. installPackage可直接接原始.deb附件：artifactID="input"、digest为真实SHA256、input={index:0}，外层input_path指向现有附件。直接复制到唯一root私有摘要校验暂存，不先复制到开发中心。归档验证仍需稳定快照，优先APFS fclonefileat写时复制，支持条件不符时走原缓冲复制；验证与提取使用同一快照。SDK/专用归档发布树沿既有rename，不额外复制。
6. 动态扩展toolHostOpen/Call/Close无需模型登录，按真实安装manifest及返回schema调用，session归属绑定captured caller，禁止他会话接管和未知结果自动重放。该桥接目前支持文本与schema；输入附件及输出附件字节交付尚未接入，返回会明确metadataOnly，不能把槽号当可读路径。
7. 对照上游77项工具，更新15个内置技能、技能库存及生成器、工具说明和系统提示词，删除把普通原生调用导向第二模型登录的旧规则。专用接口优先，其他设备命令使用nativeRun。确实另开原生模型代理时，其模型账号需求仍独立；Git等远端服务仍使用自身真实认证。
8. 执行状态仅在底部测量行显示，移除消息尾部重复副本和向下14pt偏移；状态行与工具预览整体测高，供消息避让和跳转按钮使用。连接中断改为应用内横幅，当前会话也可见，保留提示音并避免重复横幅音，不再弹阻塞式连接对话框。
9. App、扩展、云构建及打包默认版本递增为1.15.11。

## 验证实况

- 346项累计便携检查通过，failed=0，覆盖原生C路由/源码协议/事务模型/构建打包夹具等；不等于346项iOS设备测试。
- 12项本轮集成检查通过；39项原生执行接线/语法与实际Linux POSIX输入探针通过。
- 98项直接编译生产DevelopmentInputScope.c并调用的文件访问检查通过：四目录原dev/inode、只读/CLOEXEC、分页内容、无新增中转文件、越界/跨会话/链接拒绝、大文件尾页等。
- 13项快照策略便携参考检查通过；未执行生产Swift/APFS分支。
- 33项前版连接/确认检查、25项root专项、7项provider专项及6项review检查通过；其中部分已包含在累计检查，不能直接相加为独立总数。
- 修改Swift按原基线对比语法树，无新增解析错误；既有@_silgen_name等解析器局限保留在证据中。
- 补丁check/apply/verify/rollback/check真实预像验证、冲突时无写入、保留无关文件、ZIP全部成员CRC与SHA256核对，结果见VERIFICATION.json。

未运行Apple SDK Swift类型检查、Xcode/云编译、DEB构建或iOS真机测试。真实Irisin移除/冷启动/断线续查、Full与屏幕权限、Darwin FD继承、APFS克隆物理占用、窄屏/横屏布局均需设备验收。本补丁不宣称已修复另一个会话报告的黑屏崩溃。

## 完整排查后仍明确的边界

- 本文件直读入口只覆盖发起会话四目录；shared/memory/skills和外部挂载并未在该只读打开器中新增授权。它们继续使用Minis既有授权文件工具，不能按猜测宿主路径访问其他会话或配置秘密。
- 动态工具没有独立安装清单API；需真实manifest ID，使用原生执行器读取已安装agent-tools目录/manifest可辅助发现，不能把项目模板extensionList当作agent-tool清单。ToolHost附件字节交付待后续单独实现。
- 长时间原生脚本有任务状态与结束输出，不等于逐行实时输出；stdout/stderr各限制256KiB。命令超时不证明Irisin已经提交的独立事务取消。
- 内置技能路由已更新，不擅自覆盖用户自行安装/编辑的技能；旧自定义技能如带旧代理登录说明需按新schema修正。

详细审计及分支证据在docs/verification/round12-20261212/。最终设备执行结果仍以真实原生回执为准。
