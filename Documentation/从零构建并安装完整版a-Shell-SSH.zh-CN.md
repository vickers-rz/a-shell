# 从零构建并安装完整版 a-Shell SSH

这是一份面向第一次接触 Xcode、iOS 开发签名和 a-Shell 的逐步手册。目标是在自己的 Mac 和 iPhone 上复现本项目当前已经验证成功的结果：

- 安装完整版 a-Shell，而非精简版。
- 在局域网内从 Mac SSH 到 iPhone a-Shell。
- Mac 发出的命令和输出同时出现在 iPhone 终端。
- Mac 能读取用户在 iPhone 终端手动执行的命令和输出。
- 完整版 Python 可以运行。

完成全过程通常需要下载数 GB 数据。当前实测仓库和依赖约 4.1 GB，DerivedData 约 2.3 GB；建议至少预留 10 GB 可用空间，并使用稳定网络。

## 0. 先确认你拿到的是正确源码

### 本项目和上游项目不是同一个状态

上游源码地址是：

```text
https://github.com/holzschu/a-shell.git
```

本项目以该上游仓库的以下提交为基础：

```text
0a0614464ec65a9480f4d44f95a85273a33a6dfa
```

本项目还增加或修改了 SSH 服务、终端转录、Personal Team 签名兼容、Swift Package 依赖和完整版 framework 配置。仅克隆上游提交不会得到这些功能。

完整定制版主仓库是：

```text
https://github.com/vickers-rz/a-shell.git
```

SSH 服务、终端转录、Personal Team 兼容、依赖锁文件、转换脚本和本文档都位于该仓库的 `main` 分支。不要只克隆上游仓库后期待出现这些定制功能。

### 推荐的下载方式

执行：

```sh
git clone https://github.com/vickers-rz/a-shell.git a-shell-ssh
cd a-shell-ssh
git checkout main
```

不要在这一步运行 `git submodule update --init --recursive`。本次成功构建使用官方 release 中的预编译 Python 包，稍后会直接展开到 `cpython/`。`.gitmodules` 中 cpython 使用 SSH URL，没有配置 GitHub SSH Key 的新手会在这里得到无关的权限错误。

验证源码：

```sh
git branch --show-current
test -f a-Shell/AShellSSHServer.swift
test -f Tools/preparePythonInstallForXcode.sh
test -f Documentation/从零构建并安装完整版a-Shell-SSH.zh-CN.md
```

第一条应输出 `main`，后三条没有输出且退出状态为 0 才表示关键文件存在。

如果你只能拿到 ZIP：

1. 解压 ZIP。
2. 在 Terminal 中输入 `cd `，注意 `cd` 后有一个空格。
3. 把解压后的文件夹拖入 Terminal。
4. 按回车。
5. 再执行上面的三个 `test -f` 命令。

## 1. 已验证环境与兼容范围

本次成功环境：

- Apple Silicon Mac，arm64。
- macOS 15.7.9。
- Xcode 26.3，build 17C529。
- Swift 6.2.4。
- iPhone 14（iPhone14,7）。
- iOS 17.7.2。
- iPhone 开启 Developer Mode。
- 初次 USB 配对，后续通过 Wi-Fi/CoreDevice 构建、安装和运行。

同代或更新环境通常也能工作，但这份手册只保证记录上述实测路径。Intel Mac、不同 Xcode 大版本和不同 iOS 大版本应重新验证 framework 架构、Device Support 和签名行为。

## 2. Mac 准备

### 2.1 安装完整 Xcode

必须安装完整 Xcode，不能只有 Command Line Tools。

1. 从 Mac App Store 或 Apple Developer 网站安装 Xcode。
2. 第一次打开 Xcode，允许它安装附加组件。
3. 打开 Terminal，执行：

   ```sh
   sudo xcode-select -s /Applications/Xcode.app/Contents/Developer
   sudo xcodebuild -license accept
   xcodebuild -version
   swift --version
   ```

4. `xcodebuild -version` 应显示当前 Xcode，而不是报找不到 developer directory。

如果 Xcode 不在 `/Applications/Xcode.app`，把命令中的路径换成实际路径。

### 2.2 在 Xcode 登录 Apple ID

免费 Apple ID 即可使用 Personal Team：

1. 打开 Xcode。
2. 菜单选择 `Xcode → Settings… → Accounts`。
3. 点左下角 `+`。
4. 登录自己的 Apple ID。
5. 选中账号，确认右侧能看到一个 Personal Team。

不要使用本文作者的 Team ID、Bundle ID、证书或 Apple ID。每个读者必须使用自己的身份。

### 2.3 安装 iOS Platform

打开：

```text
Xcode → Settings… → Components
```

安装一个能支持当前真机的 iOS Platform。实测机器同时安装过 iOS 26.2 和 iOS 17.5 Platform，真机是 iOS 17.7.2。iOS 17 之后真机连接还会使用 CoreDevice 和个性化 Developer Disk Image；不要求 Platform 小版本数字与设备系统完全相等。

最终判断标准不是版本名称看起来是否一致，而是后续 `xcrun devicectl list devices` 能否列出设备，以及安装时能否成功显示：

```text
Acquired tunnel connection to device.
Enabling developer disk image services.
```

### 2.4 准备 SSH 客户端密钥

检查是否已有 Ed25519 密钥：

```sh
test -f ~/.ssh/id_ed25519
test -f ~/.ssh/id_ed25519.pub
```

如果任一命令失败，创建新密钥：

```sh
ssh-keygen -t ed25519
```

一路按回车会使用默认位置。可以为私钥设置密码；自动化使用时则需要配置 ssh-agent。

显示公钥：

```sh
cat ~/.ssh/id_ed25519.pub
```

输出以 `ssh-ed25519` 开头。这一整行是公钥，可以写入 App；绝对不要复制或提交 `~/.ssh/id_ed25519` 私钥内容。

## 3. iPhone 准备和初次配对

### 3.1 USB 信任

第一次建议使用一根能传数据的 USB 线：

1. 解锁 iPhone。
2. USB 连接 Mac。
3. iPhone 出现“要信任此电脑吗？”时选择“信任”并输入锁屏密码。
4. Xcode 打开 `Window → Devices and Simulators`。
5. 左栏选择 iPhone，等待 Xcode 完成 Preparing device。

### 3.2 开启 Developer Mode

在 iPhone 打开：

```text
设置 → 隐私与安全性 → 开发者模式
```

打开开关，按系统要求重启；开机后再次确认启用。如果菜单还没有出现，先保持 USB 连接，让 Xcode 识别一次设备。

### 3.3 开启无线连接

在 Xcode 的 `Devices and Simulators` 中选中手机，勾选：

```text
Connect via network
```

确认无线可用后再拔线。Mac 与 iPhone 应在同一局域网，访客网络、企业 AP 隔离或 VPN 可能阻止设备互访。

在 Mac 验证：

```sh
xcrun devicectl list devices
```

记下该行的：

- `Identifier`：CoreDevice identifier，供 `devicectl --device` 使用。
- `Hostname`：通常形如 `某个名称.coredevice.local`。
- `State`：应为 `available (paired)`。

不要把 CoreDevice identifier 与 Xcode destination UDID 混用。

## 4. 下载全部构建依赖

确保 Terminal 当前目录是仓库根目录，并能看到 `downloadFrameworks.sh`：

```sh
pwd
test -f downloadFrameworks.sh
```

执行上游依赖下载脚本：

```sh
./downloadFrameworks.sh
```

它执行两件事：

1. `swift run --package-path xcfs` 根据 `xcfs/Package.swift` 下载并校验约 63 个通用预编译 xcframework。
2. 从 a-Shell GitHub Release 下载 `pythonInstall.tar.gz` 并展开为 `cpython/Library` 和 `cpython/XcFrameworks`。

Python 包的固定来源：

```text
https://github.com/holzschu/a-shell/releases/download/cpython_05_22/pythonInstall.tar.gz
```

本次下载文件大小约 258 MB，SHA-256 为：

```text
603d621a7bb5bc196fbd9309448d8231246d83371196285483430eea7c3b1f65
```

校验：

```sh
shasum -a 256 pythonInstall.tar.gz
```

如果哈希不同：

1. 不要继续构建。
2. 确认 URL 是否仍是上面的固定 release。
3. 确认下载没有被代理或登录页面替换。
4. 删除损坏文件后重新运行下载脚本。

下载完成后验证：

```sh
test -d xcfs/.build/artifacts
test -d cpython/Library
test -d cpython/XcFrameworks
find cpython/XcFrameworks -maxdepth 1 -type d -name '*.xcframework' | wc -l
```

最后一条当前应得到 `317` 左右；release 内容将来变化时数量可能不同，但不应该是 0。

### 为什么不直接运行 `updatePythonFiles.sh`

本仓库上游的 `updatePythonFiles.sh` 期待 `cpython/iOS/Frameworks`、`install_mini` 等旧目录；当前固定 release 展开后主要是 `cpython/XcFrameworks`。直接运行旧脚本会因路径不存在失败，或生成与当前 Xcode 工程引用不一致的目录。

本项目提供了与当前 release 对应的转换脚本：

```sh
bash Tools/preparePythonInstallForXcode.sh
```

脚本会：

1. 完整复制 `cpython/Library` 到 `Resources/Library`。
2. 从每个 Python xcframework 中选择 `ios-arm64` slice。
3. 转换为 Xcode 工程当前引用的 `Python-*.framework`、`PythonA*.framework` 命名。
4. 更新 framework 可执行文件名、Bundle ID 和 Mach-O install name。
5. 把 Python 3 extension 的依赖从 `@rpath/python3_ios.framework/python3_ios` 改为 `@rpath/Python.framework/Python`。
6. 在完整 staging 成功后替换 `Resources/Library` 与 `Resources/Frameworks`。

成功输出应类似：

```text
Prepared 316 arm64 iOS Python frameworks.
```

再次验证：

```sh
find Resources/Frameworks -maxdepth 1 -type d -name '*.framework' | wc -l
du -sh Resources/Library Resources/Frameworks
otool -L Resources/Frameworks/Python-_struct.framework/Python-_struct
```

本次实测约为：

- 316 个 framework。
- `Resources/Library` 约 378 MB。
- `Resources/Frameworks` 约 176 MB。
- `otool` 输出包含 `@rpath/Python.framework/Python`。

`Resources/Library` 和 `Resources/Frameworks` 被 `.gitignore` 忽略，不应把数百 MB 的生成产物提交到 Git。

## 5. 配置本机 SSH 公钥

公开仓库不保存任何用户的 SSH 公钥。`a-Shell/Info.plist` 中只有构建变量 `$(ASHELL_SSH_AUTHORIZED_KEY)`；实际公钥在本机执行 `xcodebuild` 时注入最终 App。

先确认公钥存在：

```sh
test -s ~/.ssh/id_ed25519.pub
cat ~/.ssh/id_ed25519.pub
```

输出必须以 `ssh-ed25519` 开头。后面的构建命令包含：

```sh
ASHELL_SSH_AUTHORIZED_KEY="$(cat ~/.ssh/id_ed25519.pub)"
```

命令读取的是 `.pub` 公钥，不是私钥。不要把该值硬编码回 Swift、plist 或 Xcode project，也不要把 `~/.ssh/id_ed25519` 私钥传给构建。

如果省略该 build setting，App 本身仍可启动，但 SSH 服务会拒绝启动并在设备日志中报告缺少 authorized key。

Mac 重装或重新生成密钥后，重新使用新 `.pub` 构建并安装即可。

## 6. 配置签名和唯一 Bundle ID

### 6.1 用 Xcode 图形界面配置（新手推荐）

打开工程：

```sh
open a-Shell.xcodeproj
```

等待 Xcode 完成 Swift Package 解析。在左侧选择蓝色的 `a-Shell` project，然后：

1. 在 `TARGETS` 选择完整版 `a-Shell`，不要选择 `a-Shell-mini`。
2. 打开 `Signing & Capabilities`。
3. 勾选 `Automatically manage signing`。
4. `Team` 选择自己的 Personal Team。
5. 把 Bundle Identifier 改成自己唯一的反向域名，例如：

   ```text
   com.yourname.ashellssh
   ```

6. 不要使用项目作者的现有 Bundle ID，也不要使用上游 `AsheKube.*` 标识。
7. 确认 Debug 和 Release 配置使用同一个自己的 Team/Bundle ID。

为了后续命令不再重复手工替换，把刚才填写的值也保存到当前 Terminal：

```sh
ASHELL_BUNDLE_ID='com.yourname.ashellssh'
```

本定制 target 已去除 Personal Team 无法签名的上游 App Group/Intent 扩展依赖，并启用：

```text
ASHELL_SSH_SERVER
ASHELL_NO_OPTIONAL_WASM
```

不要在 Xcode 中重新添加上游 App Group `group.AsheKube.a-Shell`。Personal Team 无权使用它。

### 6.2 解析 Swift Packages

关闭可能正在进行的 Xcode build，然后在 Terminal 执行：

```sh
xcodebuild \
  -resolvePackageDependencies \
  -project a-Shell.xcodeproj \
  -scheme a-Shell
```

本次解析到的关键版本包括：

- Kitura 3.0.1。
- swift-nio-ssh 0.13.0。
- swift-nio 2.101.3。
- swift-crypto 3.15.1。

精确 revision 保存在：

```text
a-Shell.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved
```

应把该锁文件和项目源码一起提交，以提高重复构建的一致性。

## 7. 取得两种设备标识

### 7.1 Xcode destination UDID

执行：

```sh
xcodebuild \
  -project a-Shell.xcodeproj \
  -scheme a-Shell \
  -showdestinations
```

找到真实 iPhone 那一行，不要选 `Any iOS Device` 或 Simulator。复制其中 `id:` 后面的值，并设置：

```sh
ASHELL_XCODE_UDID='<Xcode 中真实 iPhone 的 id>'
```

### 7.2 CoreDevice identifier

再次执行：

```sh
xcrun devicectl list devices
```

复制手机 `Identifier` 列，并设置：

```sh
ASHELL_COREDEVICE_ID='<devicectl Identifier>'
```

这两个值可能不同：

- `xcodebuild -destination` 使用 `ASHELL_XCODE_UDID`。
- `devicectl --device` 使用 `ASHELL_COREDEVICE_ID`。

这些变量只在当前 Terminal 标签页有效。关闭窗口后要重新设置。

## 8. 构建完整版

### 8.1 先检查工作目录和资源

```sh
test -f a-Shell.xcodeproj/project.pbxproj
test -f a-Shell/AShellSSHServer.swift
test -d Resources/Library
test -d Resources/Frameworks/Python.framework
test -d xcfs/.build/artifacts
```

任何一条失败都不要开始构建，回到相应章节修复。

### 8.2 真机签名构建

```sh
xcodebuild \
  -project a-Shell.xcodeproj \
  -scheme a-Shell \
  -configuration Debug \
  -destination "id=${ASHELL_XCODE_UDID}" \
  -derivedDataPath /tmp/ashell-full-derived \
  -allowProvisioningUpdates \
  ASHELL_SSH_AUTHORIZED_KEY="$(cat ~/.ssh/id_ed25519.pub)" \
  build
```

第一次构建会下载 Swift Package、编译约 70 个 targets 并签名大量 framework，耗时取决于网络和 Mac 性能。成功结尾必须是：

```text
** BUILD SUCCEEDED **
```

产物位置：

```text
/tmp/ashell-full-derived/Build/Products/Debug-iphoneos/a-Shell.app
```

验证产物：

```sh
test -d /tmp/ashell-full-derived/Build/Products/Debug-iphoneos/a-Shell.app
codesign -vvv /tmp/ashell-full-derived/Build/Products/Debug-iphoneos/a-Shell.app
```

### 如果构建提示签名 Team 或 Bundle ID 错误

回到第 6 节，在 Xcode 的完整版 `a-Shell` target 检查：

- Team 是自己的 Personal Team。
- Automatically manage signing 已打开。
- Bundle ID 全球唯一。
- 没有使用上游 App Group entitlement。
- 选择的是真机 destination。

不要撤销其他开发证书，除非已经确认它属于废弃机器且确实阻止签名。重装 macOS 后，Xcode 通常会创建新的 Apple Development 证书。

### 如果提示缺少 framework

先查看报错路径属于哪一类：

- `xcfs/.build/artifacts/...` 缺失：重新运行 `./downloadFrameworks.sh`。
- `Resources/Frameworks/Python...` 缺失：重新运行 `bash Tools/preparePythonInstallForXcode.sh`。
- 工程仍引用 release 包中不存在的可选框架：确认使用的是本项目定制分支，而不是纯上游 project.pbxproj。

不要盲目删除所有 Embed Frameworks；只有已经确认 release 中确实不存在、且本项目定制 project 已排除的遗留项才应移除。

## 9. 安装到 iPhone

保持 iPhone 解锁，建议首次安装时仍连接 USB；无线已稳定配对时也可直接走 Wi-Fi：

```sh
xcrun devicectl device install app \
  --device "${ASHELL_COREDEVICE_ID}" \
  /tmp/ashell-full-derived/Build/Products/Debug-iphoneos/a-Shell.app
```

成功会输出：

```text
App installed:
```

### 免费开发者 App 已达三个

Personal Team 可能提示：

```text
This device has reached the maximum number of installed apps
using a free developer profile
```

此时有三种选择：

1. 删除一个不再需要的自签 App。
2. 如果正在把 mini 升级为 full，让 full 使用与 mini 完全相同的 Bundle ID，作为原位升级。
3. 使用付费 Apple Developer Program。

删除 App 会删除其数据容器。先备份 Documents，并确认旧 App 没有像 WDA/SettingsProbe 那样的恢复线索。

### 无法验证完整性

如果同时看到“无法验证其完整性”，先展开最底层错误。它可能只是三个免费 App 上限，也可能是 profile/证书问题。不要只根据最上层中文提示重装 Xcode。

在某些系统版本上还需要到：

```text
设置 → 通用 → VPN与设备管理
```

信任自己的开发者身份。通过 Xcode/CoreDevice 正常安装且 Developer Mode 已开启时，系统也可能自动处理这一步。

## 10. 启动和授权

使用 `devicectl` 启动，将示例 Bundle ID 替换为第 6 节设置的自己的值：

```sh
xcrun devicectl device process launch \
  --device "${ASHELL_COREDEVICE_ID}" \
  "${ASHELL_BUNDLE_ID}"
```

不要默认加入 `--terminate-existing`。该选项会强制终止正在运行的 App，制造看起来像“闪退再重开”的日志。

第一次启动后在 iPhone：

1. 保持 a-Shell 在前台。
2. 出现“本地网络”权限时点“允许”。
3. 若之前拒绝，打开 `设置 → 隐私与安全性 → 本地网络`，手动打开 a-Shell。
4. 等待终端提示符出现。

本地网络权限按 Bundle ID 管理。换 Bundle ID 后即使旧 a-Shell 已授权，新 App 仍可能再次询问。

## 11. 找到 SSH 地址

优先尝试 iPhone 名称对应的 Bonjour 地址，例如：

```text
My-iPhone.local
```

注意 Xcode 显示的 `*.coredevice.local` 是 CoreDevice 主机名，不一定就是 SSH 连接时最方便的 Bonjour 名称。也可以直接使用 iPhone Wi-Fi 设置页中的局域网 IP。

以下示例设置一个变量：

```sh
ASHELL_SSH_HOST='My-iPhone.local'
```

若主机名无法解析，将其改为实际 IP：

```sh
ASHELL_SSH_HOST='192.168.1.123'
```

## 12. 完整验收

所有测试期间让 a-Shell 保持前台。

### 12.1 SSH 认证和基本命令

```sh
ssh \
  -o BatchMode=yes \
  -o ConnectTimeout=8 \
  -o StrictHostKeyChecking=accept-new \
  -p 2222 \
  "ashell@${ASHELL_SSH_HOST}" \
  'echo SSH_OK'
```

Mac 应输出：

```text
SSH_OK
```

iPhone a-Shell 同时应显示：

```text
[ssh] $ echo SSH_OK
SSH_OK
```

### 12.2 完整版 Python

```sh
ssh -p 2222 "ashell@${ASHELL_SSH_HOST}" 'python3 -V'
```

本次实测：

```text
Python 3.9.10+
```

版本号来自当前预编译 release，不能仅根据 `Resources/Library` 目录中的文件名推测。

### 12.3 网络命令

```sh
ssh -p 2222 "ashell@${ASHELL_SSH_HOST}" 'ifconfig'
```

Mac 和 iPhone 都应看到接口信息。

### 12.4 读取手机手动命令

1. 在 iPhone a-Shell 中手动输入：

   ```sh
   pwd
   ```

2. 在 Mac 执行：

   ```sh
   ssh -p 2222 "ashell@${ASHELL_SSH_HOST}" ashell-transcript
   ```

3. 输出应包含：

   ```text
   [local] $ pwd
   ~/Documents
   ```

### 12.5 约 30 秒持续输出

当前 SSH exec 不支持交互 stdin，也不要用分号拼多条命令。可以先在 iPhone 端准备单个脚本文件，再通过 SSH 执行；或者使用一个不依赖 stdin 的单条 Lua/Python 命令。

若测试的是 mini target，不要用 Python，因为 mini 没有 Python。本手册构建的是 full target，可以使用 Python；仍建议把复杂逻辑保存为脚本文件后只传一个文件名。

## 13. 当前命令限制

不要这样调用：

```sh
ssh -p 2222 "ashell@${ASHELL_SSH_HOST}" \
  'python3 --version; echo OK; ashell-transcript'
```

当前服务把整个 exec 字符串交给 `ios_system`，它不是 macOS `/bin/sh -c`。实测 Python 会把 `--version;` 当成选项并报：

```text
unknown option --version;
```

正确做法是一条连接一条命令：

```sh
ssh -p 2222 "ashell@${ASHELL_SSH_HOST}" 'python3 -V'
ssh -p 2222 "ashell@${ASHELL_SSH_HOST}" 'echo OK'
ssh -p 2222 "ashell@${ASHELL_SSH_HOST}" ashell-transcript
```

同理，当前不支持直接 `ssh ashell@host` 进入交互式 PTY，也不支持 SFTP。传统 SCP 已支持；由于新版 OpenSSH 的 `scp` 默认改走 SFTP，调用时必须显式添加 `-O`。

## 14. 常见失败速查

### Connection timed out / Connection refused

按顺序检查：

1. a-Shell 是否在 iPhone 前台。
2. 本地网络权限是否允许。
3. Mac 与 iPhone 是否同一网络且没有 AP 隔离。
4. 主机名是否写错；改用 IP。
5. 2222 端口是否被另一份 a-Shell 占用。
6. App 是否真的用 `ASHELL_SSH_SERVER` 编译。

### Permission denied (publickey)

1. Mac 实际使用的是否为 `~/.ssh/id_ed25519`。
2. 构建时是否传入 `ASHELL_SSH_AUTHORIZED_KEY="$(cat ~/.ssh/id_ed25519.pub)"`。
3. SSH 用户名是否为 `ashell`。
4. App 是否在换密钥后重新构建并安装。

详细诊断：

```sh
ssh -vvv -i ~/.ssh/id_ed25519 \
  -p 2222 "ashell@${ASHELL_SSH_HOST}" 'echo SSH_OK'
```

### REMOTE HOST IDENTIFICATION HAS CHANGED

App 删除重装、Bundle ID 改变或 UserDefaults 被清除后，服务端 Ed25519 host key 会重新生成。先确认设备和 App 确实可信，再只删除该主机和端口对应的旧记录，不要清空整个 `known_hosts`。

### App 一启动就崩溃

Personal Team 无法访问上游 App Group。确认 `AppDelegate.swift` 使用可选检查，并在容器不存在时把 `SHORTCUTS` 和 `GROUP` 回退到本应用 Library。未经检查把 nil 传给 C `setenv` 会产生 SIGSEGV。

另外检查是否是测试命令使用了 `--terminate-existing`。终止日志和自身崩溃不是一回事。

### App 切到后台后 SSH 断开

这是 iOS 应用生命周期限制，不是 Wi-Fi 配对失败。Developer Mode 不能把普通 App 变成常驻 daemon。测试和 Agent 操作期间保持 a-Shell 前台。

### Personal Team 七天后失效

免费签名通常需要定期重新构建/安装。只要无线配对仍有效，可重复第 7 至 10 节，无需每次 USB。配对失效、设备要求重新信任或无线隧道无法建立时，再接 USB。

## 15. 重装 Mac 后恢复

1. 重新安装 Xcode并登录 Apple ID。
2. USB 重新信任/配对 iPhone。
3. 开启 Developer Mode 和 Connect via network。
4. 重新下载定制源码和依赖。
5. 重新运行 Python 转换脚本。
6. 生成或恢复 SSH 私钥。
7. 构建时通过 `ASHELL_SSH_AUTHORIZED_KEY` 注入对应公钥。
8. 使用自己的 Personal Team 重新签名。
9. 用相同 Bundle ID 原位安装，可尽量保留应用容器。
10. 逐项执行第 12 节验收。

不要依赖旧 Mac 的 DerivedData、临时目录或 Xcode 缓存作为唯一副本。真正需要保存的是：

- 定制源码和 Git 历史。
- `Package.resolved`。
- 本文档和依赖转换脚本。
- 用户自己的 SSH 私钥安全备份。
- 重要的 a-Shell Documents 备份。

## 16. 发布前维护者检查表

如果要让其他读者真正从网上复现，维护者必须确认：

1. `main` 的所有修改已经提交，而不是只存在某台 Mac 的 dirty working tree。
2. `a-Shell/AShellSSHServer.swift` 已跟踪。
3. `Tools/preparePythonInstallForXcode.sh` 已跟踪。
4. `Package.resolved` 已跟踪。
5. `Documentation/` 已跟踪。
6. 没有提交作者的私钥、证书私钥、Apple 登录凭据或设备 UDID。
7. Swift、plist 和 project 中没有硬编码个人公钥；公钥只通过本机构建变量注入。
8. README 给出定制仓库 HTTPS URL 和准确分支/tag。
9. 最好创建一个不可变 tag，并记录对应 commit SHA。
10. 在一台干净 Mac 或新 macOS 用户账户中完整重跑本文一次。

在上述发布工作完成前，应把“本机已构建成功”和“任何读者只克隆上游即可复现”视为两个不同结论。

## 17. 进一步说明

运行方式、安全边界、终端转录设计、WDA 取舍和全部踩坑见：

- [a-Shell SSH、终端转录与 iPhone 部署记录](./a-Shell-SSH-iPhone部署与排障记录.zh-CN.md)
