# Minis × Apelin：GitHub Actions 云端编译

手机原机编译路线已暂停。本工程保留 Minis 主体、三个扩展、六个独立引擎服务与原有开发功能，改用 GitHub 托管 macOS + Xcode 构建。你不需要自己拥有 Mac，也无需在聊天中提供 GitHub 密码、令牌或 Apple 证书。

## 上传后如何运行

1. 新建一个 GitHub 仓库，建议私有。将本 ZIP **解压后的工程内容**推送到仓库根目录；根目录必须直接看见 `.github`、`scripts`、`src`、`DevKit`、`deps`。不要把整份 ZIP 当作单个附件上传，也不要多套一层 `mdv`。
2. 推送时保留 UNIX 符号链接和隐藏 `.github` 文件夹。Windows 已提供 `scripts/cloud-upload.py`：即使 ZIP 解压器把链接写成目标文本，它也会对照发行清单验证全部字节，再将 Git 索引恢复为真正的链接模式。仅用于全新空仓库，不覆盖已有 Git 历史。先安装 Git 与 Python3，在解压工程根目录执行下方命令；GitHub 登录由 Git 自己处理，不把密码或令牌写进命令。
3. 打开仓库 **Actions → Minis DevKit Cloud Build → Run workflow**。
4. `bootstrap` 选 `roothide`（默认，适合你的当前需求），也可选 `rootless` 或 `both`。`package_version` 默认即可。`xcode_version` 使用 `latest-stable`，或填写 macOS 执行器实际安装的版本。
5. 等待工作流完成。首次构建会下载源码和 SwiftPM 包、编译 FFmpeg/iSH/rclone 等，时间与 GitHub 排队、网络和缓存有关，不承诺固定时长。
6. 成功后从该次运行底部的 **Artifacts** 下载 `Minis-DevKit-…`。失败则下载 `Minis-Cloud-Logs-…` 原样回传，保留完整日志而非只贴末行。

云端机器须有足够新的正式 Xcode/Swift 来构建完整 Agent 依赖。工作流显式使用 `macos-26`，不是上游私有的 `xcode-27` runner 标签。如果当前账号或 GitHub 服务不支持该 runner，工作流会排队/报错；不能把自定义机器标签当公共服务。Xcode 选择器仅选择已安装的 Xcode，不会伪造 SDK。源码准备阶段会校验工具链要求并记录实际版本。

## Windows 上传命令

在解压目录打开终端，把下面地址替换为你自己的空仓库：

```sh
python scripts/cloud-upload.py --remote https://github.com/你的用户名/你的仓库.git
```

检查暂存文件后，设置你自己的 Git 提交身份并上传：

```sh
git config user.name "你的GitHub名称"
git config user.email "你的GitHub提交邮箱"
git commit -m "Import Minis DevKit cloud build"
git push -u origin main
```

如果电脑命令为 `python3`，把第一条的 `python` 替换为 `python3`。首次 push 可能打开浏览器要求 GitHub 登录。若仓库不是空的，辅助程序会停止，避免覆盖你的历史。不要把账户密码、令牌或模型密钥写入源码。

## 流水线执行内容

- 对提交源码建立独立工作副本，生成缺失的公开云端配置，不写入任何模型服务密钥。
- 生成只包含六个引擎服务的共享 Scheme，不构建原 Apelin IDE 界面来替代 Minis。
- 构建 LAME、FFmpeg、iSH/AOT、rclone，核验已有真实 rootfs 资源。
- 用 Xcode 正式处理 SwiftPM、Assets.xcassets、启动屏、字符串资源，编译 Minis 和三个扩展。
- 单独编译 daemon 与五个 worker；保留真实 resolver 锁文件、构建日志和 xcresult。
- 校验 bundle 身份、Mach-O、运行库路径和权限，使用 ldid 签名后回读，生成所选 bootstrap 的 DEB。

流水线不会连接手机、安装包、注册服务、执行设备端程序、重启、自动建立 Release 或自动公开源码。GitHub Actions 使用额度与执行器限制由你的账号决定，运行前可在 GitHub Billing 查看；此交付不调用收费部署服务。

## 环境与产品边界

云端构建能绕开手机缺 SwiftPM/actool/ibtool 的工具问题；不自动证明 iOS16.1.1/RootHide 上运行成功。包内保留目标系统可用性检查和独立服务身份，但 AMFI、RootHide 后处理、XPC/Irisin、App Group、Keychain、登录/网络/音频、分享与文件提供器仍需要真实手机验收。

`latest-stable` 的 Xcode 工具链会随 GitHub 镜像变化。成功构建会保存实际工具版本及 resolver 输出；需要复现时使用该次记录选择相同已安装版本。源码内的候选锁不被称作云端 resolver 已验证锁。

上游 Minis 为 GPLv3，Apelin 和各依赖许可证随源码保留；若你分发云端生成的二进制，需要同时保留相应源码及许可证要求。原生第三方包与 SwiftPM 官方资产的下载来源、摘要/版本会留在构建证据中；不把下载的库冒认本轮自行编译。

## 本地可检查内容

```sh
python3 scripts/cloud-validate.py
python3 -m unittest discover -s tools/cloud-prepare-tests -v
python3 -m unittest discover -s tools/cloud-package-tests -v
```

实际 macOS 构建入口：

```sh
bash scripts/cloud-build.sh
```

没有 Apple 开发者证书也能生成越狱环境用的本地签名包；这不是 App Store、TestFlight 或普通未越狱设备的分发签名。
