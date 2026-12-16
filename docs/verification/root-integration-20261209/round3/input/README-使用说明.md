# Minis 第三轮云端构建修复包

对应成功构建 #8，提交 bb519b7ea23bceba28e7f03fed539be7469877e1。
构建地址：https://github.com/ys8smjzty4-dot/ZengNiupackages/actions/runs/48083188229
GitHub 显示 Success，耗时 1h 15m 57s；本包未包含安装包和第 8 次完整云端日志（尚未下载），未进行设备运行验证。

## 问题与修复

1. FFmpeg bin2c 主机生成器：为 macOS 主机明确指定 clang、SDK、目标和链接参数，添加 ad-hoc 签名、签名校验及实际执行探针；保留 iOS 目标配置。
2. WidgetBundle 可用性分支：将系统版本判断移入显式 return 的辅助方法，保留旧版 Widget 与 Live Activity 的互斥选择，避开 result builder 分支限制。
3. Swift toolbar 与日志插值：改用系统 toolbarBackground 的泛型调用，将 Substring 转为 String；将初始会话加载移入 @MainActor 异步方法，拆开加载与过滤表达式。
4. 引擎 JSONValue 类型冲突：在主源码与 overlay 两份 ToolRunner.swift 中分别限定 8 处 KWWKAI.JSONValue。
5. 云端环境及调度：工作流提供 Python 3.12、Go 1.25.5、GOEXPERIMENT=nojsonv2、Metal 组件及诊断步骤；ARM runner 容量不足后切换 macos-26-intel。调度调整是 CI 配置，不是应用源码补丁。

## 应用方式

本包基线为第三轮提交的原始源码，不适用于任意其他版本。先备份源码，确认 original/ 中的文件与你的源码一致。

方式一：在原始源码根目录运行以下四条命令（将补丁包路径替换为实际解压位置）：

    python3 /补丁包/scripts/patch-round3-host-tools.py .
    python3 /补丁包/scripts/patch-round3-widget.py .
    python3 /补丁包/scripts/patch-round3-swift.py .
    python3 /补丁包/scripts/patch-round3-engine.py .

脚本使用锚点检查，不应重复应用。每次执行会生成 cloud-output/evidence/ 下的修改前后 SHA-256 记录。

方式二：检查 source-fixes.patch 后，在源码根目录使用 patch -p1 应用；或按相对路径替换 fixed/ 下六个源码文件。上述三种方式任选一种，不能重复叠加。

fixed/cloud-output/evidence/ 是本次导出时生成的证据，不是应用源码。
reference/cloud-round3.yml 是成功构建工作流参考，依赖原仓库 cloud-round3-parts/ 分块，不可直接放进缺少分块的其他仓库运行。
reference/repository-fixes.patch 用于构建仓库 362ad76 基线，包含四个修复脚本及后续工作流差异；不要将它当成应用源码补丁使用。

## 校验与日志

本次已在原始文件副本上重新执行四个补丁脚本，检查六个源码文件均发生预期修改、两份引擎各 8 处限定类型、FFmpeg 脚本 bash 语法通过，并进行 ZIP 完整性与 SHA-256 清单校验。
本地未重新运行 macOS/Xcode 编译。logs/ 附已有的第 3、4、5 次云端构建日志及相关本地检查日志，export-validation.txt 是本次导出校验日志。未包含监测日志。
