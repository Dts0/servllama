<div align="center">
  <img src="assets/app_icon.svg" alt="ServLlama icon" width="112" />
  <h1>ServLlama</h1>
  <p><strong>An Android AI app supporting local and cloud models</strong></p>
  <p>
    <a href="https://github.com/ArkaneFans/servllama/releases">
      <img alt="Download the latest releases" src="https://img.shields.io/badge/Download-Latest_Releases-3DDC84?style=for-the-badge&logo=android&logoColor=white" />
    </a>
  </p>

  <p><strong>English</strong> | <a href="README_ZH.md">简体中文</a></p>
  <p>
    <a href="#quick-start">Quick Start</a> &middot;
    <a href="#features">Features</a> &middot;
    <a href="https://github.com/ArkaneFans/Servllama/issues">Feedback</a>
  </p>
</div>

## Overview

ServLlama is an open-source Android AI app that integrates local models and cloud providers in one place. You can chat offline with models on your device, or connect your own API service. ServLlama can also turn your phone into an OpenAI-compatible local LLM server for other apps on the same device or local network. The Voice Workshop provides offline transcription and speech synthesis.

## Screenshots

<p align="center">
  <img src="docs/Screenshot1.jpg" alt="ServLlama screenshot 1" width="200" />
  <img src="docs/Screenshot2.jpg" alt="ServLlama screenshot 2" width="200" />
  <img src="docs/Screenshot3.jpg" alt="ServLlama screenshot 3" width="200" />
  <img src="docs/Screenshot4.jpg" alt="ServLlama screenshot 4" width="200" />
</p>

## Download

Download the APK from [GitHub Releases](https://github.com/ArkaneFans/servllama/releases).

> **Experimental release:** ServLlama 2.0 is currently experimental. If you encounter any issues, please report them through [GitHub Issues](https://github.com/ArkaneFans/servllama/issues).

| Requirement | Supported |
| --- | --- |
| Platform | Android 9 (API 28) or later |
| Device architecture | 64-bit ARM (`arm64-v8a`) |
| Local models | Enough storage and memory for the models you choose |

Local LLMs and offline speech work without an internet connection after their models are installed. Cloud providers, web search, remote MCP services, and model downloads require network access. Start with a smaller local model if you are unsure what your phone can handle.

## Quick Start

After installing the app, choose a starting point below. You can use local and cloud models in the same app.

### Chat with a cloud model

1. Open **Settings → Providers**. Configure a preset provider or tap **+** to add your own service, then enter its API URL and API Key.
2. Fetch the provider's model list or add a model manually, and make sure the provider is enabled.
3. Select a model in the chat input bar and start a conversation. To keep different roles separate, create an assistant with its own instructions and model.

Cloud chat does not require starting the local server.

### Chat with a local model

1. Open **Models** from the sidebar. Use **Discover** to download a GGUF or MNN model, or tap **+** to import a local model.
2. Select the installed local model in the chat model picker. ServLlama loads it and starts the local service.
3. Start chatting. For vision-capable GGUF models, also download or import a compatible projector (`mmproj`).

#### MobiInfer on Snapdragon SM8850

In the signed `dev_gui` APK, stop the active engine and select **MobiInfer** on the server page. Download the dedicated Qwen4-35B-A3B HQ2 package (23.79 GB), select it, and start with a 4096-token context. This text-only engine requires Android 12 or later and listens on loopback. Existing GGUF files remain available under llama.cpp. See the [device test and licensing notes](native/mobiinfer/README.md).

Under **Server config → Hexagon NPU**, context length (512 to 262144 tokens) is shared with llama.cpp. Target KV precision and memory budget are specific to MobiInfer. Start with Auto. F16 stops at 32K; above 128K the runtime attempts experimental Flash KV streaming and needs extra storage. Restart the server after changing these settings.

#### Chat context and speculative decoding

The context ring updates with the unsent draft, conversation history and streamed output. '~' marks estimates; backend-reported usage for the latest request replaces estimates when available. Cached prompt tokens are included in the input and are not counted twice. Unestimated image content is indicated; servers without a trusted context limit show token counts rather than a percentage. This is the conversation/request context, not total server KV-memory occupancy.

Open **Server config → Speculative decoding** and restart the engine after editing. llama.cpp and MobiInfer retain independent settings.

- llama.cpp (pinned v1.2.0): Manual retains existing custom arguments. Explicit modes expose disabled, MTP, a small draft model, the DFlash family, DFlash2, DSpark and N-gram Mod. MTP may use a target GGUF containing NextN tensors or a matching exported MTP head. N-gram Mod needs no separate model. DFlash2 and DSpark require paired drafts with the corresponding selector or Markov head.
- MobiInfer (pinned v0.5.15, dedicated HQ2 package): Auto uses the bundled DFlashSpine. You may explicitly use it, disable speculation, or select a DFlash2/DSpark GGUF trained for this exact target. The HQ2 main model has no MTP head. Draft depth defaults to 0 (native policy) with a requested 1–6 otherwise; llama.cpp offers 1–16 (default 3). Training block size, memory and native policies may further constrain depth.
- Choose a single draft GGUF from the model library or browse an accessible path; a second copy inside HQ2 is unnecessary. Keep the selected file accessible. Header metadata, tokenizer and basic shape checks cannot prove that a draft was trained on the exact target. Explicit modes also verify native activation at launch and reject known incompatibility/fallback. External MobiInfer drafts still need real SM8850 device testing.
- The pinned runtimes have DSpark but no verified independent DSpark2 type or specific compatible DSpark2 checkpoint. The filename alone is not evidence. Other llama.cpp speculation methods remain available through Manual.

#### Qwen4-35B-A3B and split GGUF models

Choose Hugging Face in **Discover** and search for [unsloth/Qwen4-35B-A3B-GGUF](https://huggingface.co/unsloth/Qwen4-35B-A3B-GGUF). Select one quantization to download all its shards. For local import, select all shards of one quantization together and keep their original names. For an external model, keep all shards together in one directory and select any one of them. Choose the vision projector separately and omit MTP draft files.

Under **Server config → Advanced**, turn on **Use mmap**, set **Load on demand from storage**, then reload the model. **Auto** reads supported tensors on demand only above 4 GiB. **Enable** reads rows of the Qwen4 n-gram table as needed. **Disable** increases resident memory requirements. Reads use the storage holding the imported files, typically internal flash on Android. Other weights and the KV cache still need RAM. Start with CPU and a short context.

With the `dev_gui` CPU APK, turn on **Preload weights and read n-grams on demand (experimental)**, then set **Weight preload budget**. Choose 0.5–24 GiB in 0.5 GiB steps. Dense and shared weights take priority. The remaining weights use mmap. **All main weights** retains the previous full preload mode. Qwen4’s n-gram table remains file-backed in both modes.

**Preload frequently used experts first** defaults to on for partial CPU preloading. Use the MoE model for a few typical conversations, then unload and reload it. The loader spends the remaining budget on individual experts ranked by historical usage across layers. The `.experts.bin` file next to the first GGUF shard contains counts and model validation data only. Disable the option and reload to stop recording and using these counts while keeping the file.

For measured hit rates, enable logging, set the server log level to **Debug** and reload. Search the server log for `hot experts:`. The server reports preloads by layer, 32-step decode windows, prompt and decode totals, the first 32 steps versus all later steps and the last 32 steps, and per-layer hit rates. A hit requires all projections of the routed expert to be preloaded. Mapped weights can still be in the OS page cache. The first output usually comes from the prompt pass, so 96 generated tokens generally give 95 decode steps.

Reload the model after each change. The global llama.cpp preload switch defaults to off and preserves the two settings above. The budget covers only preloaded weights. Mapped pages, KV cache and scratch buffers also consume memory. Android can swap pages or stop the process under pressure.

### Use offline speech

1. Open **Voice Workshop** from the sidebar, then open **Speech models** and install a transcription or speech synthesis model through **Discover**.
2. Select the corresponding model. Record or import audio to transcribe it, or enter text to synthesize speech.
3. Review the result, insert a transcript into a chat draft, or export text and audio.

## Features

### Chat and Assistants

- **Local and cloud models:** support OpenAI-compatible, Anthropic, and Gemini APIs alongside on-device GGUF and MNN models.
- **Your own assistants:** give each assistant a name, instructions, model, generation settings, and enabled tools.
- **Conversation management:** streaming replies, collapsible reasoning with adjustable thinking depth, Markdown and code blocks, image input for vision models, conversation search, drafts, message editing, and reply versions.

### Local Models and Serving

- **Two inference engines:** [llama.cpp](https://github.com/ggml-org/llama.cpp) for GGUF files, and [MNN](https://github.com/alibaba/MNN) for complete MNN model directories.
- **Model discovery and downloads:** browse featured models or search Hugging Face and ModelScope; pause, resume, retry, and switch download sources.
- **Model management:** copy-import or reference external model paths directly without duplicating files, plus rename, delete, configuration, and compatible `mmproj` vision projectors for GGUF models.
- **A server on your phone:** publish a local model to other clients, with configurable ports, loopback or LAN access, optional API-key authentication, and foreground service notifications.

### Tools, Skills, and MCP

- **Built-in tools:** web search (Bing, DuckDuckGo, Tavily, SearXNG, and DeepSeek), current time, and prompts that let the model ask you for clarification.
- **Skills:** import Markdown or ZIP packages, or paste skill instructions, and enable them for an assistant. Skills provide instructions and resources; packaged scripts are not executed.
- **Remote MCP:** connect HTTP/SSE MCP servers, discover their tools, and manage which tools an assistant can use. Tool calls have visible records and approval prompts where required.

Tool use requires a model that supports tool calling. Local shell execution and stdio MCP servers are not supported.

### Offline Voice Workshop

- **Speech to text:** record or import audio, review and edit transcripts, and export TXT. Subtitle export is available when the model provides reliable timestamps.
- **Text to speech:** synthesize text locally, preview the result, and export WAV audio.
- **Chat integration:** insert transcribed text into a draft and read assistant replies aloud. Speech jobs keep their results and can run alongside a local LLM.

### Everyday Use

- **Local data:** conversations, drafts, configuration, and speech results are stored on your device.
- **Appearance and navigation:** light and dark themes, Chinese and English interfaces, and a sidebar for assistants, history, models, services, and settings.
- **Diagnostics:** view, filter, copy, and export application and runtime logs when troubleshooting.

## Connect Another AI Client

Open **Server**, choose the engine and model, and start the service. Use the address shown on that page when configuring another OpenAI-compatible client.

| Client setting | Value |
| --- | --- |
| API Base URL on the same phone | `http://127.0.0.1:8080/v1` with the default port |
| API Base URL on another device | `http://<phone-ip>:<port>/v1`; enable listening on all interfaces first |
| API Key | The key configured for your local server, if authentication is enabled |
| Model ID | The ID returned by `GET /v1/models` |

Both engines support `GET /v1/models` and `POST /v1/chat/completions`, including streaming replies. Additional llama-server-specific endpoints depend on the active engine. Only one local LLM runs at a time; publishing a model for other clients and choosing a chat model are separate settings.

## Architecture


<p align="center">
  <img src="docs/architecture.svg" alt="ServLlama architecture" width="100%" />
</p>


## Usage and Privacy Notes

- **Offline vs. online boundaries:** installed local LLMs and offline speech work completely offline; cloud providers, web search, and remote MCP send the inputs required for their tasks to the services you configure.
- **On-device speech:** recording and transcription run locally without auto-uploading audio or sending chat messages. Speech is an in-app feature and is not exposed as an HTTP API endpoint.
- **Protect LAN access:** listening on all interfaces exposes your local server to other devices on the same Wi-Fi, hotspot, or VPN. Set an API key and use a trusted network.
- **Background limits:** if Android stops the local server in the background, allow notifications and background activity and adjust battery optimization as needed.
- **Model and hardware differences:** vision, tool calling, hardware acceleration (OpenCL / Vulkan / Hexagon), and output quality depend on the model and device. Initial loading or hardware tuning can take time; switch to CPU or higher precision if output is unreliable, and review model licenses before downloading.

## Feedback and Contribution

Report bugs and suggestions through [GitHub Issues](https://github.com/ArkaneFans/Servllama/issues). Include your app version, phone model, Android version, model/backend, and reproduction steps. Remove API keys and private content before sharing logs.

For source development, see [AGENTS.md](AGENTS.md). Native preparation is documented in [the llama.cpp build notes](patches/llama.cpp/README.md) and [the speech build script](tool/build_speech_native.ps1); the MNN plugin is maintained in [mnn_engine](https://github.com/ArkaneFans/mnn_engine). Detailed feature and technical documents live in [docs/engineering](docs/engineering).

Branch pushes and pull requests run automated tests. Pushes to `dev_gui` also produce an ARM64 CPU test APK under **Artifacts** in GitHub Actions. See the [CI guide](.github/CI.md) for verification and test signing.

## Acknowledgements

- [llama.cpp](https://github.com/ggml-org/llama.cpp), [MNN](https://github.com/alibaba/MNN), and [mnn_engine](https://github.com/ArkaneFans/mnn_engine) for local LLM inference.
- [sherpa-onnx](https://github.com/k2-fsa/sherpa-onnx) and [CrispASR](https://github.com/CrispStrobe/CrispASR) for offline speech.
- [Kelivo](https://github.com/Chevey339/kelivo) and [RikkaHub](https://github.com/re-ovo/rikkahub) for inspiration in chat interaction and information organization.
- [Linux DO Community](https://linux.do/).

## License

ServLlama is released under the [GNU Affero General Public License v3.0](LICENSE). Third-party components and models retain their respective licenses.
