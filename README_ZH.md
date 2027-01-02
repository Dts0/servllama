<div align="center">
  <img src="assets/app_icon.svg" alt="ServLlama 图标" width="112" />
  <h1>ServLlama</h1>
  <p><strong>一个支持本地大模型和云端模型的Android AI应用</strong></p>
  <p>
    <a href="https://github.com/ArkaneFans/servllama/releases">
      <img alt="下载最新版本" src="https://img.shields.io/badge/%e4%b8%8b%e8%bd%bd%e6%9c%80%e6%96%b0%e7%89%88%e6%9c%ac-Android-3DDC84?style=for-the-badge&logo=android&logoColor=white" />
    </a>
  </p>

  <p><a href="README.md">English</a> | <strong>简体中文</strong></p>
  <p>
    <a href="#快速开始">快速开始</a> ·
    <a href="#功能特性">功能特性</a> ·
    <a href="https://github.com/ArkaneFans/Servllama/issues">问题反馈</a>
  </p>
</div>

## 项目简介

ServLlama 是一款开源 Android AI 应用，把本地模型和云端供应商整合在同一个应用里。你可以直接用手机上的模型离线聊天，也可以接入自己的 API 服务，还能把手机变成一台 OpenAI 兼容的本地大模型服务器，供本机或局域网内的其他客户端调用。内置的语音工坊同时提供离线语音转文字与文字转语音。

## 应用截图

<p align="center">
  <img src="docs/Screenshot1.jpg" alt="ServLlama 应用截图 1" width="200" />
  <img src="docs/Screenshot2.jpg" alt="ServLlama 应用截图 2" width="200" />
  <img src="docs/Screenshot3.jpg" alt="ServLlama 应用截图 3" width="200" />
  <img src="docs/Screenshot4.jpg" alt="ServLlama 应用截图 4" width="200" />
</p>

## 下载安装

从 [GitHub Releases](https://github.com/ArkaneFans/servllama/releases) 下载 APK 并安装。

> **注：** 当前 ServLlama 2.0 为实验版本，如遇到问题，欢迎通过 [GitHub Issues](https://github.com/ArkaneFans/servllama/issues) 反馈。

| 项目 | 要求 |
| --- | --- |
| 系统 | Android 9（API 28）及以上 |
| 设备架构 | 64 位 ARM（`arm64-v8a`） |
| 本地模型 | 足够容纳并运行所选模型的存储空间和内存 |

安装好模型后，本地大模型和离线语音无需联网即可使用。云端供应商、联网搜索、远程 MCP 和模型下载需要网络连接。如果不确定设备能运行多大的模型，建议先从小模型开始。

## 快速开始

安装后，可以从以下任一种方式开始；本地与云端模型可以在同一个应用中使用。

### 使用云端模型聊天

1. 打开 **设置 → 供应商**，配置预设供应商，或点击 **+** 添加自己的服务，填写 API 地址与 API Key。
2. 获取供应商的模型列表，或手动添加模型，并确保供应商已启用。
3. 在聊天输入栏选择模型，开始对话。需要区分不同角色时，可以新建助手，为其配置独立的指令和模型。

云端聊天不需要启动本地服务器。

### 使用本地模型聊天

1. 从侧栏打开 **模型库**，通过 **发现模型** 下载 GGUF 或 MNN 模型，或点击 **+** 导入本地模型。
2. 在聊天模型选择器中选择已安装的本地模型，应用会加载模型并启动本地服务。
3. 开始聊天。使用支持视觉的 GGUF 模型时，还需下载或导入匹配的投影器（`mmproj`）。

#### 骁龙 SM8850 上的 MobiInfer

在 `dev_gui` 签名测试包中，先停止当前引擎，在服务页切换至 **MobiInfer**，下载并选择 Qwen4-35B-A3B HQ2 专用模型包（23.79 GB）。建议以 4096 个 token 的上下文启动。该引擎需要 Android 12 及以上版本，仅支持本机文本推理。原有 GGUF 模型可继续在 llama.cpp 中使用。详见[真机测试与许可说明](native/mobiinfer/README.md)。

在 **服务器配置 → Hexagon NPU** 中可调整与 llama.cpp 共用的上下文长度（512～262144），并单独设置 MobiInfer 主模型的 KV 缓存精度和内存预算。建议先选自动，超过 32K 时不能选 F16。超过 128K 将尝试实验性 Flash KV 流式卸载，需要额外存储空间。修改后重启服务生效。

#### 聊天上下文与投机解码

聊天输入栏的上下文圆环会随未发送文字、对话历史和正在生成的回复更新。~ 表示估算（不等同于模型分词和模板的精确长度）；若服务返回实际 usage，则按最近一次请求的输入和输出 token 统计。缓存命中 token 仍属于输入，不重复计算。图片等无法准确估算的部分会明确标注；不提供可信上下文上限的服务仅显示 token 数。这里显示的是本次对话/请求的上下文，不等同于服务器总 KV 内存占用。

进入 **服务器配置 → 投机解码**，修改后重启服务。llama.cpp 和 MobiInfer 独立保存选择。

- llama.cpp（固定 v1.2.0）：**手动**保留已有自定义参数；也可显式选择关闭、MTP、独立小草稿模型、DFlash 系列、DFlash2、DSpark 或 N-gram Mod。MTP 主模型含 NextN 头时可不选草稿，也可选匹配的 MTP 头 GGUF；N-gram Mod 不需要额外模型。DFlash2 和 DSpark 需要分别带选择器和 Markov 头的配对草稿。
- MobiInfer（固定 v0.5.15、HQ2 专用包）：默认自动使用包内 DFlashSpine；可显式使用 DFlashSpine、关闭，或选择为该主模型配对训练的 DFlash2/DSpark GGUF。HQ2 主模型没有 MTP 头，故不提供 MTP。草稿深度默认 0（后端策略），可请求 1～6；llama.cpp 可请求 1～16（默认 3）。原生后端、模型训练块大小和内存条件仍限制深度。
- 独立草稿请选择单文件 GGUF（可从模型库选，也可直接浏览可读文件路径）；不需要另行复制到 HQ2 模型包目录。选定后请勿移动、重命名或删除草稿。应用会检查 GGUF 的头结构、词表和基本形状，但仍需确保草稿是针对相同主模型训练的。显式模式启动时还会核验原生解码器是否实际启用，不会在检测到不匹配或降级后继续假装成功。MobiInfer 的外部草稿需在真实 SM8850 设备上进一步测试。
- 当前固定版仅有真正的 DSpark 模式；尚没有确认独立的 DSpark2 类型或特定兼容模型。文件名不是判断依据。其它已支持的 llama.cpp 投机方式仍可通过手动模式使用。

#### Qwen4-35B-A3B 与分片 GGUF

在 **发现模型** 中选择 Hugging Face，搜索 [unsloth/Qwen4-35B-A3B-GGUF](https://huggingface.co/unsloth/Qwen4-35B-A3B-GGUF)，选择一个量化版本即可下载整组分片。本地导入时请一次选齐同一量化版本的所有分片，保留原文件名。使用外部模型时，把所有分片放在同一目录，选择任意一片即可。视觉投影器另选，MTP 草稿文件无需导入。

在 **服务器配置 → 高级** 中启用 **使用 mmap 内存映射**，再设置 **从存储按需读取**。重新加载模型后生效。默认的「自动」仅对超过 4 GiB 的受支持张量按需读取。「开启」会让 Qwen4 的 n-gram 嵌入表按需从模型文件读取。「关闭」会增加常驻内存需求。该设置使用应用保存模型的存储设备，手机上通常为内置闪存。其余权重和 KV 缓存仍需内存，建议先用 CPU 和较短上下文测试。

使用 `dev_gui` 的 CPU 版 APK 时，在同一页面打开 **主体载入内存，n-gram 按需读取（实验）**，再设置 **主体预加载量**。可选 0.5～24 GiB，步长为 0.5 GiB。程序优先预加载密集和共享权重，未选中的权重通过 mmap 读取。选 **全部主体权重** 可沿用原来的全量预加载方式。两种模式下，Qwen4 的 n-gram 表均从 GGUF 文件按需读取。

选择部分预加载后，**优先预加载常用专家** 默认开启。第一次用 MoE 模型完成几次日常对话，然后卸载并重新加载同一模型。程序会用剩余的预加载预算，按各层专家的历史使用次数从高到低加载权重。统计保存在首个 GGUF 分片旁的 `.experts.bin` 文件中，不含对话内容。关闭此选项并重载后，程序会停止记录和使用统计，保留已有文件。

要查看实际命中率，打开 **日志启用**，将 **日志级别** 设为 **调试** 并重载模型。在服务日志中搜索 `hot experts:`。`preload layer=` 显示逐层预加载数量，`decode=` 每 32 个解码步记录一次速度和命中率。请求结束时查看 `summary`（提示词与解码）、`compare`（前 32 步、其后全部、最后 32 步）、`lowest`（命中率最低的层）及逐层明细。命中表示所需的专家权重都已预加载。mmap 回退也可能由系统页缓存满足。首个输出通常来自提示词计算，生成 96 个 token 时通常有 95 个解码步。

每次更改后请重新加载模型。主体预加载开关对所有 llama.cpp 模型生效，默认关闭，关闭后恢复原有的 mmap 和按需读取设置。预算只限制预加载的权重，已读取的映射页面、KV 缓存和计算缓冲区也会占用内存。Android 仍可能换出页面或终止进程。

### 使用离线语音

1. 从侧栏打开 **语音工坊**，进入 **语音模型**，通过 **发现模型** 安装转录或语音合成模型。
2. 选择对应模型，录音或导入音频进行转录，也可以输入文本合成语音。
3. 查看结果，将转录文本插入聊天草稿，或导出文本与音频。

## 功能特性

### 聊天与助手

- **本地与云端模型**：支持 OpenAI 兼容、Anthropic 和 Gemini API，也支持设备上的 GGUF 与 MNN 模型。
- **自定义助手**：为每个助手设置名称、指令、模型、生成参数和启用的工具。
- **对话管理**：流式回复、可折叠的思考过程与思考深度调节、Markdown 与代码块、视觉模型图片输入，以及会话搜索、草稿、消息编辑和多版本回复。

### 本地模型与服务

- **双推理引擎**：[llama.cpp](https://github.com/ggml-org/llama.cpp) 用于 GGUF 文件，[MNN](https://github.com/alibaba/MNN) 用于完整的 MNN 模型目录。
- **模型发现与下载**：浏览精选模型，或搜索 Hugging Face 与魔搭 ModelScope；支持暂停、继续、重试与切换下载来源。
- **模型管理**：支持复制导入或直接引用手机上的外部模型目录，支持重命名、删除、参数配置，以及为 GGUF 视觉模型管理匹配的投影器（`mmproj`）。
- **手机上的模型服务器**：向其他客户端提供本地模型服务，支持自定义端口、仅本机或局域网访问、可选 API Key 认证，以及前台服务通知。

### 工具、技能与 MCP

- **内置工具**：联网搜索（支持 Bing、DuckDuckGo、Tavily、SearXNG 与 DeepSeek）、查询当前时间，以及向你提问确认信息。
- **技能**：导入 Markdown 或 ZIP 技能包，也可以粘贴技能指令，再为助手启用。技能提供指令与资源，不执行包内脚本。
- **远程 MCP**：连接 HTTP/SSE MCP 服务，发现其工具并管理助手的使用权限。工具调用有可查看的记录，需要确认的操作会请求审批。

工具调用需要模型本身支持；当前不提供本地 Shell 执行或 stdio MCP 服务。

### 离线语音工坊

- **语音转文字**：录音或导入音频，查看与修订转录文本，导出 TXT；模型提供可靠时间戳时支持字幕导出。
- **文字转语音**：在设备上合成语音、试听结果，并导出 WAV 音频。
- **与聊天联动**：将转录文本插入草稿，朗读助手回复。语音任务保留结果，也可与本地大模型同时运行。

### 日常体验

- **本地数据**：对话、草稿、配置和语音结果保存在设备上。
- **外观与导航**：浅色与深色主题、中英文界面，通过侧栏访问助手、历史、模型、服务和设置。
- **问题诊断**：查看、筛选、复制与导出应用和运行日志，便于排查问题。

## 连接其他 AI 客户端

打开 **服务器**，选择推理引擎与模型并启动服务，再将页面显示的地址填入其他支持 OpenAI 兼容接口的客户端。

| 客户端配置 | 填写内容 |
| --- | --- |
| 同一手机上的 API Base URL | 默认端口下为 `http://127.0.0.1:8080/v1` |
| 其他设备上的 API Base URL | `http://<手机IP>:<端口>/v1`，需先开启监听所有网络接口 |
| API Key | 本地服务器中配置的密钥；未启用认证时无需提供 |
| 模型 ID | `GET /v1/models` 返回的模型 ID |

两种引擎都支持 `GET /v1/models` 和 `POST /v1/chat/completions`，包括流式回复；llama-server 的其他专有接口取决于当前引擎。同一时间只运行一个本地大模型，供其他客户端使用的服务模型与聊天模型的选择是独立设置。

## 架构


<p align="center">
  <img src="docs/architecture.svg" alt="ServLlama 架构" width="100%" />
</p>


## 使用与隐私说明

- **离线与联网边界**：云端供应商、联网搜索和远程 MCP 会向你配置的服务发送必要请求内容，请选择可信的服务；已安装的本地大模型与离线语音可完全断网运行。
- **语音仅在本机处理**：录音与转录都在设备端完成，不会自动上传或发送到聊天；语音功能仅限应用内使用，不对外提供 HTTP 语音接口。
- **局域网访问安全**：开启监听所有网络接口后，同一 Wi-Fi、热点或 VPN 下的设备都可以访问本机服务，请务必设置 API Key 并在可信网络下使用。
- **系统后台限制**：若服务在后台被系统终止，请允许通知与后台运行权限，并按需关闭电池优化。
- **硬件与模型差异**：视觉、工具调用、硬件加速（OpenCL / Vulkan / Hexagon）和输出质量取决于具体模型与机型；首次加载或硬件调优可能较慢，输出异常时可切换 CPU 或更高精度。下载模型前请确认其许可证。

## 反馈与参与

欢迎通过 [GitHub Issues](https://github.com/ArkaneFans/Servllama/issues) 反馈问题与建议。反馈时请提供应用版本、手机型号、Android 版本、模型与后端，以及复现步骤；分享日志前请去除 API Key 和私人内容。

源码开发约定见 [AGENTS.md](AGENTS.md)。原生产物准备可参考 [llama.cpp 构建说明](patches/llama.cpp/README.md) 与 [语音构建脚本](tool/build_speech_native.ps1)，MNN 插件在 [mnn_engine](https://github.com/ArkaneFans/mnn_engine) 独立维护。功能与技术文档统一放在 [docs/engineering](docs/engineering)。

推送分支或提交 PR 会自动运行测试。推送到 `dev_gui` 还会生成 ARM64 CPU 测试 APK，可在 GitHub Actions 对应运行的 **Artifacts** 中下载。固定测试签名和校验步骤见 [CI 说明](.github/CI.md)。

## 致谢

- [llama.cpp](https://github.com/ggml-org/llama.cpp)、[MNN](https://github.com/alibaba/MNN) 与 [mnn_engine](https://github.com/ArkaneFans/mnn_engine)：本地大模型推理。
- [sherpa-onnx](https://github.com/k2-fsa/sherpa-onnx) 与 [CrispASR](https://github.com/CrispStrobe/CrispASR)：离线语音能力。
- [Kelivo](https://github.com/Chevey339/kelivo) 与 [RikkaHub](https://github.com/re-ovo/rikkahub)：聊天交互与信息组织的设计参考。
- [Linux DO Community](https://linux.do/) 。

## 开源许可

ServLlama 基于 [GNU Affero General Public License v3.0](LICENSE) 开源，第三方组件与模型分别遵循各自的许可证。
