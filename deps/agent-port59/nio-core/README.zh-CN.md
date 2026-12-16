# NIO2.98.0 NIOCore Swift5.9 rethrows 局部源码端口

本增量包含5个真实NIOCore源文件的19个公开泛型API回移分支、逐API端口记录、可重放补丁、6个真实NIO XCTest行为测试及离线结构验收器。它是可审查的局部源码增量，尚未完成Swift5.9.2语义编译或完整Agent兼容验收。

## 固定来源与范围

精确NIO2.98.0提交：`cd6710454f25733900e133c6caf5188952763c36`，来源为`deps/agent-swift59/nm`。原归档SHA256：`17d9db1c019879b3d4bf7b9127892b93ad517eb456de8395fe11904b0e4fdfec`；原758文件目录SHA256：`5991f35949ad5d1152eb926a544a9ae980696a3c0d79d31e05ea6caf568bfd29`。本端口补丁SHA256：`b2b2a1aa46b2186ad80f17b0162c2ff037a1a52e0f04df43ae2ffd326aa45319`。

新增源码全部位于本目录。原NIO2.98、生产选中NIO2.103、其他21对象原源、Agent Package.swift/Package.resolved/Sources/Tests均未应用补丁。没有删Agent功能、替换生产SDK或引入stub。`overlay/`只包含改动的5个完整源文件；整合时应将它覆盖到单独复制的完整NIO2.98源树，保留其余上游文件和LICENSE/NOTICE。`nio-core-swift59.patch`可以`patch -p1 --fuzz=0`应用于副本。

## API逐项端口清单

|源文件|公开API|数量|回移行为审查|
|---|---|---:|---|
|ByteBuffer-core.swift|withUnsafeMutableReadableBytes|1|CoW在回调前执行，直接传播回调错误；不变更索引。|
|同上|withUnsafeMutableWritableBytes|1|CoW后交付可写区；不提交writerIndex。|
|同上|writeWithUnsafeMutableBytes|2|保留有minimumWritableBytes和deprecated两重载；回调成功后才移动writerIndex。|
|同上|withVeryUnsafeBytes / withVeryUnsafeMutableBytes|2|保留全切片存储和可变分支CoW；不添加回滚。|
|同上|withUnsafeReadableBytes|1|readerIndex..<writerIndex切片保持不变。|
|同上|withUnsafeReadableBytesWithStorageManagement / withVeryUnsafeBytesWithStorageManagement / withVeryUnsafeMutableBytesWithStorageManagement|3|保留passUnretained、指针生命周期契约及CustomByteBufferAllocator SPI。|
|同上|modifyIfUniquelyOwned|1|非唯一所有权时不调用回调且返回nil；唯一时直接调用，保留抛错前inout修改。|
|ByteBuffer-aux.swift|readWithUnsafeReadableBytes / readWithUnsafeMutableReadableBytes|4|保留Int和(Int,T)重载；回调成功后才移动readerIndex，抛错前内存写入和CoW不回滚。|
|ByteBuffer-views.swift|withUnsafeBytes / withContiguousStorageIfAvailable|2|保留view范围和bindMemory；透过回移后的底层API传播错误。|
|ByteBuffer-binaryEncodedLengthPrefix.swift|writeLengthPrefixed(strategy:writeData:)|1|保留原do/catch、writerIndex回滚和throw error；保留长度保留区等长、缩短、扩展三个分支。|
|NIOLoopBound.swift|withValue|1|保留EventLoop前置检查；保留回调抛错前对box值的修改。|

每个函数采用`#if compiler(>=6.0) && !NIO_SWIFT59_RETHROWS`保存原typed-throws函数，`#else`提供Swift5.9的普通throwing闭包参数和`rethrows`函数。Swift6现代分支逐字保留原函数。测试开关允许在真实Swift6.1+宿主上强制运行legacy分支，不需要伪造5.9编译器版本。

回移移除的是这些已逐项审查函数的错误类型泛型；T/R/Strategy/Success等有效泛型全部保留。函数体中仅将显式转发闭包的`throws(ErrorType)`注解改为`throws`，原执行语句和顺序保持逐字一致。所有legacy函数均为`rethrows`，非抛错闭包调用不需要try；真实抛错仍经try原样传播。Swift5.9无法表达Swift6的静态具体错误类型，legacy分支会将该静态保证放宽为Error；这是明确API差异，不能宣称ABI或完整类型系统等价。调用者显式依赖typed-throws函数类型的情况仍需真实编译确认。

`port.json`包含19份原函数/legacy函数全文、各自SHA256、原行号及逐API说明。`evidence/call-sites.log`列出NIO Sources/Tests、kwwk Sources和Agent Sources的326行相关调用/声明，调用名与标签保持不变。此日志是调用清单，未冒称所有调用点已经语义编译通过。

另3个typed-throws Span API（writeWithOutputRawSpan、ByteBuffer.init(initializingWith:)、ByteBufferAllocator.buffer(initializingWith:)）位于原`#if compiler(>=6.2)`内，保持原样，不把Swift5.9不启用的API伪造为可用。

## 允许范围内的依赖候选

`candidate-dependencies.json`记录下列精确候选及主依赖源码目录的SHA256。没有改生产锁，没有执行SwiftPM resolver。

|候选|提交|本轮逐文件核对|
|---|---|---:|
|Collections1.1.4|671108c96644956dddcd89dd59c203dcdb36cec7|592|
|Atomics1.2.0|cd142fd2f64be2100422d658e7411e39489da985|147|
|System1.4.0|c8a44d836fe7913603e246acab7c528c2e780168|76|

三者都在NIO2.98字面允许范围内，Collections同时符合kwwk>=1.1.0，Atomics符合HTTP2>=1.0.2。NIOCore目标直接依赖DequeModule/Atomics，不直接依赖SystemPackage；文件系统目标的System边不能冒认全是Agent可达输入。候选支持的是先使用已有传统Deque/ManagedAtomic实现的路线，不是Collections1.7非拷贝实现的机械语法删改。本增量的逐API端口验收针对上表19个NIO API；三依赖的全量调用签名/并发内存序行为尚未编译验收。

## 可运行验收

在工程根运行（Python依赖tree-sitter0.27.0、tree-sitter-swift0.7.4及patch）：

```sh
python3 deps/agent-port59/nio-core/prepare.py
python3 deps/agent-port59/nio-core/check.py
python3 deps/agent-port59/nio-core/inventory.py
python3 deps/agent-port59/nio-core/check-original-files.py
```

`check.py`实际4项Python测试通过，包含字节/patch篡改拒绝、函数体改动检测与完整overlay验收。它绑定不可变catalog、原758文件和原归档哈希；19个legacy函数及XCTest源码通过tree-sitter语法树解析；移除双分支包装逐字恢复原文件；补丁零fuzz重放产生相同overlay。此结构解析不是Swift编译器解析/类型检查。

`tests/NIOPort59RethrowsTests.swift`的6项XCTest覆盖全部19个重载的无try调用、同一Error实例传播、读写索引提交、抛错后的容量/字节变化、CoW与shared时跳过回调、长度前缀三种保留区及回滚、LoopBound抛错后值变更。测试导入真实NIOCore/NIOEmbedded，没有模拟模块。可在真实Swift6.1+宿主运行：

```sh
python3 deps/agent-port59/nio-core/run-swift-tests.py --branch both
```

运行器复制精确NIO2.98和三候选到临时目录，将测试加进原NIOCoreTests目标，分别使用独立scratch目录运行原分支和`-DNIO_SWIFT59_RETHROWS`分支。它保留上游manifest、其他测试和生产目标，不降低manifest后冒认可构建。当前宿主无swift/swiftc，实跑退出78：`Swift compiler not found`，6项Swift测试尚未执行。

## 实际日志与完整性结果

原始日志均在`evidence/`：`generate.log`、`check.log`、`candidates.log`、`swift-tests.log`、`call-sites.log`、`remaining-syntax-candidates.log`、`original-regular-files.log`和`original-source-check-retry.log`。

独立只读完整性复查核对21对象7900文件、Agent228个拥有文件快照、16pin原锁及所有原归档/目录SHA256，退出0。原有`tools/agent-backport-check.py`首次遇到挂载层readlink的FileNotFoundError，原始失败保存在`original-source-check.log`；未修改旧工具或原链接，直接重试后退出0，报告`objects_verified=21/files_verified=7900/result=provenance_passed_compatibility_blocked`。初次缺patch程序的失败也保存在`check-initial-missing-patch.log`，安装patch后的真实通过在`check.log`。未用后一次通过掩盖早先失败。

## 仍需后续端口的边界

NIO2.98原manifest tools6.1、Lifetimes及MemberImportVisibility配置未改。NIOCore/AsyncChannel.swift默认可达executeThenClose包含`isolation actor: isolated (any Actor)? = #isolation`与`sending Result`，NIOLoopBound.makeBoxSendingValue另有默认可达`sending Value`重载；NIOEmbedded/AsyncTestingChannel.swift有`nonisolated(unsafe)`。它们没有因本次19个API回移自动兼容5.9。`remaining-syntax-candidates.log`是未经条件裁剪的原始候选列表，不能把其中所有命中都称为iOS默认阻断。

后续应独立审查这些并发隔离/Sendable语义及清单版本化，再在原机Swift5.9.2/SDK17.2做真实语义编译。生产Agent/kwwk/Crypto/HTTP2/SSL、Swift Testing基础设施和iOS16.1.1上的网络/TLS/HTTP2/MCP/OAuth/取消并发运行回归仍未由本增量验收。保留所有功能、最终只源码的要求保持有效；本轮没有产出IPA或二进制。
