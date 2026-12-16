# 实际构建链推进记录（2026-12-06 15:56接续）

本轮按关闭具体构建阻断汇报，不再用固定50%替代结果。完整App/iPhone设备编译与安装仍未完成。

## 已实际关闭

1. `deps/resources/RootfsPatch.bundle`缺失：从固定原iSH源复制全部3文件，逐SHA一致。
2. `deps/resources/alpine-rootfs.zip`缺失：官方Alpine3.21.0 aarch64源归档及官方sha256校验通过，用真正编译的原iSH fakefsify转换。519源条目、520数据库路径、88普通文件逐SHA、aarch64 BusyBox、guest sh链接数据、SQLite完整性与checkpoint、ZIP CRC与全成员字节校验通过。ZIP3936900字节 SHA ab3b6123f1cfdc687b3e6f2a7d25c7765b0c0e18f7049082082ad5c0a1e07612。guest程序未执行。
3. 空Preview Assets.xcassets仅Contents.json无运行内容，移除资源编译成员，保留源目录；Share上轮已直接原controller入口。
4. 验收输入摘要漏链接：改no-follow枚举，真实18链接目标及kind/SHA纳入前后输入摘要，逃逸路径拒绝。
5. 生命周期测试40秒子进程预算不足：提高120秒，所有旧状态机/诊断断言不变，19项重测PASS94秒。

## 来源验证故障的准确定性

原workspace路径readlink间歇ENOENT仍可复现，不能称底层修复。相同25725文件+18链接完整复制/tmp/minis-completion-1556逐字节核对一致；其3次6233源验证与12测试通过。完整隔离工程289tests44gates0FAIL（isolated-full-qa2），包括所有三来源门禁和资源12tests；18links均入SOURCE-INPUTS。故采用等字节隔离构建工作路径，不删除链接/不跳过校验。原路径失败日志保留。strace因宿主ptrace不支持而未采到syscalls，不冒认根因已唯一定位。

## 新NIO真实可组装源码端口

原19API typedthrows->rethrows端口保留。新增nio-async：4源文件，4现代隔离/区域转移API用编译器分支保留，保留已有旧API，2个旧版checked/unsafe continuation实现保留T:Sendable，3源码测试PASS。新增nio-posix：2个真实asyncDo/withEventLoopGroup旧实现，函数体错误传播、未取消Task清理逐字保留；Embedded2属性守卫且usableFromInline保留。完整assemble-nio59.py：原758源文件逐SHA验证、11overlay、Collections1.1.4/Atomics1.2/System1.4共815源文件固定。无远端resolve。5源码测试PASS，包含补丁零fuzz重放和完整assembly。

新入口deps/agent-port59/test-nio59-device.py选择确切Swift5.9.2、真实SwiftPM、单独wrapper只编译真实NIOCore/NIOEmbedded/NIOPosix和原6XCTest；不编原现代test helpers冒认compatible。本机无swift，实际exit78、semanticTestsExecuted=false。不能把Python/tree-sitter测试说成Swift语义编译。Modern grammar对上游空元组有3missing nodes，保留原诊断比较，不掩盖为全Swift parse PASS。

## Agent/kwwk候选

新deps/agent-port59/agent-kwwk已实际生成189个overlay，417生产Swift文件的825末尾括号逗号回移，actor/Sendable/MainActor声明计数保持，SSL2指针常量加旧编译守卫。完整12包+NIO候选+3精确C子模块整树已组装；10源码测试主线程重跑PASS。PKCE/BM25/取消/SessionEventLog4真实XCTest源提供，未执行Swift。代理余额403中断，最终行为测试文件关闭actor修改后未在Swift执行。生产Agent/原源/原锁未应用，不能称兼容完成；下一步真实Swift59语义及Crypto/ASN1/SSL默认Apple条件验证后再接入。

## 仍需完成

主App真实Assets.car与启动屏编译（空Preview已消除）；VAD/ONNX/WebRTC源原生闭包；libgit2源码构建本轮并行执行；完整主锁/主与engine缓存recipe；真实Swift5.9.2+SDK17.2全模块对象编译/链接；RootHide信任XPC/设备运行，iOS15port。

官方ONNXRuntime v1.20.0 codeload本轮仍HTTP404、git ls-remote连接重置。失败不等于仓库不存在；未换二进制XCFramework伪称纯源。

源码产物根workspace/mdv；真实日志workspace/completion-1556。上轮WIP不包含本轮新增，不作最终交付。
