# 在自签 a-Shell 中使用 Gemini ASR

本分支把 `whisper-captioner/ForensicSubtitle.command` 的 Gemini 全文转写能力移植成了 iPhone 可独立运行的 `gemini-asr` 命令。Gemini 网络部分只依赖完整版 a-Shell 自带的 Python 标准库和原生 `curl`，不依赖 Python 的 TLS/SSL 模块；链接输入会优先使用你已经在 a-Shell 中验证可用的 `yt-dlp` 和 `ffmpeg`。

## 功能边界

- 本地音频或视频：通过 Gemini Files API 流式上传，然后请求完整语音转写。
- 链接：默认用 `yt-dlp` 下载最佳音频，再由 `ffmpeg` 转为 16 kHz 单声道 OGG/Opus，最后通过 Gemini Files API 转写；因此也可覆盖本机 `yt-dlp` 支持的 Bilibili 等页面。
- 公开 YouTube URL：可用 `--direct-url` 跳过下载和转码，直接交给 Gemini。此能力仍是 Preview。
- 如果 `yt-dlp` 或 `ffmpeg` 缺失：YouTube 自动回退到直接 URL；其他 HTTP(S) URL 只尝试按音频/视频直链下载。
- 输出只有 Gemini 文本，不请求时间戳。Gemini 自报时间戳不能替代 Whisper/NUC 的词级声学时间轴。
- iOS 在应用进入后台后可能挂起网络和 Python 任务，转写期间应让 a-Shell 保持前台。

## 首次配置

在 iPhone 的 a-Shell 交互终端中运行：

```sh
gemini-asr setup
gemini-asr doctor --online
```

Key 输入不会回显，也不会出现在命令历史或 SSH 终端转录中。它保存在 App 沙箱的 `~/Library/Application Support/GeminiASR/api-key`，权限为 `0600`。卸载 App 会删除该 Key；重装覆盖是否保留容器由 iOS 的安装方式决定。

不要通过 SSH 命令参数传 Key。当前 SSH 服务会记录命令和终端输出，而且 `ssh host command` 没有交互式 TTY；`setup` 因此只允许在 iPhone 本机终端运行。

## 使用

转写 a-Shell 可访问的本地媒体文件：

```sh
gemini-asr transcribe "audio.m4a"
gemini-asr transcribe "/private/var/mobile/.../recording.mp3" -o "Gemini-ASR/my-job"
```

转写公开 YouTube 视频：

```sh
gemini-asr transcribe "https://www.youtube.com/watch?v=VIDEO_ID"
```

默认命令会保留 `work/source-audio.<ext>` 和 `work/gemini-audio.ogg`。跳过 `yt-dlp`/`ffmpeg`、直接提交公开 YouTube URL：

```sh
gemini-asr transcribe "https://www.youtube.com/watch?v=VIDEO_ID" --direct-url
```

转写音频直链：

```sh
gemini-asr transcribe "https://example.com/path/audio.mp3"
```

指定模型时，全局参数要放在子命令之前：

```sh
gemini-asr --model gemini-2.5-flash transcribe "audio.m4a"
```

默认输出位于 `~/Documents/Gemini-ASR/<来源>-<时间>/`：

- `transcript.txt`：纯文本正文。
- `transcript.md`：带来源、模型和时间戳声明的 Markdown。
- `metadata.json`：请求和产物元数据。
- `gemini-response.json`：原始 Gemini JSON 响应，便于审计。
- `work/`：普通媒体直链的临时下载文件。

Files API 上传的远端临时文件会在转写结束后主动删除。调试时可加 `--keep-remote-file`；Gemini Files API 自身也只临时保存上传内容。

## 通过 Mac SSH 触发

Key 已在手机端配置后，可以从 Mac 发起单条命令：

```sh
ssh -p 2222 ashell@My-iPhone.local 'gemini-asr doctor'
ssh -p 2222 ashell@My-iPhone.local 'gemini-asr transcribe https://www.youtube.com/watch?v=VIDEO_ID'
```

当前 a-Shell SSH exec 不支持可靠的 shell 运算符，所以不要把 `cd`、环境变量赋值和转写命令用 `;` 或 `&&` 拼在一次调用里。长转写还要求 a-Shell 保持前台，并受 SSH 连接持续时间和 iOS 挂起策略影响；直接在 iPhone 终端运行更稳妥。

## 与桌面法证字幕流程的关系

这次移植覆盖的是 `ForensicSubtitle.command` 中可在 iPhone 独立成立的 Gemini ASR 子集。完整法证管道仍需桌面/NUC：

1. NUC faster-whisper 提供词级声学时间戳。
2. Gemini 提供高质量完整正文。
3. 对齐脚本把 Gemini 文本映射回 NUC 时间轴。
4. Apple Vision OCR 只在发现烧录字幕且出现文本分歧时参与文字仲裁。

因此，`gemini-asr` 的产物适合作为全文、分析输入，或随后传回 Mac 参与法证时间轴融合；它本身不生成 SRT，也不会伪造时间信息。

## 作为 Agent 终端的工具边界

本构建直接内置官方 a-Shell WASM 版 `rg`，同时保留完整版已有的 `ssh`、`scp`、`curl`、`jq`、`ffmpeg`、`ffprobe`、`clang`、`make`、`ar`、`ld`、Python、Node.js 和 `lg2`。可再按需运行：

```sh
pkg install llvm-18 gawk sqlite3 zip age minisign nnn mktemp which
```

这些包来自官方 `holzschu/a-Shell-commands` 仓库，安装到 App 的 Documents/Library 容器。`yt-dlp` 继续使用你已在 iPhone 上验证过的安装方式。

以下名称不能等同于桌面系统上的同名产品：

- Homebrew、Miniconda：它们发布的 macOS/Linux 可执行文件不能在普通 iOS App 沙箱中运行；不要把安装脚本跑完当作可用。
- BusyBox：常见下载是 Linux ELF；a-Shell 已用 `ios_system` 和 WASM 命令覆盖其主要用途，缺少的单项工具应使用 `pkg` 补齐。
- CMake：官方 a-Shell WASM 包仓库当前没有可用包；iPhone 适合编译小型 C/C++/WASI 项目，大型 CMake 构建应通过 SSH 交给 Mac、NUC 或 CI。
- 最新 Gemini/OpenAI Python SDK：两者的新版本依赖带原生扩展的 Python 包，不能把 macOS wheel 塞进 iOS。`gemini-asr` 直接使用官方 REST/Files API；若 Agent 需要 OpenAI，优先以 `curl` 调用 Responses API，或把 SDK 进程放到远端主机。
- Docker、常驻后台服务和任意 Linux ELF：受 iOS 沙箱、签名和后台挂起机制限制，不属于本机可可靠提供的能力。

因此这台 iPhone 更适合作为安全的移动控制面、媒体预处理节点和 SSH/API 终端；重型构建、容器与长时任务应委派给持续在线的 Mac/NUC。
