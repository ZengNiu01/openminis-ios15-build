# 1.15.7需求交付核对

执行方式：主线程串行；不再启动或恢复并发代理。新增需求不会覆盖前项。

| 用户要求 | 当前源码状态 | 证据/入口 |
|---|---|---|
| 异常7次等待5/5/10/5/10/20/10秒 | 已实现，共用连续失败预算，四内核入口补覆盖 | ChatPauseRecoveryPolicy、round8重试测试 |
| 压缩条随字符动、共N条摘要 | 已实现，字符驱动活动条非虚构百分比 | Banners、round8进度测试 |
| 横幅圆角透明玻璃 | 已实现，26原生/15-25材质/减少透明度降级 | MinisProgressGlass |
| 底部计数背景随数字宽度 | 已实现，保留前版无≈、13pt与下移位置 | MessagesArea |
| 主设置页迁移四入口 | 已实现，开发中心重复入口移除 | SettingsSheet、DevelopmentHomeView |
| 去旧项目设置页入口，直接项目重命名 | 已实现，原位置调用ProjectRenameRequest并核对当前项目 | ChatToolbarHost、DevelopmentNavigation |
| 去50/70、100→200 | 已实现，旧30/50/70→90，100→200迁移 | ToolCountAutomationMode |
| 各模式按工具栏总数到阈值触发 | 已实现，共享toolPreviewBlocks；工具批次完成后检查 | ToolCountCompaction、MessagesArea |
| 模式描述完整显示 | 已实现，可滚动列表及多行说明，避开系统菜单两行截断 | ToolAutomationModeSheet |
| 主页新建/项目图标移邻边同大小 | 已实现，共用56pt圆形，4pt间隙，跟随左右布局 | DevelopmentFloatingActions、FAB |
| 双牛M软件源及安装后App图标 | 已生成浅/深/tinted/备用图标，两个软件包入口声明和待发布源资源已接线；远端未发布 | assets/branding、AppIcon、AlternateIcons |
| 完整源码及增量补丁 | 全部修改完成后统一重建清单及打包校验 | 发布目录1.15.7 |

## 仅记录排后的需求（尚未实施）

1. 通用确认弹窗（排在当前任务之后）排版美化、各按钮独立圆角玻璃模糊微透。
2. 工具链与SDK页移除“新项目工具链·安装与默认入口”和“环境任务”两段展示，保留下方真实功能和任务数据。

3. 任务需要确认或会话完成时的系统通知排查修复。
4. 隐私权限页面名称、说明及Bypass／Ask Once／Not Allowed等选项中文化。

## 验证边界

源码及便携回归与Apple类型编译、Xcode链接、设备验证分别记录。本轮没有新Apple/Xcode/云CI/设备执行；图标/布局实际效果和自动恢复需新构建实测。历史包、其他项目及远端软件源未自行改动。
