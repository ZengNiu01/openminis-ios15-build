# rclone / Tailscale 的设备端构建

`deps/apelin-rclone.py` 移植了原 `build_rclone_ios.sh` 的 device 分支：同一个 Go c-archive 同时包含 rclone 与 Tailscale，禁止链接两套 Go runtime。源码与 `go.mod` / `go.sum` 保留固定依赖。

```sh
python3 deps/apelin-rclone.py --plan
python3 deps/apelin-rclone.py --build --work /absolute/fresh/rclone-work
```

要求原生 iOS arm64 Python、可在设备启动的 Go **1.25.5+**、Apelin 的原生 clang、真实 `SDKROOT`。Apelin 提供 C/Swift 工具链不表示已经有可用的 Go；缺少 Go 或未适配的 Go runtime 是真实阻断。脚本不会下载 Go/SDK。

默认离线：`GOPROXY=off`、`GOTOOLCHAIN=local`，需要已填充的 Go module cache；`--allow-network` 才允许 Go 下载固定 go.sum 依赖。默认保留 `ts_omit_logtail,ts_omit_portmapper`；`ts_omit_acme` 被拒绝，因为 tsnet 不能按该配置编译。

`--build` 真实调用 `go build -mod=readonly -buildmode=c-archive`，检查生成的静态库为 iOS arm64 Mach-O 对象和实际桥接头，再创建只含 device slice 的 `deps/frameworks/Rclone.xcframework`。创建 XCFramework 的 plist/目录不需要 Xcode。没有 simulator slice（本移植只面向设备），不签名、不安装。

仅计划/错误路径测试已完成，完整 Go/iOS 编译没有在本环境执行。当前依赖生产步骤不自动生成 `minis-compile.py` 所要求的整个应用缓存清单；仍需将实际产物与源码/配方/SDK/工具链哈希按 `DEVICE-DRIVER.md` 纳入已审核清单。
