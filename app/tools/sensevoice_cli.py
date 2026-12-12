#!/usr/bin/env python3
"""SenseVoiceSmall (sherpa-onnx int8) + Silero VAD -> SRT. Used by AutoVlog speech.rs.
usage: sensevoice_cli.py <16k mono wav> <out.srt> <model dir with model.int8.onnx, tokens.txt, silero_vad.onnx>
Tags like <|ko|><|NEUTRAL|> are stripped on the Rust side (speech::clean)."""
import os
import sys

import sherpa_onnx
import soundfile as sf

wav, out, d = sys.argv[1:4]
threads = max(1, (os.cpu_count() or 2) // 2)
rec = sherpa_onnx.OfflineRecognizer.from_sense_voice(
    model=os.path.join(d, "model.int8.onnx"), tokens=os.path.join(d, "tokens.txt"),
    language="ko", use_itn=True, num_threads=threads)
cfg = sherpa_onnx.VadModelConfig()
cfg.silero_vad.model = os.path.join(d, "silero_vad.onnx")
cfg.silero_vad.min_silence_duration = 0.4
cfg.silero_vad.max_speech_duration = 8  # short enough for one burned-in subtitle line
cfg.sample_rate = 16000
vad = sherpa_onnx.VoiceActivityDetector(cfg, buffer_size_in_seconds=30)

audio, sr = sf.read(wav, dtype="float32", always_2d=True)
assert sr == 16000, sr
audio = audio[:, 0]
win = cfg.silero_vad.window_size
segs = []

def drain():
    while not vad.empty():
        s = vad.front
        st = rec.create_stream()
        st.accept_waveform(16000, s.samples)
        rec.decode_stream(st)
        segs.append((s.start / 16000, (s.start + len(s.samples)) / 16000, st.result.text))
        vad.pop()

for i in range(0, len(audio), win):
    vad.accept_waveform(audio[i:i + win])
    drain()
vad.flush()
drain()

def fmt(t):
    ms = int(round(t * 1000))
    return f"{ms // 3600000:02d}:{ms // 60000 % 60:02d}:{ms // 1000 % 60:02d},{ms % 1000:03d}"

with open(out, "w", encoding="utf-8") as f:
    for i, (a, b, t) in enumerate(segs, 1):
        f.write(f"{i}\n{fmt(a)} --> {fmt(b)}\n{t.strip()}\n\n")
