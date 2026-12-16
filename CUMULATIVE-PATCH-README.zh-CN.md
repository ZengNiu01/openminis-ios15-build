# 从自动压缩按钮开始的累计源码补丁

基线：Minis-Apelin-Integration-20261208-source-checkpoint.zip
基线 SHA256：f472ff544291d2a4f5e4ad811a0166b75ca989717647920fbc5735409703b833

解压到工程根目录（能看到 .github、src、scripts、tools、DevKit、deps 的层级），同路径覆盖；不是放进 src 子目录。不需要先叠加此前90次补丁、自动续接补丁或35KB的iOS15底座，本包已累计包含。也可覆盖到未另行修改的 def43 自动续接完整源码上。若你在云端另改了同名文件，先备份并对比，避免覆盖你自己的修补。

内容：标题自动/手动按钮；30/50/70/90/100/300压缩菜单；300/500重复新会话续接及模式继承；Xcode真实源码成员；目前全部iOS15兼容层、输入/照片/分享/导航/消息单元格/框架隔离/天气回退、原生延时和最低系统审计；相关测试和文档。没有重新夹带整套第三方依赖。无删除文件。

GitHub Actions → Minis DevKit Cloud Build → Run workflow：测试 iOS15 时必须选择 minimum_ios=15.0（默认仍为16.0）；bootstrap按设备选择，RootHide选择roothide。推送本包中的 .github/workflows/cloud-build.yml 和全部修改，workflow checkout本次仓库源码，不下载旧release源码。应用包ID仍是com.zengniu.minis.app。

状态：22组便携源码/schema/fixture检查229项通过。没有新Xcode语义编译、新CI或iOS15实机安装证据；并非只差形式上点击编译，云端可能继续暴露类型/API/依赖最低版本问题。IOS15-STATUS.zh-CN.md和TOOL-AUTOMATION.zh-CN.md说明边界。不要只改产物最低版本绕过打包审计。

CLOUD-SOURCE-MANIFEST.json已按当前完整树重新生成，以便scripts/cloud-upload.py校验；PATCH-MANIFEST.json列出累计变更及覆盖前/后的SHA。历史SOURCE-MANIFEST.json保留来源证据。
