"""
LAION Aesthetic Scorer ONNX 변환 스크립트
CLIP visual → clip_visual.onnx
MLP → aesthetic_mlp.onnx

사용법:
  python tools/export_onnx.py
"""

import urllib.request
from pathlib import Path

import clip
import torch
import torch.nn as nn


class AestheticMLP(nn.Module):
    def __init__(self):
        super().__init__()
        self.layers = nn.Sequential(
            nn.Linear(768, 1024),
            nn.Dropout(0.2),
            nn.Linear(1024, 128),
            nn.Dropout(0.2),
            nn.Linear(128, 64),
            nn.Dropout(0.1),
            nn.Linear(64, 16),
            nn.Linear(16, 1),
        )

    def forward(self, x):
        return self.layers(x)


class CLIPVisualWrapper(nn.Module):
    """CLIP visual encoder + L2 normalize → embedding (float32)"""
    def __init__(self, clip_model):
        super().__init__()
        self.visual = clip_model.visual.float()  # float32로 변환

    def forward(self, image):
        x = self.visual(image)
        x = x / x.norm(dim=-1, keepdim=True)
        return x


MLP_URL = "https://github.com/christophschuhmann/improved-aesthetic-predictor/raw/main/sac+logos+ava1-l14-linearMSE.pth"
MLP_PATH = Path(__file__).parent / "aesthetic_mlp_l14.pth"
OUT_DIR = Path(__file__).parent


def download_mlp():
    if MLP_PATH.exists():
        return
    print("MLP 가중치 다운로드 중...")
    urllib.request.urlretrieve(MLP_URL, MLP_PATH)
    print("완료")


def export_clip(clip_model):
    out = OUT_DIR / "clip_visual.onnx"
    wrapper = CLIPVisualWrapper(clip_model)
    wrapper.eval()

    dummy = torch.randn(1, 3, 224, 224)
    print("CLIP visual export 중...")
    torch.onnx.export(
        wrapper,
        dummy,
        str(out),
        input_names=["image"],
        output_names=["embedding"],
        dynamic_axes={"image": {0: "batch"}, "embedding": {0: "batch"}},
        opset_version=14,
        dynamo=False,
    )
    print(f"  → {out} ({out.stat().st_size/1024/1024:.1f} MB)")


def export_mlp():
    out = OUT_DIR / "aesthetic_mlp.onnx"
    mlp = AestheticMLP()
    state = torch.load(MLP_PATH, map_location="cpu")
    mlp.load_state_dict(state)
    mlp.eval()

    dummy = torch.randn(1, 768)
    print("MLP export 중...")
    torch.onnx.export(
        mlp,
        dummy,
        str(out),
        input_names=["embedding"],
        output_names=["score"],
        dynamic_axes={"embedding": {0: "batch"}, "score": {0: "batch"}},
        opset_version=14,
        dynamo=False,
    )
    print(f"  → {out} ({out.stat().st_size/1024/1024:.1f} MB)")


def verify(clip_model, preprocess):
    """실제 이미지 없이 랜덤으로 파이프라인 검증"""
    import onnxruntime as ort
    import numpy as np
    from PIL import Image

    print("\n파이프라인 검증 중...")
    dummy_img = Image.fromarray(np.random.randint(0, 255, (224, 224, 3), dtype=np.uint8))
    img_tensor = preprocess(dummy_img).unsqueeze(0).numpy()

    sess_clip = ort.InferenceSession(str(OUT_DIR / "clip_visual.onnx"))
    embedding = sess_clip.run(None, {"image": img_tensor})[0]

    sess_mlp = ort.InferenceSession(str(OUT_DIR / "aesthetic_mlp.onnx"))
    score = sess_mlp.run(None, {"embedding": embedding})[0]

    print(f"  임베딩 shape: {embedding.shape}")
    print(f"  점수: {score[0][0]:.4f}  ← 랜덤 입력이라 의미없음, shape만 확인")
    print("검증 완료")


def main():
    download_mlp()

    print("CLIP ViT-L/14 로딩 중...")
    clip_model, preprocess = clip.load("ViT-L/14", device="cpu")
    clip_model.eval()
    print("로드 완료\n")

    export_clip(clip_model)
    export_mlp()
    verify(clip_model, preprocess)


if __name__ == "__main__":
    main()
