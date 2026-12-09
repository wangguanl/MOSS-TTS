"""MOSS-TTS-Local 1.7B 一次性合成（脱离 Studio 的手工验证用）。

用法：
  .\.venv\Scripts\python.exe scripts\moss_local_once.py `
      --model E:\Pro\voice-studio-data\models\MOSS-TTS-Local-Transformer `
      --text "你好，世界。" --output output.wav

说明：Studio 正式链路走 sidecar worker（backend/scripts/sidecars/moss_tts_local_worker.py），
本脚本只复现同一推理路径，便于单机排查。
"""

from __future__ import annotations

import argparse
from pathlib import Path

import torch
import torchaudio
from transformers import AutoModel, AutoProcessor


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--model", required=True)
    ap.add_argument("--codec", default=None, help="MOSS-Audio-Tokenizer 本地目录")
    ap.add_argument("--text", required=True)
    ap.add_argument("--reference", default=None)
    ap.add_argument("--output", default="output.wav")
    ap.add_argument("--max-new-tokens", type=int, default=4096)
    args = ap.parse_args()

    device = "cuda" if torch.cuda.is_available() else "cpu"
    dtype = torch.bfloat16 if device == "cuda" else torch.float32
    torch.backends.cuda.enable_cudnn_sdp(False)

    processor = AutoProcessor.from_pretrained(
        args.model, trust_remote_code=True, codec_path=args.codec
    )
    processor.audio_tokenizer = processor.audio_tokenizer.to(device)
    model = (
        AutoModel.from_pretrained(
            args.model,
            trust_remote_code=True,
            attn_implementation="sdpa",
            torch_dtype=dtype,
        )
        .to(device)
        .eval()
    )

    message = processor.build_user_message(
        text=args.text,
        reference=[args.reference] if args.reference else None,
    )
    batch = processor([[message]], mode="generation")
    input_ids = batch["input_ids"].to(device)
    attention_mask = batch["attention_mask"].to(device)

    with torch.no_grad():
        outputs = model.generate(
            input_ids=input_ids,
            attention_mask=attention_mask,
            max_new_tokens=args.max_new_tokens,
        )

    audio = None
    for msg in processor.decode(outputs):
        codes = getattr(msg, "audio_codes_list", None) or []
        if codes:
            audio = codes[0]
            break
    if audio is None:
        raise SystemExit("模型没有产出音频")

    out = Path(args.output)
    out.parent.mkdir(parents=True, exist_ok=True)
    torchaudio.save(str(out), audio.detach().cpu().unsqueeze(0), int(processor.model_config.sampling_rate))
    print(f"saved: {out.resolve()}")


if __name__ == "__main__":
    main()
