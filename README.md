# Syncthing for HarmonyOS

> **[English](README_EN.md)** | 简体中文

**Syncthing for HarmonyOS** 是一个面向 HarmonyOS 的 Syncthing 客户端。它在应用进程内嵌原版 Go 语言 Syncthing 核心，把 Syncthing 的配对、状态、设备/文件夹管理、Web GUI、日志、最近更改与后台同步工作流带到鸿蒙手机、平板与 PC/2in1。

> **一句话简介**：一个内嵌原版 Go Syncthing 核心的端到端加密文件同步客户端，支持公共目录同步、后台连续同步与实时传输。

## 主要特性

- **内嵌原版 Syncthing 核心** —— 协议、发现、TLS 身份、BEP、索引、块交换、冲突处理与全部同步语义均由上游 Go 核心负责，ArkTS 只做 UI 与平台集成。
- **Harmony NAPI 桥接** —— 通过 `libsyncthing_napi.so` → `libsyncthing_core_bridge.so` 在<u>同一应用进程内</u>调用 Go 核心导出函数 `Start(homeDir, logFile, guiAddress, apiKey)`，核心监听 `127.0.0.1:8384`。
- **设备与文件夹管理** —— 添加/编辑/删除设备，二维码配对（ScanKit，syscap 守卫），动态地址、Introducer、自动接受、压缩、暂停、不可信、共享文件夹；文件夹类型、变更监听、忽略权限、拉取顺序、版本化、重扫、逐文件夹状态。
- **公共目录同步** —— 同步目录统一放在 `<容器根目录>/Syncthing/<folderId>`，容器根目录按设备能力自动解析（见下文「存储模型」），选择一次即可长期复用。
- **后台同步** —— 按设备类型申请连续作业，并按系统要求发布进度通知；运行条件（网络、电源、省电、计划、强制启停）可暂停/恢复核心。
- **诊断页** —— 状态页内的「诊断」可查看设备能力、目录授权状态与后台任务状态，便于自助排查。

## 平台要求

| 项 | 值 |
|---|---|
| `compatibleSdkVersion` / `targetSdkVersion` | `6.0.0(20)` |
| `AppScope/app.json5` `minAPIVersion` / `targetAPIVersion` | 20 |
| 应用版本 | 2.0.3 |
| CPU 架构 | arm64-v8a |

最低 API 20 取自代码实际调用的接口（`backgroundTaskManager.getAllContinuousTasks`、`deviceInfo.DeviceTypes` 等），不是人为压低或抬高。应用对可选能力（扫码、Download 直连、文件夹选择、后台连续任务）均做运行时能力判断，缺失时降级而非崩溃。

## 设备支持与平台差异

不同设备形态可用的系统能力不同，应用按能力降级，而不是直接不可用。

| 能力 | 手机 | 平板 / PC / 2in1 |
|---|---|---|
| 设备/文件夹管理、二维码、Web GUI、日志、最近更改 | ✅ | ✅ |
| 同步到公共目录（`Download/Syncthing/<id>` 等） | ✅ | ✅ |
| 容器根目录解析 | 文件夹选择器 + 持久化授权 | `Environment.getUserDownloadDir()` 直连（需 `READ_WRITE_DOWNLOAD_DIRECTORY` 用户授权） |
| 选择一次后长期复用 | ✅ 取决于系统是否允许持久化授权 | ✅ |
| 后台连续任务模式 | `dataTransfer`（按系统要求发布进度） | `taskKeeping` |

### 关于目录授权

公共目录通过系统文件夹选择器授权。应用会把该授权**持久化**（`fileShare.persistPermission`），此后每次启动调用 `activatePermission` 唤醒，用户无需重复选择。

能否持久化由设备系统能力决定：

- 需要系统能力 `SystemCapability.FileManagement.AppFileService.FolderAuthorization`。
- 该能力可用时，选择一次目录即可长期复用；`状态 → 诊断` 中的「系统认为授权持久」会显示 `true`。
- 若设备不提供该能力，授权仅在本次会话有效，重启后需要重新选择；应用会在主页面给出可点击的恢复入口。

### 关于后台连续任务

连续任务模式按设备类型选择：

- **PC / 2in1**：`taskKeeping`，无需额外 ACL 权限。
- **手机**：`dataTransfer`。SDK 规定非 PC/2in1 设备使用 `taskKeeping` 需要 ACL 权限 `ohos.permission.KEEP_BACKGROUND_RUNNING_SYSTEM`，因此手机改用 `dataTransfer`，并按系统要求发布 Live View 进度，避免被系统按「进度未更新」回收。

## 存储模型

所有同步文件夹统一位于一个容器下：

```text
<容器根目录>/Syncthing/<folderId>
```

容器根目录按以下顺序确定：

1. **Download 直连**：设备具备 `FolderObtain` 能力时，使用 `Environment.getUserDownloadDir()`，需 `READ_WRITE_DOWNLOAD_DIRECTORY` 用户授权。
2. **已保存的选夹授权**：此前选择过、且授权仍可读取的目录。
3. **重新选择**：以上都不可用时，弹出系统文件夹选择器。

容器本身是普通目录而非 Syncthing 文件夹，各同步文件夹是它的同级子目录。文件对用户可见、可被系统文件管理器访问。

选择目录时**选父目录**（例如「下载」），应用会自动使用其下的 `Syncthing` 子目录；直接选择 `Syncthing` 本身也可以，应用会自动识别，不会重复嵌套。

### 图库目录树

公共媒体接口（`photoAccessHelper`）以「相簿 / 资源」为模型，不暴露真实的嵌套目录树，因此**无法**把系统图库目录树作为同步根目录。

## 与桌面版 Syncthing 的关系

被内嵌的核心负责全部同步语义，因此配对、索引、块交换、冲突处理等行为与桌面端一致；ArkTS 侧只负责界面与平台集成，不包含协议实现。

## 构建

普通 HAP 构建**不需要**补丁 Go 工具链——所需 native 产物已随仓库提交：

- `entry/src/main/libs/arm64-v8a/libsyncthingnative.a`（Go 核心静态库，构建时链入 `libsyncthing_core_bridge.so`）
- `entry/src/main/libs/arm64-v8a/libsyncthingnative.h`

### 命令行

前置：DevEco Studio 或鸿蒙命令行工具、Node.js、Hvigor，以及匹配的 HarmonyOS SDK。

```bash
devecocli build --product default --build-mode debug
```

产物：`entry/build/default/outputs/default/entry-default-unsigned.hap`。

### DevEco Studio

1. 打开本工程。
2. 在 `Signing Configs` 中配置签名材料（仓库内的 `build-profile.json5` 出于安全考虑不含任何签名信息）。
3. 构建并运行。

未配置签名时产出未签名 HAP，可用于功能验证；安装到真机需要签名。

### 重新构建内嵌核心

仅在需要调整核心或 NAPI 桥接时进行，参考 `build_syncthing_harmonyos.py`。

## 验证

- ArkTS/HAP 构建通过，未签名 HAP 可安装到设备。
- 内嵌核心启动并暴露 `127.0.0.1:8384`，REST 返回本地设备 ID。
- 与桌面 Syncthing 互加设备后可建立连接并同步。
- 目录授权选择一次后在重启后仍可用；`状态 → 诊断` 可确认。
- 后台连续任务按设备类型申请成功，运行条件可暂停/恢复核心。

## 权限

| 权限 | 用途 |
|---|---|
| `ohos.permission.INTERNET` | 点对点同步 |
| `ohos.permission.GET_NETWORK_INFO` | 运行条件中的网络状态判断 |
| `ohos.permission.KEEP_BACKGROUND_RUNNING` | 后台连续任务 |
| `ohos.permission.CAMERA` | 扫描二维码配对 |
| `ohos.permission.READ_WRITE_DOWNLOAD_DIRECTORY` | 下载目录直连（按设备能力） |
| `ohos.permission.READ_WRITE_DOCUMENTS_DIRECTORY` | 文档目录直连（按设备能力） |
| `ohos.permission.FILE_ACCESS_PERSIST` | 持久化文件夹授权 |

## 仓库内容

- `entry/src/main/ets/`：ArkTS UI、服务、REST 客户端与 native 封装。
- `entry/src/main/cpp/`：Harmony NAPI 桥接源码。
- `entry/src/main/libs/`：受控提交的预编译 Go 核心静态库。
- `build_syncthing_harmonyos.py`：把 Syncthing Go 核心交叉编译为鸿蒙静态库的脚本。
- `ARCHITECTURE.md` / `MODULE_DESIGN.md` / `CHANGELOG.md`：架构、模块设计与变更记录。

## 许可证

本项目采用 **Mozilla Public License 2.0（MPL-2.0）**，全文见 [LICENSE](LICENSE)，来源与版权归属见 [NOTICE](NOTICE.md)。

项目包含多个来源，各自适用的条款如下：

| 组成 | 来源 | 许可 |
|---|---|---|
| 内嵌 Go Syncthing 核心 | `github.com/syncthing/syncthing` | MPL-2.0 |
| 本仓库原创代码（ArkTS UI、NAPI 桥接、后台同步、i18n、诊断等） | Copyright (c) 2026 forwardz666 and contributors | MPL-2.0 |
| 部分迁移自先行项目的文件（`ARCHITECTURE.md`、`MODULE_DESIGN.md`、CMake/NAPI 脚手架等） | `github.com/xinjinshao/SyncthingHarmonyOSNext` | **该项目未声明许可证**，版权归其作者，不在本仓库 MPL-2.0 授权范围内；如需在他处使用，请向其作者确认 |
| UI 工作流与中文术语参考 | `github.com/syncthing/syncthing-android` | MPL-2.0 |

> 「Syncthing」是 Syncthing 贡献者的商标。本项目为独立移植，与 Syncthing 官方项目无隶属或背书关系。

再分发本仓库时，请保留 [LICENSE](LICENSE)、[NOTICE](NOTICE.md) 及各来源的版权声明。
