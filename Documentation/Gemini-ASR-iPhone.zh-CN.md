# iPhone a-Shell：Gemini ASR 使用说明

`gemini-asr` 可以在 iPhone 的自签名 a-Shell 中转写本地音频、视频或
YouTube 链接。对于 YouTube 链接，默认流程为：

1. yt-dlp 下载 WebM 音频；
2. ffmpeg 使用 `-c:a copy` 将 Opus 音轨原样封装为 OGG；
3. 通过 Gemini Files API 上传 OGG；
4. Gemini 返回不带时间戳的全文；
5. 将全文、原始响应、元数据及中间音频全部写入输出目录。

## 首次配置

在自签名 a-Shell 中运行：

```sh
gemini-asr setup
```

按提示输入 Gemini API Key。Key 不会显示，也不会写入命令历史；默认保存在：

```text
~/Library/Application Support/GeminiASR/api-key
```

检查环境和 Gemini 连通性：

```sh
gemini-asr doctor
gemini-asr doctor --online
```

运行任务时需保持自签名 a-Shell 在前台，且不要锁屏。

## 转写 YouTube 链接

使用自动生成的带时间戳输出目录：

```sh
gemini-asr transcribe 'https://www.youtube.com/watch?v=VIDEO_ID'
```

指定固定输出目录：

```sh
gemini-asr transcribe \
  'https://www.youtube.com/watch?v=VIDEO_ID' \
  -o "$HOME/Documents/Gemini-ASR/VIDEO_ID"
```

如果视频需要登录 Cookie，脚本会自动读取：

```text
~/Library/Application Support/GeminiASR/youtube-cookies.txt
```

当前脚本优先使用 `yt-dlp-nightly`，不存在时才回退到 `yt-dlp`。这是因为
YouTube 提取规则变化时，稳定版可能暂时无法取得 WebM 音频格式。

## 转写 iPhone 本地文件

```sh
gemini-asr transcribe "$HOME/Documents/audio.m4a"
gemini-asr transcribe "$HOME/Documents/video.mp4"
```

指定输出目录：

```sh
gemini-asr transcribe "$HOME/Documents/audio.ogg" \
  -o "$HOME/Documents/Gemini-ASR/my-recording"
```

扩展名不可靠时可以指定 MIME 类型：

```sh
gemini-asr transcribe "$HOME/Documents/input.bin" \
  --mime-type audio/ogg
```

## 可选参数

选择模型；`--model` 必须写在子命令前面：

```sh
gemini-asr --model gemini-3.6-flash transcribe "$HOME/Documents/audio.m4a"
```

增大网络和 Gemini 处理超时：

```sh
gemini-asr transcribe "$HOME/Documents/long-audio.m4a" \
  --timeout 1800 \
  --processing-timeout 1200
```

让 Gemini 直接读取公开 YouTube URL，不运行 yt-dlp 和 ffmpeg：

```sh
gemini-asr transcribe \
  'https://www.youtube.com/watch?v=VIDEO_ID' \
  --direct-url
```

这个快速路径不保留下载音频，因此需要可审计的媒体文件时不要使用。

查看所有选项：

```sh
gemini-asr --help
gemini-asr transcribe --help
```

## 输出文件

每个成功任务都会写入：

```text
输出目录/
├── transcript.txt          纯文本全文
├── transcript.md           Markdown 全文及任务说明
├── gemini-response.json    Gemini 原始 JSON 响应
├── metadata.json           状态、模型、耗时、字符数及校验信息
└── work/
    ├── source-audio.webm   yt-dlp 下载的原始 WebM 音频
    └── gemini-audio.ogg    ffmpeg -c:a copy 生成的 OGG
```

未指定 `-o` 时，默认写入：

```text
~/Documents/Gemini-ASR/来源标识-时间戳/
```

任务结束时，终端会打印 `transcript.md` 和任务目录的完整路径。

## 本次实测命令

```sh
gemini-asr transcribe \
  'https://www.youtube.com/watch?v=zKmxAB9OfYM' \
  -o "$HOME/Documents/Gemini-ASR/zKmxAB9OfYM-webm-copy-ogg-vpn-direct"
```

本次结果已写入 iPhone 上述目录，并复制回 Mac：

```text
/Users/vickers/Documents/whisper-captioner/Gemini-ASR/
zKmxAB9OfYM-webm-copy-ogg-vpn-direct/
```
