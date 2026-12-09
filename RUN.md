# 运行命令

- 项目：MOSS-TTS（OpenMOSS/MOSS-TTS，本机 fork `wangguanl/MOSS-TTS`，分支 `local-custom`）
- 生成时间：2026-10-28
- 运行方式：直接运行（uv + 本机 CUDA；无 docker-compose 多服务栈）
- 硬件评估：**满足**（1.7B 两档约 6GB；8B Q4 llama.cpp 官方 8GB 档，实测约 5.6GB）

## 硬件评估

| 项 | 项目要求 | 本机 |
|---|---|---|
| GPU | NVIDIA CUDA；8B PyTorch bf16 需 ≈16GB+ | RTX 4080 **16GB** |
| Local 1.7B | bf16 权重 ≈3.4GB + audio tokenizer | 约 6GB，满足 |
| Realtime 1.7B | 1.7B + 200M 局部 Transformer + codec | 约 6GB，满足 |
| Delay 8B Q4 | 官方 8GB 显存档（llama.cpp + ONNX） | 实测约 5.6GB，满足 |
| 内存 | 未写死 | 31.8GB 总量 / 空闲 13.6GB |
| 磁盘 | 权重约 15GB | E: 240GB 空闲，足够 |

结论：三档全部通过硬件门槛；Studio 侧按重引擎互斥，一次只常驻一档。

## 环境准备

```powershell
$env:HF_ENDPOINT = 'https://hf-mirror.com'
$env:UV_INDEX_URL = 'https://pypi.tuna.tsinghua.edu.cn/simple'
cd E:\AI\local-voice\MOSS-TTS

uv venv --python 3.12 .venv
# 注意：官方 torch-runtime extra 硬钉 torchcodec==0.8.1，该版本无 Windows wheel。
# 因此不装 extra，torch / transformers 显式安装：
uv pip install --torch-backend cu128 -e ".[llama-cpp-onnx,llama-cpp-torch]" `
  torch==2.9.1 torchaudio==2.9.1 transformers==5.0.0 "accelerate>=1.10.1"

# 权重（约 22GB，全部落 voice-studio-data/models）
$models = 'E:\Pro\voice-studio-data\models'
hf download OpenMOSS-Team/MOSS-TTS-Local-Transformer --local-dir "$models\MOSS-TTS-Local-Transformer"
hf download OpenMOSS-Team/MOSS-TTS-Realtime         --local-dir "$models\MOSS-TTS-Realtime"
hf download OpenMOSS-Team/MOSS-Audio-Tokenizer      --local-dir "$models\MOSS-Audio-Tokenizer"
hf download OpenMOSS-Team/MOSS-Audio-Tokenizer-ONNX --local-dir "$models\MOSS-Audio-Tokenizer-ONNX"

# ⚠ MOSS-TTS-GGUF 在 HF 上需要审批（hf 侧 Access denied），改用 ModelScope 镜像：
.\.venv\Scripts\python.exe -m pip install modelscope
.\.venv\Scripts\modelscope.exe download --model openmoss/MOSS-TTS-GGUF `
  --local_dir "$models\MOSS-TTS-GGUF" `
  --include 'lm_heads/*' 'tokenizer/*' 'embeddings/*' 'MOSS_TTS_Q4_K_M.gguf'
```

### Q4 档额外步骤（llama.cpp，本机已全部完成）

1. CUDA Toolkit 13.4 已装到 `C:\Program Files\NVIDIA GPU Computing Toolkit\CUDA\v13.4`
   （winget 走 DeliveryOptimization 下载卡 0 字节，改用
   `https://developer.download.nvidia.com/compute/cuda/13.4.1/local_installers/cuda_13.4.1_windows_x86_64.exe`
   → 自动跳 `developer.download.nvidia.cn`，用 `curl -L` 下载后 `-s` 静默安装）。
2. llama.cpp 已 clone 到 `E:\AI\local-voice\llama.cpp`，CUDA 版构建在 `build2`：
   ```powershell
   # 必须在 VS 2022 Build Tools 环境里，并显式设 CUDA_PATH（否则 MSBuild 报 Toolkit dir ''）
   Import-Module "C:\Program Files (x86)\Microsoft Visual Studio\2022\BuildTools\Common7\Tools\Microsoft.VisualStudio.DevShell.dll"
   Enter-VsDevShell -VsInstallPath "C:\Program Files (x86)\Microsoft Visual Studio\2022\BuildTools" -SkipAutomaticLocation -DevCmdArguments '-arch=x64'
   $cuda='C:\Program Files\NVIDIA GPU Computing Toolkit\CUDA\v13.4'
   $env:CUDA_PATH=$cuda; $env:CUDA_PATH_V13_4=$cuda; $env:Path="$cuda\bin;$env:Path"
   cmake -S E:\AI\local-voice\llama.cpp -B E:\AI\local-voice\llama.cpp\build2 `
     -G "Visual Studio 17 2022" -A x64 -DGGML_CUDA=ON -DCMAKE_BUILD_TYPE=Release -DCUDAToolkit_ROOT="$cuda"
   cmake --build E:\AI\local-voice\llama.cpp\build2 --config Release -j 12
   ```
3. C bridge 已编译到仓外 `E:\Pro\voice-studio-data\models\MOSS-TTS-bridge\libbackbone_bridge.so`
   （PE DLL 用 `.so` 后缀，Python `ctypes.CDLL` 可直接加载）：
   ```powershell
   cl /nologo /LD /O2 /I"E:\AI\local-voice\llama.cpp\include" /I"E:\AI\local-voice\llama.cpp\ggml\include" `
      "E:\AI\local-voice\MOSS-TTS\moss_tts_delay\llama_cpp\backbone_bridge.c" `
      /link /LIBPATH:"E:\AI\local-voice\llama.cpp\build2\src\Release" `
            /LIBPATH:"E:\AI\local-voice\llama.cpp\build2\ggml\src\Release" llama.lib ggml.lib `
      /OUT:"E:\Pro\voice-studio-data\models\MOSS-TTS-bridge\libbackbone_bridge.so"
   ```
   运行时需把 `build2/bin/Release` 与 CUDA `bin` 加进 DLL 搜索目录（worker 已按
   `MOSS_LLAMA_DLL_DIR` 分号拆分处理）。

## 启动

- 推荐：`pwsh -NoProfile -File .\start.ps1`（交互选择；日常 Studio 会自动拉起 sidecar，本脚本仅作脱离 Studio 的手工验证）
- 等价手动命令：

```powershell
# RealTime 1.7B FastAPI（上游会话接口，默认 8083）
.\.venv\Scripts\python.exe moss_tts_realtime\fast_api.py `
  --model_path "$env:MODELS\MOSS-TTS-Realtime" `
  --tokenizer_path "$env:MODELS\MOSS-TTS-Realtime" `
  --codec_model_path "$env:MODELS\MOSS-Audio-Tokenizer" --port 8083

# Delay 8B Q4（CLI 一次性）
.\.venv\Scripts\python.exe -m moss_tts_delay.llama_cpp `
  --config configs\llama_cpp\default.yaml --text "你好世界！" --output output.wav

# Local 1.7B：Studio 走 sidecar worker；手工验证用 scripts\moss_local_once.py
```

## 验证

- Studio：`/moss-tts` 页三个 Tab 各自「启动 → 合成」出可播放 wav，日志无 CUDA OOM。
- Realtime FastAPI：`GET /health` 返回 200；session start/push/audio/close 能取到 PCM。
- Q4 CLI：退出码 0，`output.wav` 可播放；`nvidia-smi` 峰值 ≤7GB。

## 备注

- 分支 `local-custom`；本文件与 `start.ps1` 为本机记录，默认不提交。
- `onnxruntime` 当前为 CPU 版；如需 GPU 音频解码再装 `onnxruntime-gpu`（需匹配 CUDA/cuDNN），否则保持 `use_gpu_audio: false` 或接受 CPU 解码开销。
- Windows 无 flash-attn：PyTorch 两档固定 SDPA。
- 长文本靠 `max_new_tokens` 截断；8B Q4 用 `configs/llama_cpp/default.yaml` 的 `max_new_tokens`。
