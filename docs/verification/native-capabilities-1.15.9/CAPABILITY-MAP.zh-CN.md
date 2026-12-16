# Apelin工具与Minis能力对照

核对上游77个真实工具名；native_bridge为直接原生wire/host接口，其他为Minis已有等价工具或调用者所有原生agent流程。接口可发现不代表设备已安装工具或运行通过。

| Apelin工具 | Minis调用入口 | 类别 |
|---|---|---|
| file_write | projectFileWrite / file_write | minis_equivalent_or_scoped_agent |
| file_edit | projectFileRead → projectFileWrite(expectedSHA256) / file_edit | minis_equivalent_or_scoped_agent |
| file_create | projectFileWrite(createOnly:true) | minis_equivalent_or_scoped_agent |
| file_read | projectFileRead / file_read | minis_equivalent_or_scoped_agent |
| file_list | projectFileList | minis_equivalent_or_scoped_agent |
| file_grep | projectFileRead + bounded text search; native agent for recursive native-root search | minis_equivalent_or_scoped_agent |
| file_find | projectFileList; native agent for native-root search | minis_equivalent_or_scoped_agent |
| file_show | projectFileRead; attachment export only for actual files | minis_equivalent_or_scoped_agent |
| shell_run | shell_execute for Alpine; apelinAgentOpen/Attach/Decide for native device scripts | minis_equivalent_or_scoped_agent |
| apelin_sdk_analyze_framework | sdkAnalyzeFramework | native_bridge |
| apelin_sdk_read_header | sdkReadHeader | native_bridge |
| apelin_project_build | projectCheck → buildStart → buildAttach | native_bridge |
| apelin_package_install | installPackage → buildAttach | native_bridge |
| apelin_package_remove | removePackage → buildAttach | native_bridge |
| apelin_package_list | installationList | native_bridge |
| apelin_package_publish | distributionPublish → environmentAttach | native_bridge |
| apelin_package_release | distributionRelease → environmentAttach | native_bridge |
| apelin_device_respring | respring | native_bridge |
| apelin_package_confirm_loaded | confirmLoaded → confirmLoadedAttach | native_bridge |
| apelin_log_read | logStream | native_bridge |
| apelin_crash_list | crashList | native_bridge |
| apelin_crash_read | crashOpen | native_bridge |
| apelin_crash_symbolicate | crashSymbolicate | native_bridge |
| apelin_screen_capture | captureScreen | native_bridge |
| apelin_screen_read_tree | readUITree | native_bridge |
| apelin_screen_interact | uiAction | native_bridge |
| apelin_memory_list | memory_get / memory directory read | minis_equivalent_or_scoped_agent |
| apelin_memory_save | memory_write | minis_equivalent_or_scoped_agent |
| apelin_memory_delete | file_edit/file_write on issuing session memory (explicit request) | minis_equivalent_or_scoped_agent |
| apelin_skill_list | skill_list(query: topic), enabled per issuing session | minis_equivalent_or_scoped_agent |
| apelin_skill_read | skill_read(name: id, file: relative, offset: next_offset) | minis_equivalent_or_scoped_agent |
| apelin_skill_save | Minis skill files via file_write; preserve user scope | minis_equivalent_or_scoped_agent |
| apelin_skill_remove | remove real skill only on explicit user request | minis_equivalent_or_scoped_agent |
| apelin_notification_send | Minis system notification/SessionAttention events; no direct arbitrary native notice API | minis_equivalent_or_scoped_agent |
| apelin_web_fetch | browser_use / shell HTTPS request | minis_equivalent_or_scoped_agent |
| apelin_feedback_send | feedbackSend | native_bridge |
| apelin_feedback_read | feedbackRead | native_bridge |
| apelin_feedback_edit | feedbackEdit | native_bridge |
| apelin_project_check_distribution | projectCheck (purpose: distribution) | native_bridge |
| apelin_template_list | extensionList | native_bridge |
| apelin_project_list | projectList | native_bridge |
| apelin_project_create | projectCreate | native_bridge |
| apelin_project_rename | projectRename | native_bridge |
| apelin_project_delete | projectDelete | native_bridge |
| git_status | gitStatus | native_bridge |
| git_diff | gitDiff | native_bridge |
| git_stage | gitStage | native_bridge |
| git_unstage | gitUnstage | native_bridge |
| git_commit | gitCommit | native_bridge |
| git_init | gitInit | native_bridge |
| git_fetch | gitFetch → environmentAttach | native_bridge |
| git_pull | gitPull → environmentAttach | native_bridge |
| git_push | gitPush → environmentAttach | native_bridge |
| git_clone | gitCloneInto / gitClone → environmentAttach | native_bridge |
| git_squash | gitSquash (preview first) | native_bridge |
| git_remote_list | gitRemoteList | native_bridge |
| git_remote_set | gitRemoteSet | native_bridge |
| git_remote_remove | gitRemoteRemove | native_bridge |
| git_reset_to_remote | gitResetPreview → gitResetToRemote | native_bridge |
| apelin_git_read_settings | gitSettings | native_bridge |
| apelin_git_set_author | gitAuthorSet | native_bridge |
| apelin_git_save_credential | gitCredentialSet | native_bridge |
| apelin_git_remove_credential | gitCredentialRemove | native_bridge |
| apelin_git_create_repository | gitRepositoryCreate | native_bridge |
| apelin_git_create_issue | gitIssueCreate | native_bridge |
| apelin_conversation_create | minis-sessions-cli send | minis_equivalent_or_scoped_agent |
| apelin_conversation_send | minis-sessions-cli send --session | minis_equivalent_or_scoped_agent |
| apelin_conversation_list | minis-sessions-cli list/search | minis_equivalent_or_scoped_agent |
| apelin_conversation_read | minis-sessions-cli messages | minis_equivalent_or_scoped_agent |
| apelin_conversation_stop | Minis task stop / caller-owned native agentAbort; no arbitrary foreign session stop via typed bridge | minis_equivalent_or_scoped_agent |
| apelin_conversation_compact | current Minis compaction; native agentCompact only for caller-owned native agent | minis_equivalent_or_scoped_agent |
| apelin_toolchain_list | toolchainStatus / toolchainCatalog | native_bridge |
| apelin_sdk_list | sdkList(includeSources:true,readSources:true) | native_bridge |
| apelin_toolchain_setup | environmentPrepare / toolchainSetup → environmentAttach | native_bridge |
| apelin_sdk_import | environmentPrepare / sdkImport → environmentAttach | native_bridge |
| apelin_toolchain_self_test | toolchainSelfTest → environmentAttach | native_bridge |
| apelin_project_set_environment | projectSetEnvironment | native_bridge |

重点补齐environmentPrepare自动环境准备及projectSetEnvironment当前项目环境绑定。Theos、任意第三方工具、关闭证书验证不在原生自动安装承诺内。原生agent仍需自己的provider凭据；不复制Minis凭据、不开放任意agentRunCode/root。
