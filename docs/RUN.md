# 运行命令

- 项目：MOSS-TTS（OpenMOSS/MOSS-TTS）
- 生成时间：2026-09-08
- 运行方式：直接运行（官方推荐 `uv` + PyTorch CUDA，或 llama.cpp 无 Torch）
- 硬件评估：**有压力**（已停止安装 / 下载 / 启动，等待确认）

## 硬件评估结论

| 项 | 本机 | 项目要求 / 依据 |
|---|---|---|
| GPU | RTX 4080 16GB | 官方：llama.cpp 路径下 **8B 可跑 8GB**；PyTorch 全精度 8B bf16 权重约 16GB，另需 KV/激活/音频 tokenizer |
| 当前占用 | 已用约 **6231 MiB**，空闲约 **10GB** | 已有占卡：F5-TTS (`:7860`)、ChatTTS (`:8080`)、另有 `app.py` |
| 内存 | 总量 31.8GB，空闲约 11.4GB | 安装/编译时偏紧，建议限制并行 |
| 磁盘 | E: 空闲约 616GB | 足够放权重与依赖 |

**为何判定「有压力」：**

1. 已有多个 TTS/WebUI 占卡，剩余显存紧张。
2. 官方旗舰 **MOSS-TTS-v1.5（8B）** 走 PyTorch bf16 在 16GB 卡上本身就很紧，再叠当前占用几乎必然 OOM。
3. 可降级路径（llama.cpp Q4 / Local 1.7B）官方可行，但属于换方案，须先征得同意。

**尚未执行：** 依赖安装、模型下载、`start.ps1` 生成与启动。

## 可选方案（请回复编号）

| 方案 | 内容 | 显存预期 | 说明 |
|---|---|---|---|
| **A（推荐）** | 先关掉占卡进程，再走 **llama.cpp + ONNX（Q4）** 跑 8B | 峰值约 6GB 级（官方 8GB 配置实测约 5.6GB） | 官方明确支持 8GB；需编译 C bridge |
| **B** | 关掉占卡后，用 **MOSS-TTS-Local-Transformer（1.7B）** + Gradio | 远低于 16GB | PyTorch 官方路径，更轻 |
| **C** | 关掉占卡后，试 **Local-Transformer-v1.5（4B）** Gradio | 中等，仍可能紧 | 质量更好，风险高于 B |
| **D** | 关掉占卡后，硬上 **MOSS-TTS-v1.5（8B）PyTorch Gradio** | 极易 OOM | 不推荐，仅在你明确要求时尝试 |
| **E** | 暂不本地跑 | — | 可用 MOSI Studio / HF Space |

## 环境准备（确认方案后再执行）

```powershell
# PowerShell 7
cd E:\pro3\MOSS-TTS

# 建议：HF 走镜像（国内探测后再定；慢则启用）
# $env:HF_ENDPOINT = 'https://hf-mirror.com'

# Python 环境
uv venv --python 3.12 .venv
.\.venv\Scripts\Activate.ps1

# 方案 B/C/D：PyTorch 运行时
uv pip install --torch-backend cu128 -e ".[torch-runtime]"

# 方案 A：无 Torch ONNX
# uv pip install -e ".[llama-cpp-onnx]"
# hf download OpenMOSS-Team/MOSS-TTS-GGUF --local-dir weights/MOSS-TTS-GGUF
# hf download OpenMOSS-Team/MOSS-Audio-Tokenizer-ONNX --local-dir weights/MOSS-Audio-Tokenizer-ONNX
# 另需按 README 编译 llama.cpp C bridge
```

ffmpeg 使用本机：`E:\Programs\ffmpeg-master-latest-win64-gpl\bin`（勿再下载）。

## 启动（确认后生成 start.ps1）

- 推荐：`pwsh -NoProfile -File .\start.ps1`
- 等价手动命令（Gradio，端口由脚本探测顺延，默认起点 7860）：

```powershell
# 方案 B 示例
uv run python clis\moss_tts_local_v1.5_app.py --port <PORT>
# 或 1.7B：改 model_path / 对应脚本

# 方案 D 示例（不推荐当前占用下直接开）
uv run python clis\moss_tts_app.py --port <PORT>

# 方案 A 示例
uv run python -m moss_tts_delay.llama_cpp `
  --config configs/llama_cpp/default.yaml `
  --text "你好世界！" --output output.wav
```

## 验证

- Gradio：浏览器打开 `http://127.0.0.1:<PORT>`，短中文合成出 wav，日志无 CUDA OOM。
- llama.cpp：命令退出码 0，生成 `output.wav` 可播放。

## 备注

- 分支：`local-custom`（`934d682`）
- 官方源：PyTorch 用 `uv --torch-backend cu128`；HF 视探测结果直连或 `hf-mirror.com`
- 当前占卡进程（可自行结束后再跑）：
  - PID 21008：`f5_tts.infer.infer_gradio` → 7860
  - PID 1060：`ChatTTS\scripts\launch_webui.py` → 8080
  - PID 26292：`python app.py`
- 本文件为本地运行记录，默认不提交 git。
