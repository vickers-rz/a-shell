# a-Shell SSH、终端转录与 iPhone 部署记录

本文记录 2026-08-18 至 2026-08-19 在 iPhone 14（iOS 17.7.2）上构建、签名、安装和验证自定义完整版 a-Shell 的过程，以及实验性 SSH 服务、终端转录功能和 WebDriverAgent（WDA）方案的取舍。

这不是上游 a-Shell 的通用官方文档。文中的 SSH 服务仍是本分支的实验性功能，认证密钥和签名设置也需要按实际开发机器调整。

第一次从空白 Mac 开始搭建，请先阅读[从零构建并安装完整版 a-Shell SSH](./从零构建并安装完整版a-Shell-SSH.zh-CN.md)。本文侧重运行说明、实现原理、历史过程和排障结论。

## 最终状态

- iPhone 上安装的是完整版 a-Shell，而不是 `a-Shell-mini`。
- 应用使用 Personal Team 开发签名，可通过 Xcode/CoreDevice 无线安装和启动。
- a-Shell 在 TCP 2222 端口提供仅公钥认证的 SSH exec 服务。
- Mac 通过 SSH 执行的命令和输出会同时显示在当前 iPhone a-Shell 终端。
- iPhone 终端中手动执行的命令和输出会进入内存转录，可由 Mac 读取。
- 实测 `ifconfig`、约 30 秒持续输出、`echo` 和 Python 均能通过 SSH 执行。
- 完整版实测 Python 版本为 `Python 3.9.10+`。
- SSH 目前一次连接只可靠执行一条 a-Shell 命令，不要把多条命令用 `;`、`&&` 等 shell 运算符拼在同一个 exec 请求中。

## 快速使用

### 前置条件

1. Mac 与 iPhone 已在 Xcode 中配对。
2. iPhone 已开启“开发者模式”。
3. iPhone 已允许该 a-Shell 的“本地网络”权限。
4. Mac 与 iPhone 位于可互访的网络中。
5. a-Shell 处于前台。iOS 将后台应用挂起后，SSH 监听通常不能继续工作。
6. Mac 的 Ed25519 公钥与 `a-Shell/AShellSSHServer.swift` 中允许的公钥一致。

### 连接和执行命令

默认配置：

- 用户名：`ashell`
- 端口：`2222`
- Bonjour 服务：`_ssh._tcp`
- Bonjour 名称：`a-Shell`
- 认证方式：Ed25519 公钥

使用 Bonjour 主机名：

```sh
ssh -p 2222 ashell@My-iPhone.local 'pwd'
ssh -p 2222 ashell@My-iPhone.local 'ifconfig'
ssh -p 2222 ashell@My-iPhone.local 'python3 -V'
```

手机名包含空格或 Bonjour 解析不稳定时，可在 iPhone 的网络设置中查看 IP，直接连接：

```sh
ssh -p 2222 ashell@192.168.1.123 'pwd'
```

自动化脚本建议加上非交互和超时选项：

```sh
ssh \
  -o BatchMode=yes \
  -o ConnectTimeout=8 \
  -p 2222 \
  ashell@My-iPhone.local \
  'echo SSH_OK'
```

首次连接遇到主机指纹确认时，可人工核对并接受。不要在长期使用的脚本中无条件关闭主机密钥检查。

### 从 Mac 读取终端转录

```sh
ssh -p 2222 ashell@My-iPhone.local ashell-transcript
```

示例输出：

```text
[local] $ ls

[local] $ pwd
~/Documents

[ssh] $ echo FULL_SSH_OK
FULL_SSH_OK

[ssh] $ python3 -V
Python 3.9.10+
```

标签含义：

- `[local]`：用户在 iPhone a-Shell 界面手动执行的命令。
- `[ssh]`：Mac 通过 SSH 发来的命令。

转录上限为 1 MiB，超过后只保留末尾内容。转录只存在于应用进程内存，不写入磁盘；a-Shell 被系统终止、崩溃或重新启动后记录会清空。这是有意的安全选择，因为终端输出可能含令牌、路径或其他敏感信息。

### SSH 输出在两端的表现

SSH 客户端仍是命令结果的权威输出端；同一批 stdout/stderr 字节也会转发到当前活动的 iPhone 终端。手机界面会先显示：

```text
[ssh] $ command
```

然后显示命令输出。若终端 WebView 暂时不可见，a-Shell 原有的缓冲机制会暂存输出。

## 当前 SSH 功能边界

当前实现面向 `ssh host 'command'` 形式的非交互 exec 请求，尚不是完整的交互式 SSH shell。

已支持：

- 公钥认证。
- 单条非交互命令。
- stdout、stderr 和退出状态。
- 命令串行执行，避免多个 ios_system 会话互相踩流。
- 输出同步到 Mac 和 iPhone 当前终端。
- 内存转录读取。

尚未支持：

- PTY 或交互式 shell。
- 交互式 stdin。
- SFTP。传统 SCP 已支持，但新版 OpenSSH 客户端需要显式添加 `-O`。
- TCP 转发。
- `authorized_keys` 文件或 UI 配置密钥。
- 多用户。
- 后台长期运行。

### 传统 SCP 文件传输

服务端会把 SSH session channel 的二进制输入桥接到 `ios_system` stdin，并以真实 EOF 结束输入，因此可复用完整版 a-Shell 内置 OpenSSH `scp` 的服务端模式。新版 OpenSSH 的 `scp` 默认使用 SFTP，而本服务尚未实现 SFTP subsystem，所以当前必须使用 `-O`：

```sh
scp -O -P 2222 local-file ashell@My-iPhone.local:Documents/
scp -O -P 2222 ashell@My-iPhone.local:Documents/remote-file ./
```

SCP 输出可能包含任意二进制字节。SSH 桥接使用 pipe EOF 判断输出结束，不再用控制字符作为内部结束标记，避免文件内容中的 `0x04` 被误判为结束。

### 为什么不能在一次 SSH exec 中拼接多条命令

以下调用目前不可靠：

```sh
ssh -p 2222 ashell@My-iPhone.local \
  'python3 --version; echo FULL_SSH_OK; ashell-transcript'
```

实测错误是 Python 收到了带分号的参数：

```text
unknown option --version;
```

原因是服务端把 SSH exec 的整段字符串直接交给 `ios_system(command)`。a-Shell/ios_system 的解析语义不等同于 macOS 上启动 `/bin/sh -c ...`，因此不能假定 `;`、`&&`、重定向和复杂 shell 语法都按桌面 shell 工作。

当前正确做法是每条命令单独建立一次 SSH exec：

```sh
ssh -p 2222 ashell@My-iPhone.local 'python3 -V'
ssh -p 2222 ashell@My-iPhone.local 'echo FULL_SSH_OK'
ssh -p 2222 ashell@My-iPhone.local ashell-transcript
```

若将来需要复合命令，应在服务端实现明确的命令列表协议，或实现受控的 shell 语法解析；不要简单套用 macOS `/bin/sh`，因为 iOS 沙箱内不存在等价的桌面进程模型。

## 构建和无线部署

以下命令假定工作目录是仓库根目录。

### Xcode 与设备条件

本次设备环境：

- iPhone 14
- iOS 17.7.2
- Xcode 已安装可用的 iOS Platform/Device Support
- Developer Mode 已开启
- 曾用 USB 完成设备信任和初始配对，之后使用 Wi-Fi/CoreDevice

iOS 17 之后 Xcode 使用 CoreDevice 和开发者磁盘映像服务。安装了某个较旧 iOS Platform 并不意味着设备系统必须与该 Platform 小版本完全一致；真正能否部署应以 `devicectl` 能否建立隧道并启用 developer disk image services 为准。

列出设备并取得 CoreDevice 标识：

```sh
xcrun devicectl list devices
```

建议在当前终端设置一个任务专用变量，避免把真实设备标识写入仓库：

```sh
ASHELL_DEVICE_ID='<CoreDevice identifier>'
ASHELL_DEVICE_UDID='<Xcode destination UDID>'
```

### 签名设置

Personal Team 构建不能使用上游 a-Shell 的 App Group、iCloud 容器和某些扩展能力。实际构建中采用了：

- 自有 Bundle ID。
- 当前 Apple Development 证书和 Personal Team provisioning profile。
- 移除或不嵌入无法由 Personal Team 签名的 Intent 扩展。
- 使用本应用可获得的 entitlements，不依赖上游 App Group。

构建命令：

```sh
xcodebuild \
  -project a-Shell.xcodeproj \
  -scheme a-Shell \
  -configuration Debug \
  -destination "id=${ASHELL_DEVICE_UDID}" \
  -derivedDataPath /tmp/ashell-full-derived \
  -allowProvisioningUpdates \
  ASHELL_SSH_AUTHORIZED_KEY="$(cat ~/.ssh/id_ed25519.pub)" \
  build
```

这里的 `ASHELL_DEVICE_UDID` 是 Xcode destination 使用的设备 UDID；它和 `devicectl` 输出中的 CoreDevice identifier 不是同一个值。不要混用。

安装：

```sh
xcrun devicectl device install app \
  --device "${ASHELL_DEVICE_ID}" \
  /tmp/ashell-full-derived/Build/Products/Debug-iphoneos/a-Shell.app
```

启动：

```sh
xcrun devicectl device process launch \
  --device "${ASHELL_DEVICE_ID}" \
  com.example.ashell
```

正常启动时不要默认加 `--terminate-existing`。该选项会先强制终止现有进程，在设备崩溃日志里产生 `EXC_GUARD / LIBXPC` 等终止记录，很容易被误判成应用自行闪退。

### 为什么完整版构建曾经失败

上游完整版 a-Shell 引用了大量预编译框架，尤其是 Python 及其扩展。仅克隆源码但没有对应二进制资源时，Xcode 的 Embed Frameworks 阶段会报大量缺失文件。

本次恢复过程：

1. 使用已有的 `pythonInstall.tar.gz`，其中包含 `cpython/Library` 与 `cpython/XcFrameworks`。
2. 将 Python 标准库放入 `Resources/Library`。
3. 从 xcframework 中选取 arm64 iOS slice，生成 `Resources/Frameworks` 下项目需要的 framework。
4. 按 Xcode 项目中的命名规则转换框架名称。
5. 修正 Python framework 的 install name 和 `@rpath` 依赖。
6. 从完整版 target 的 Embed Frameworks 阶段移除当前资源包中实际不存在的遗留/可选框架引用。
7. 先完成 unsigned build，再进行真机签名 build。

以上 Python 转换现已固化为 `Tools/preparePythonInstallForXcode.sh`，新环境不需要再手工逐个改 framework。完整调用方法和验证标准见从零构建手册。

生成结果包含约 316 个 arm64 iOS framework。不要假定下载包中的所有 xcframework 都有当前设备所需 slice，也不要把模拟器 slice 嵌入真机 App。

### 免费签名的三个 App 限制

首次安装完整版时设备返回：

```text
This device has reached the maximum number of installed apps
using a free developer profile
```

当时设备已有三个 Personal Team 自签 App：

- 迷你版 a-Shell SSH。
- SettingsProbe。
- WebDriverAgentRunner-Runner。

为了保留后两个旧自动化方案的残留证据，没有删除它们。解决办法是让完整版使用与迷你版相同的 Bundle ID，将其作为原位升级安装。这样不增加自签 App 数量，并且通常能保留同一应用容器中的 Documents 和 UserDefaults。

注意：只有确定新旧应用应共享身份和数据时才这样做。Bundle ID 相同并不自动保证数据模型或 entitlement 完全兼容，正式升级前应备份重要文件。

Personal Team 安装通常还需要定期重新签名。重新签名时若无线配对、开发者模式和 CoreDevice 隧道仍正常，可通过 Wi-Fi 构建/安装；USB 不是每次都必需。若配对失效、系统要求重新信任或无线调试无法恢复，才需要再次连接 USB。

## SSH 实现概要

主要代码位置：

- `a-Shell/AShellSSHServer.swift`：SwiftNIO SSH 服务、认证、exec、输出转发和转录缓存。
- `a-Shell/AppDelegate.swift`：应用启动时启动 SSH 服务；Personal Team App Group 回退。
- `a-Shell/SceneDelegate.swift`：记录本地命令与终端输出，并把 SSH 输出送入当前 WebView。
- `a-Shell/Info.plist`：本地网络用途说明和 Bonjour `_ssh._tcp` 声明。
- `Tools/SSHServerHarness`：macOS 侧 SSH 传输测试 harness。

服务使用 SwiftNIO、NIOSSH 和 Swift Crypto：

- 监听 IPv6 wildcard `[::]:2222`，在 Apple 平台上同时覆盖原生 Wi-Fi 路径。
- 启动时发布 `_ssh._tcp.local.` Bonjour 服务。
- host key 是 Ed25519；首次启动生成并保存到 UserDefaults。
- 客户端认证只允许构建时通过 `ASHELL_SSH_AUTHORIZED_KEY` 注入的 Ed25519 公钥和用户名 `ashell`。
- 每个 exec 使用独立 ios_system session/context 与 stdin/stdout/stderr pipe。
- stdout/stderr 通过 NIOSSH 返回客户端，同时转发到活动终端。
- `ashell-transcript` 是服务端特殊命令，不交给 ios_system。

### 更换 Mac 或重装系统后的密钥问题

Mac 重装后若重新生成了 `~/.ssh/id_ed25519`，新公钥会和旧 App 中编译进去的允许密钥不同，SSH 会认证失败。

查看当前公钥：

```sh
ssh-keygen -y -f ~/.ssh/id_ed25519
```

如果没有密钥，可创建新的 Ed25519 密钥：

```sh
ssh-keygen -t ed25519
```

然后在 `xcodebuild` 中传入 `ASHELL_SSH_AUTHORIZED_KEY="$(cat ~/.ssh/id_ed25519.pub)"` 并重新签名安装。公钥可以公开，但私钥绝不能放入源码、构建日志或 iPhone App。

当前已经去除仓库中的硬编码公钥；后续仍可进一步改成应用内可管理的 `authorized_keys`，支持查看指纹、添加和撤销密钥。

### 主机指纹变化

SSH 服务端 host key 保存在应用 UserDefaults。以下情况可能导致它变化：

- 删除应用及其数据后重装。
- 更换 Bundle ID，得到新的应用容器。
- 手工清除 App 数据。

若 Mac 报 `REMOTE HOST IDENTIFICATION HAS CHANGED`，先确认确实是同一台 iPhone 上重新安装的可信 App，再删除对应的旧记录。不要看到提示就无条件清理整个 `known_hosts`。

## 本次踩坑与诊断结论

### 1. Personal Team App Group 导致真正的启动崩溃

早期真崩溃发生在 `setenv`。上游代码假定下面的 App Group 容器始终存在：

```text
group.AsheKube.a-Shell
```

Personal Team 无权使用上游 App Group，`containerURL(...)` 返回 `nil`。若把 nil 派生的指针传给 C `setenv`，会触发 SIGSEGV。

修复方式是显式检查 App Group URL；不可用时让 `SHORTCUTS` 和 `GROUP` 回退到本应用 Library 目录。原则是任何 Swift Optional 都不能未经检查传给 C 字符串 API。

### 2. 强制启动制造了“闪退重开”假象

为重复测试曾多次执行带 `--terminate-existing` 的 `devicectl ... process launch`。设备日志中的终止时间和这些命令完全对应，因此后期观察到的循环并非应用自己不断崩溃，而是测试工具反复终止后重启。

排查闪退时必须把以下三类事件分开：

- 应用自身未捕获异常或 SIGSEGV。
- XCTest/devicectl 主动终止。
- iOS 因后台、资源或策略终止。

判断依据应是 crash report 的 exception type、termination reason、时间戳与测试命令时间，而不是只看桌面图标或界面跳转。

### 3. 本地网络权限是每个 Bundle ID 独立的

即使旧迷你版已获本地网络权限，换用新 Bundle ID 的完整版仍可能再次弹权限提示。测试 SSH 前应让 App 位于前台，并确认“设置 → 隐私与安全性 → 本地网络”已允许该 App。

最终使用相同 Bundle ID 原位升级后，系统通常会保留原权限，但不能把这当作所有设备上的保证。

### 4. Wi-Fi 可用不代表 App 能在后台常驻

Xcode/CoreDevice 的无线隧道正常，只说明 Mac 能与开发设备通信。它不能绕过 iOS 的应用生命周期限制。a-Shell 被挂到后台后，进程可能暂停，2222 端口就不再及时响应。

因此自动化运行期间应让 a-Shell 保持前台。若需要真正的常驻远程服务，需要符合 iOS 允许的后台模式；不能靠开发者模式把普通 App 变成系统 daemon。

### 5. `a-Shell-mini` 没有 Python

最初安装的是 `a-Shell-noPython`/mini target，用 Python 写 30 秒输出测试会直接失败。临时改用 Lua 和 `os.time()` 完成了 1 到 30 秒的持续输出验证。安装完整版后才实测 `python3 -V` 成功。

排查命令不存在时，先确认安装的是哪个 target，不要把 mini 和 full 的命令集混为一谈。

### 6. 终端输出不能只靠 SSH 客户端读取

原始需求包含两个方向：

1. Mac 通过 SSH 执行命令时，Mac 和 iPhone 界面都要看到输出。
2. 用户在 iPhone 界面手动执行命令后，Mac 端也要读取命令与输出。

仅实现 SSH stdout 只能满足第一项的 Mac 侧。最终在 `SceneDelegate.executeCommand` 和 `outputToWebView` 处记录本地命令/输出，并在 SSH 输出发送处同时镜像到活动终端，才覆盖两个方向。

### 7. 并发测试会改变转录中的顺序

如果 Mac 同时发起多个独立 SSH 连接，命令记录顺序取决于连接和队列调度，不一定与启动命令的源码顺序一致。需要严格顺序时应串行调用。

### 8. 转录读取本身也会留下命令标记

执行 `ashell-transcript` 时，服务会先记录：

```text
[ssh] $ ashell-transcript
```

本次返回的 snapshot 可能不含刚写入的异步标记，但下一次读取会看到它。这是当前异步 append 的正常结果，不表示丢失其他输出。

### 9. 完整版 framework 数量巨大，错误容易被截断

Xcode 输出可能包含数百个缺失 framework 或签名步骤，终端工具会截断日志。诊断时应保存完整构建日志，优先查找第一个真实 `error:`，不要仅根据最后几行猜测。

### 10. 不要为腾出免费签名名额贸然删除旧 App

SettingsProbe 和 WebDriverAgentRunner 是旧 Mac 已丢失后仅剩的自动化线索。遇到三个免费 App 上限时，先检查 Bundle ID、签名 Team 和应用容器，再决定原位升级还是删除。删除 App 会同时删除其数据容器，可能不可恢复。

## WDA 调研与取舍

iPhone 上残留两个开发者签名 App：

- `SettingsProbe`
- `WebDriverAgentRunner-Runner`

对其数据容器做只读检查后发现：

- 两者都是开发者构建的 1.0/1 版本。
- WDA Runner preferences 含关闭诊断录屏、关闭截图和关闭远程 query evaluation 的设置。
- 设备运行环境存在 XCTest、XCTestCore、XCUIAutomation 和 XCTAutomationSupport。

这些线索足以确认旧方案的核心很可能是 Xcode 签名的 WebDriverAgentRunner，通过 XCTest/XCUIAutomation 向 Mac 暴露无障碍元素树和 UI 操作接口；SettingsProbe 应是为系统设置场景编写的辅助 App，但空数据容器不足以恢复其源码或精确行为。

### 为什么读取 a-Shell 终端不采用 WDA

WDA 可以读取和操作通用 iOS UI，但对本项目的终端转录目标并不理想：

- a-Shell 终端基于 WebView/终端渲染，Accessibility tree 未必包含完整滚动历史。
- WDA 读到的是 UI 元素，不是命令执行产生的原始 stdout/stderr 字节。
- XCTest Runner 需要额外签名、启动和维护，并占用 Personal Team App 名额。
- Runner 的生命周期、页面刷新和元素查询增加了不必要的故障点。
- OCR 或截图只能作为视觉兜底，难以稳定保留控制字符、长行和快速输出。

本项目能直接修改 a-Shell 源码，因此在命令入口和输出出口记录数据是更合适的架构。WDA 只有在需要控制其他不可修改的 App、系统设置或读取全局 UI 元素树时才有必要。

### 9. App Store 版与自签版会争用 localhost 端口

不同 Bundle ID 的 App 仍共享设备的 TCP 端口空间。官方版和自签版若都绑定 `127.0.0.1:8443`，后启动的一方会让 Kitura 启动失败；旧代码随后调用 `exit()`，可能导致两份 App 交替闪退。

本项目让 `com.runzhe.ashellssh` 使用独立的 HTTPS 端口 `18443`，并同步修改内部 `wasm.html` URL；官方版继续使用 `8443`。本地服务器启动也改为幂等，并禁止绑定失败时终止整个 App。

### 10. OpenSSL framework 存在不等于 Python `ssl` 可导入

公开的 Python 3.9 下载资源中有与运行时 ABI 匹配的 `pythonA-_ssl.xcframework` 和 `pythonA-_hashlib.xcframework`，但上游 Xcode 工程未嵌入它们，标准库也缺少从 framework binary 加载这两个私有扩展的入口。只复制 `openssl.framework`，或误用链接到另一套 `Python.framework` 的旧框架，仍会得到 `ModuleNotFoundError`/`dlopen` 错误。

修复同时包含两部分：将 `_ssl`/`_hashlib` framework 加入 Embed Frameworks 并执行 CodeSignOnCopy；在 Python 3.9 标准库加入对应的 `ExtensionFileLoader` 引导模块。

### 如果以后恢复通用 iPhone UI 自动化

推荐按以下层次选择：

1. [go-ios](https://github.com/danielpaulus/go-ios)：当前提供 iOS 17+ tunnel、XCTest/WDA/UI automation 和 JSON 输出，较适合包装成 AI Agent/MCP 工具；可优先尝试其 `auto`/DeviceKit 路径，必要时回退 WDA。
2. [Appium XCUITest Driver](https://appium.github.io/appium-xcuitest-driver/10.43/getting-started/device-setup/) + 当前 Appium WebDriverAgent：生态和 WebDriver API 更成熟，适合完整 UI 自动化测试。
3. [pymobiledevice3](https://github.com/doronz88/pymobiledevice3)：适合 iOS 17 tunnel、设备发现、日志、文件、崩溃报告、开发者服务和 WebInspector 等底层辅助。

旧的 `tidevice` 已停止维护且不支持 iOS 17，不应作为 iOS 17.7.2 新方案的核心。

## 验证清单

每次重新签名安装后，按顺序验证：

1. 在 iPhone 前台打开 a-Shell，确认没有自动退出。
2. 如出现本地网络弹窗，点“允许”。
3. 从 Mac 执行：

   ```sh
   ssh -o BatchMode=yes -o ConnectTimeout=8 \
     -p 2222 ashell@My-iPhone.local 'echo SSH_OK'
   ```

4. 确认 Mac 输出 `SSH_OK`。
5. 确认 iPhone 终端也显示 `[ssh] $ echo SSH_OK` 和 `SSH_OK`。
6. 在 iPhone 手动执行 `pwd`。
7. 从 Mac 执行：

   ```sh
   ssh -p 2222 ashell@My-iPhone.local ashell-transcript
   ```

8. 确认结果包含 `[local] $ pwd` 及其输出。
9. 执行 `python3 -V`，确认完整版 Python 可用。
10. 执行 `python3 -c "import ssl; print(ssl.OPENSSL_VERSION)"`，确认 `_ssl` framework 已嵌入、签名并成功加载。
11. 将 App 切到后台后测试一次，确认并记录当前 iOS 版本下的挂起行为，不把后台失败误判成网络或签名故障。

## 后续改进建议

按优先级建议：

1. 将构建时注入的单个客户端公钥升级为应用内 `authorized_keys` 管理，并显示密钥指纹。
2. 给转录功能增加明确的启用/关闭开关和“立即清空”按钮。
3. 给 `ashell-transcript` 增加游标或序号，Mac Agent 只拉取增量，避免反复读取 1 MiB 全量内容。
4. 定义结构化 JSON 事件格式，区分 command、stdout、stderr、exit status、local/ssh 和时间戳。
5. 增加一条受控的批处理协议，解决多命令需求，而不是依赖 `;` 的桌面 shell 语义。
6. 添加 PTY/交互式 stdin 前先完成取消、超时、窗口选择和并发会话设计。
7. 为 SSH 服务增加前台状态、监听地址、端口和最近错误的可视化页面。
8. 增加真机回归脚本，分别覆盖 mini、full、USB、Wi-Fi、前台、后台和重签场景。

## 安全提示

- 当前实验实现监听所有可用网络接口，不只是 localhost；务必只在可信局域网使用。
- 认证公钥在本机构建时注入 App；发布构建前应确认没有复用其他用户的公钥。
- 不要把私钥、Apple 账号密码、证书私钥或 provisioning 凭据提交到仓库。
- 终端转录可能包含敏感输出；虽然当前不落盘，Mac 端抓取后仍应按敏感数据处理。
- Developer Mode、无线调试和 WDA 都不等于越狱，不能绕过 iOS 沙箱或后台执行限制。
- 删除旧自签 App 前应先导出其可读容器和元数据；删除通常不可恢复。
