# 按实际构建目标核对 Swift 需求

`tools/devkit-source-requirements.py` 是标准库、只读的静态图工具：不调用 Swift、不执行 `Package.swift`、不联网、不构建、不签名、不修改源码。它复用已有 `apelin-preflight.py` 的小型 PBX 图解析器，不导入 `minis-compile.py`、`devkit-cache-build.py` 等构建执行器。

## 命令

```sh
python3 tools/devkit-source-requirements.py --scope all
python3 tools/devkit-source-requirements.py --scope mainapp
python3 tools/devkit-source-requirements.py --scope devkit
python3 tools/devkit-source-requirements.py --build-target WorkerBuild
python3 tools/devkit-source-requirements.py --build-target Apelind --build-target WorkerLogReader
python3 -m unittest discover -s tools/source-requirements-tests -v
```

默认 `all` 为 Minis 主程序（包括其嵌入的三个原生扩展）加 `Apelind`、`WorkerEnvironment`、`WorkerBuild`、`WorkerAgent`、`WorkerDiagnostics`、`WorkerLogReader`。不是上游 Apelin UI 的完整 target。`--build-target` 可重复并覆盖 `--scope`，不修改生产目标。

输出 JSON，存在缺包、计算式图、未知编译设置或其他阻断时返回 **2**；否则返回 **0** 只表示支持的字面量本地图已完成盘点，不代表能编译。可用 `--output FILE` 保存同一 JSON。

## 稳定 API

通过 `importlib.util.spec_from_file_location` 导入文件后：

```python
data = module.report(root)  # 默认完整合并构建范围，不省略 WorkerAgent
# module.describe 与 report 等价；analyze 也保留。
data = module.report(root, build_targets=['mainapp'])
```

核心字段：

- `requiredPackages`: 真正有可达编译 target 的包；每项含 `name`、`path`、`manifest`、`minimumToolsVersion`、`selectedTargets`、`declaredLanguageModes`。
- `unusedPackages`: 无根产品、无可达 target、无 manifest 声明边的本地包；仅列路径，不读取其 tools 版本作为需求。
- `unresolvedExternalDependencies`: 未提供本地源码的 URL、来源、产品及 `role`。`compile-required` 与 `manifest-declaration-envelope` 不混淆。
- `blockers`: 所有阻断，包括缺失本地包、未知 target/product、计算式 manifest、选择未明的版本化 manifest、可达二进制/宏/插件、循环依赖及不透明编译设置。
- `minimumToolsVersion`: **可达编译包 manifest 的已知下限**；`minimumToolsVersionComplete` 为 false 时绝不是完整图的最高需求。
- `packages`: 包含编译包及独立列示的声明包，其 `role` 区分二者。
- `nativeTargets`、`selectedTargets`、`targetEdges`: 原生产品根、可达 SwiftPM target 和依赖边，保留追溯证据。

不得因已知下限低于现有编译器，就忽略 `blockers` / `unresolvedExternalDependencies` 或宣称可构建。

## 三层事实，不能互换

1. `selectedManifestToolsVersionLowerBound`：编译闭包所涉包 `swift-tools-version` 元数据下限，不是 Swift 源码语法分析结果。
2. `declarationEnvelopeToolsVersionLowerBound`：从这些包的所有 `.package` 声明保守展开的独立解析包络。未被产品使用的声明依赖不因此变成必编译 target；本工具不冒充 SwiftPM resolver，也不证明 SwiftPM 必然评估这些 manifest。例如主程序只使用 ApelinKit 的 Core/Protocol，但该 manifest 声明的 Formats/Toolchain 工具元数据为 6.0，工具会分别列出，不隐藏此解析不确定性。
3. `languageModeCompilerLowerBound`：每个 target 的允许语言模式列表取最低选项，再对目标集合取最高下限。支持 `[.v5,.v6]` 不等于必须用 6。target 级 `.swiftLanguageMode` 可覆盖；`sourceSyntaxMinimumCompilerVersion` 始终为 null，必须靠真实编译器和 SDK 检查语法、类型、ABI、系统 API。

显式支持字面量产品、target、包依赖、本地 target 字符串及带 package 的 `.product`、iOS/macOS 平台条件、不可变字面量共享 SwiftSetting 数组。计算式图、条件 manifest、未知选项均不静默跳过。只在可达 target 上检查二进制/宏/插件，不把无关 test target 当作生产需求。

`--sources CATALOG` 可读取与缓存工具形状相容的 `{"schemaVersion":1,"packages":[{"url":"...","path":"..."}]}`。相对路径基于目录文件所在位置。额外 revision/hash 字段不在此工具内鉴权；始终 `sourceCatalogProvenanceVerified:false`。真实缓存生产仍须已有工具的 Git pin/hash 校验和真实 SwiftPM resolution。

## 当前工程结论

Runestone 属于上游 Apelin UI，当前 Minis 主程序及六个服务/worker 的产品/target 闭包均不使用，不能以它抬高本次需求。ApelinAgent 则不同：`WorkerAgent -> ApelinAgentWorker -> ApelinAgent -> KWWKAgent/KWWKMCP/KWWKAI` 是真实生产依赖，完整合并范围必须保留其 tools 6.1 阻断。任何报告精确化都不意味着删除该 worker、删包、改 manifest 首行或将 Swift 5.9/5.10 冒充 6.1。
