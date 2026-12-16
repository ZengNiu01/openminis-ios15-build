# iOS15 兼容适配工作状态

状态：源码适配进行中；尚无新 Xcode 编译或 iOS15 安装运行证据。按用户要求，累计补丁暂不交付。

## 已落盘

- 云构建15/16目标，主应用/3扩展/6服务部署目标及本地Apelin平台声明；实际Mach-O、bundle声明与dyld闭包最低系统审计。
- 显式命名的导航路径/栈/双栏适配，iOS16+原生NavigationStack及iOS15 NavigationView返回栈，设置与会话深链；现代工具栏位置兼容。
- 标签值行与自定义标签行、系统activity分享、PHPicker多图和视频原始文件导入。
- 弹层detents与grabber、导航栏颜色/材质、滚动背景、自动纠错、滚动指示器、键盘收起、多行输入与行数布局。
- 聊天列表5处UIHostingConfiguration接入iOS15真实UIHostingController承载，父控制器归属和尺寸测量。
- AppIntents类型版本隔离、ActivityKit已有版本保护核对、iOS15桌面启动小组件。
- 天气网络回退已按用户13:37指示保留：iOS15用Open-Meteo，iOS16+保留WeatherKit；缺少分钟数据和预警明确标注，来源透传。
- 原生rclone设备/模拟器编译参数接受所选最低系统；ApelinToolchain独立平台配置在隔离副本中降至15。
- 主应用与原生Agent的Duration睡眠回移CompatibilityDelay，使用iOS15 Task.sleep(nanoseconds:)且保留取消。

## 已执行

22组便携整合检查、229项测试通过（含18项适配源码/契约检查）；另有真实二进制最低版本拒绝夹具。无Apple SDK语义编译。

扩大语法扫描128个文件出现4个解析节点，已在原始恢复TAR中复现：ToolLiveSheet的prefix+、WebPreviewSheet两处missing !、SessionList的#endif；证据parser-baseline-comparison.json。不把已知解析限制当编译通过。

API扫描当前30文件56候选，包含兼容层#available内代码和已标注的系统类型，数字不能当未修复错误总数，也不证明无遗漏。已扩大扫描到UIHostingConfiguration、LocalizedStringResource、Transferable、Duration及文本修饰符。

## 尚待闭合

1. 兼容层和所有受影响文件的真实Xcode语义编译。当前环境没有swiftc/xcodebuild，源码与tree-sitter不足以验证泛型、SwiftUI布局和actor/协议契约。
2. iOS15实机验证导航push/pop/深链/项目切换/首屏、长文本焦点与键盘、单元格自适应/流式输出/复用、系统照片和分享、后台任务、小组件。
3. 所有实际resolver依赖及二进制slice最低版本确认、真实原生库15目标重建；静态platform声明和Mach-O夹具不能证明真实产物通过。
4. 并行检查旧源码source catalog过期与新修改清单，待适配收尾后重生累计包清单，旧def43完整ZIP和此前35KB底座补丁不含当前全部适配。

没有新DEB，没有完成iOS15安装运行验收，不应将当前工程称为适配完成。保留全部功能目标；系统不存在的Live Activity/AppIntent只在支持系统显示，旧系统保留聊天/项目及桌面入口。
