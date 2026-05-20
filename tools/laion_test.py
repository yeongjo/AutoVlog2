"""
LAION Aesthetic Scorer - 테스트 스크립트
사진 폴더 넣으면 점수 출력

사용법:
  pip install torch clip pillow requests
  python laion_test.py --folder "C:/your/photos"
  python laion_test.py --folder "C:/your/photos" --top 10
  python laion_test.py --folder "C:/your/photos" --model ViT-B/32
"""

import argparse
import os
import urllib.request
from pathlib import Path

import clip
import torch
import torch.nn as nn
from PIL import Image


# LAION MLP 구조 (원본과 동일)
class AestheticMLP(nn.Module):
    def __init__(self, input_size=768):
        super().__init__()
        self.layers = nn.Sequential(
            nn.Linear(input_size, 1024),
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


MLP_CONFIGS = {
    "ViT-L/14": {
        "url": "https://github.com/christophschuhmann/improved-aesthetic-predictor/raw/main/sac+logos+ava1-l14-linearMSE.pth",
        "path": "aesthetic_mlp_l14.pth",
        "dim": 768,
    },
    "ViT-B/32": {
        "url": "https://github.com/christophschuhmann/improved-aesthetic-predictor/raw/main/sac+logos+ava1-l14-linearMSE.pth",
        "path": "aesthetic_mlp_b32.pth",
        "dim": 512,
    },
}

# ViT-B/32용 공식 가중치 (입력 512차원)
B32_MLP_URL = "https://github.com/LAION-AI/aesthetic-predictor/raw/main/sa_0_4_vit_b_32_linear.pth"


def download_mlp(model_name):
    cfg = MLP_CONFIGS[model_name]
    path = Path(__file__).parent / cfg["path"]
    if path.exists():
        return path
    print(f"MLP 가중치 다운로드 중... ({model_name})")
    url = B32_MLP_URL if model_name == "ViT-B/32" else cfg["url"]
    urllib.request.urlretrieve(url, path)
    print("완료")
    return path


def load_models(device, model_name="ViT-L/14"):
    mlp_path = download_mlp(model_name)
    print(f"CLIP 로딩 중... ({model_name})")
    clip_model, preprocess = clip.load(model_name, device=device)
    clip_model.eval()

    dim = MLP_CONFIGS[model_name]["dim"]
    state = torch.load(mlp_path, map_location=device)

    if model_name == "ViT-B/32":
        # sa_0_4 가중치는 단순 Linear 1층
        mlp = nn.Linear(dim, 1)
        mlp.load_state_dict(state)
    else:
        mlp = AestheticMLP(dim)
        mlp.load_state_dict(state)

    mlp.to(device)
    mlp.eval()
    print("모델 로드 완료\n")
    return clip_model, preprocess, mlp


def score_image(path, clip_model, preprocess, mlp, device):
    try:
        img = preprocess(Image.open(path).convert("RGB")).unsqueeze(0).to(device)
        with torch.no_grad():
            embedding = clip_model.encode_image(img)
            embedding = embedding / embedding.norm(dim=-1, keepdim=True)
            score = mlp(embedding.float()).item()
        return round(score, 2)
    except Exception as e:
        return None


IMAGE_EXTS = {".jpg", ".jpeg", ".png", ".webp", ".bmp", ".heic"}


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--folder", required=True, help="사진 폴더 경로")
    parser.add_argument("--top", type=int, default=0, help="상위 N장만 출력 (0=전체)")
    parser.add_argument("--min-score", type=float, default=0.0, help="최소 점수 필터")
    parser.add_argument("--model", default="ViT-L/14", choices=["ViT-L/14", "ViT-B/32"], help="CLIP 모델 선택")
    args = parser.parse_args()

    device = "cuda" if torch.cuda.is_available() else "cpu"
    print(f"디바이스: {device}")

    clip_model, preprocess, mlp = load_models(device, args.model)

    folder = Path(args.folder)
    images = [p for p in folder.rglob("*") if p.suffix.lower() in IMAGE_EXTS]
    print(f"이미지 {len(images)}장 발견\n")

    results = []
    for i, path in enumerate(images):
        score = score_image(path, clip_model, preprocess, mlp, device)
        if score is not None:
            results.append((score, path))
        if (i + 1) % 10 == 0:
            print(f"  진행: {i+1}/{len(images)}")

    results.sort(reverse=True)

    if args.min_score > 0:
        results = [(s, p) for s, p in results if s >= args.min_score]

    display = results[:args.top] if args.top > 0 else results

    print(f"\n{'점수':>6}  파일명")
    print("-" * 60)
    for score, path in display:
        print(f"{score:>6.2f}  {path.name}")

    if results:
        scores = [s for s, _ in results]
        print(f"\n평균: {sum(scores)/len(scores):.2f}  최고: {scores[0]:.2f}  최저: {scores[-1]:.2f}")


if __name__ == "__main__":
    main()
