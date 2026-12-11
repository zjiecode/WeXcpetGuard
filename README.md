# 唯许电脑守护 · WeXcpet Guard

<img src="assets/WeXcpetGuard-icon.png" width="100" height="100" alt="唯许电脑守护图标">

现在长时间使用MacBook 7x24小时跑agent，但是部分进程在电脑空闲时候不老实，多次遇到一些程序在我不知情的情况下，把电脑负载打满，发现的时候，我的MacBook已经可以煎鸡蛋了。

唯许电脑守护是一个原生 macOS 菜单栏应用。它在后台记录 CPU 温度、系统热状态和 CPU 负载，发现持续高负载或严重发热时，通过 WxPusher 发出提醒。可以从异常历史回看相关进程和恢复时间，及时发现抓住这种异常进程，避免让电脑在你不知情的情况下偷偷被利用。

## 功能

- **菜单栏读数** · 显示盾牌图标和当前 CPU 温度。图标随 macOS 菜单栏明暗调整，关闭窗口后应用继续采样。
- **温度曲线** · 约每分钟采样一次，支持查看最近 1 小时、24 小时和 7 天。睡眠期间暂停采样，唤醒后恢复。睡眠、采样中断和读数缺失在图表上留白。
- **CPU 归因** · 监测整机负载，也能发现长期占用单个核心的进程。异常详情记录相关进程名、PID、占用峰值和推测原因，并提供「打开活动监视器」入口。
- **异常历史** · 记录开始和恢复时间、温度峰值、最高热状态、整机 CPU 峰值和推送结果。
- **WxPusher 提醒** · 支持填入极简推送令牌 SPT、发送测试消息，以及为持续中的异常重试离线推送。
- **登录时启动** · 可在设置中开启，登录后自动开始后台监测。

## 界面截图

### 菜单栏

<img src="assets/screenshots/menu-bar.png" width="660" alt="macOS 菜单栏显示盾牌图标和 36°C 的 CPU 温度">

### 温度概览

<img src="assets/screenshots/overview.png" width="720" alt="唯许电脑守护概览页，显示 CPU 温度、系统热状态和温度曲线">

### 异常历史

展开 CPU 压测记录，可以看到测试进程、PID、峰值占用、恢复时间和推送结果。

<img src="assets/screenshots/history.png" width="720" alt="异常历史中展开的 CPU 压测记录，标出 ThermalCPUCheck 和 WxPusher 受理状态">

### WxPusher 实收告警

早期版本在 CPU 压测时发送的实际告警。

<img src="assets/screenshots/wxpusher-alert.png" width="760" alt="WxPusher 客户端收到 CPU 持续高负载告警，正文包含温度、CPU 占用和进程信息">

## 安装与使用

应用面向 macOS 13 及以上。安装包面向 Apple Silicon，已在 M4 Pro 和 macOS 15.7.4 上验证。CPU 温度取可读的已识别 CPU 测点中的最高值，具体测点随机器和读数而变。遇到不可用的测点时，温度显示「—」，系统热状态和 CPU 负载仍可监测。

1. 双击 DMG，将 `WeXcpetGuard.app` 拖到「应用程序」，再从「应用程序」打开。未取得 DMG 时，可按下文从源码构建。
2. 点击菜单栏的盾牌图标和温度读数，打开概览、异常历史或设置。
3. 按 WxPusher 文档获取自己的 SPT，在应用的「设置」中填入后，点击「发送测试消息」验证手机收件。未配置 SPT 时，应用仍会在本地采样并记录异常。 [WxPusher 极简推送文档](https://wxpusher.zjiecode.com/docs/spt.html)

## 告警规则

| 异常 | 默认触发条件 |
| --- | --- |
| 持续发热 | macOS 系统热状态达到「严重」并持续 3 分钟 |
| 危急热状态 | 系统进入「危急」时立即尝试发送 |
| 整机 CPU 高负载 | 整机 CPU 使用率至少 85%，持续 10 分钟 |
| 单进程 CPU 高负载 | 同一进程至少占用一个逻辑核心的 90%，持续 10 分钟 |

整机 CPU 使用率按全部逻辑核心的 CPU 时间统计。单进程的 100% 代表占满一个逻辑核心，多线程进程可以超过 100%。重合的异常合并为同一个事件，升级到危急时会再尝试发送一次。指标恢复后，应用记录结束时间。历史里的「WxPusher 已受理」表示服务接收了发送任务，实际到达情况以接收端为准。

## 数据与隐私

- 采样和异常存放在 `~/Library/Application Support/ThermalWatch/history.sqlite3`，应用会清理 30 天以前的采样和已结束事件。
- SPT 明文保存在同目录的 `push.json`，文件权限为 `0600`。请将自己的 SPT 留在本机，分享即可能使他人向该收件端发消息。 [WxPusher 极简推送文档](https://wxpusher.zjiecode.com/docs/spt.html)
- 发送告警时，应用通过 HTTPS 将 SPT 和这条消息提交给 WxPusher。正文可包含设备名称、事件时间、热状态、温度、CPU 使用率，以及当时识别出的相关进程名和 PID。完整采样和异常历史保存在本机。

## 从源码构建

在项目根目录运行以下命令。需要完整的 Xcode 工具链，Swift Package 无第三方依赖。

```sh
swift test
./scripts/build-app.sh
open dist/WeXcpetGuard.app
```

构建好应用后，可以生成 DMG。

```sh
./scripts/build-dmg.sh
```

构建脚本把应用和 DMG 输出到 `dist/`，并生成应用、DMG 和挂载卷的图标。仓库附带的脚本使用临时签名，适合本机试用。面向其他用户分发时，按 Apple 的流程使用 Developer ID 签名和公证。 [Apple macOS 分发文档](https://developer.apple.com/documentation/xcode/packaging-mac-software-for-distribution)

## 项目结构

| 路径 | 用途 |
| --- | --- |
| [Sources/WeXcpetGuard](Sources/WeXcpetGuard) | 菜单栏、SwiftUI 界面和后台监控 |
| [Sources/ThermalCore](Sources/ThermalCore) | 采样、异常判断、SQLite 历史和 WxPusher 客户端 |
| [Sources/MacSensors](Sources/MacSensors) | CPU 计数与可用温度测点读取 |
| [Tests/ThermalCoreTests](Tests/ThermalCoreTests) | 告警、采样、存储和推送测试 |
| [scripts](scripts) | 应用构建、本地化资源和 DMG 打包 |

## 许可

项目源代码按 [唯许电脑守护源代码许可协议 1.0](LICENSE) 公开。协议允许个人或商业使用、修改、分发和销售，要求保留版权及许可声明，并附带两项条件。

1. 软件继续使用统一名称「唯许电脑守护」及其英文名称「WeXcpet Guard」。
2. 软件保留既有的 WxPusher 推送能力，并以 WxPusher 为唯一推送方式和渠道。

上述两项条件约束了派生版本的修改，因此项目采用自定义的源代码公开许可（source-available）。OSI 开源定义要求许可证允许派生作品及其分发。 [OSI 开源定义](https://opensource.org/osd#3-derived-works)
