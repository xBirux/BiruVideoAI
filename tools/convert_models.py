#!/usr/bin/env python3
"""Convierte los pesos Real-ESRGAN v3 (PyTorch) a Core ML (.mlpackage)."""
import sys
import urllib.request
from pathlib import Path

import coremltools as ct
import numpy as np
import torch
import torch.nn as nn
import torch.nn.functional as F

ROOT = Path(__file__).resolve().parent.parent
WEIGHTS = ROOT / "tools" / "weights"
MODELS = ROOT / "Models"
BASE_URL = "https://github.com/xinntao/Real-ESRGAN/releases/download/v0.2.5.0/"
TILE = 256
SCALE = 4
MIN_PSNR = 40.0


class SRVGGNetCompact(nn.Module):
    def __init__(self, num_in_ch=3, num_out_ch=3, num_feat=64, num_conv=16, upscale=4):
        super().__init__()
        self.upscale = upscale
        self.body = nn.ModuleList()
        self.body.append(nn.Conv2d(num_in_ch, num_feat, 3, 1, 1))
        self.body.append(nn.PReLU(num_parameters=num_feat))
        for _ in range(num_conv):
            self.body.append(nn.Conv2d(num_feat, num_feat, 3, 1, 1))
            self.body.append(nn.PReLU(num_parameters=num_feat))
        self.body.append(nn.Conv2d(num_feat, num_out_ch * upscale * upscale, 3, 1, 1))
        self.upsampler = nn.PixelShuffle(upscale)

    def forward(self, x):
        out = x
        for layer in self.body:
            out = layer(out)
        out = self.upsampler(out)
        return out + F.interpolate(x, scale_factor=self.upscale, mode="nearest")


def download(name):
    WEIGHTS.mkdir(parents=True, exist_ok=True)
    path = WEIGHTS / f"{name}.pth"
    if not path.exists():
        print(f"Descargando {name}.pth ...")
        tmp = path.with_suffix(".tmp")
        urllib.request.urlretrieve(BASE_URL + f"{name}.pth", tmp)
        tmp.rename(path)
    return path


def load_state(name):
    ckpt = torch.load(download(name), map_location="cpu", weights_only=True)
    return ckpt["params"] if "params" in ckpt else ckpt["params_ema"]


def build(state, num_conv):
    net = SRVGGNetCompact(num_feat=64, num_conv=num_conv, upscale=SCALE)
    net.load_state_dict(state, strict=True)
    return net.eval()


def blend(general, wdn, d):
    return {k: d * general[k] + (1 - d) * wdn[k] for k in general}


def psnr(a, b):
    mse = np.mean((a.astype(np.float64) - b.astype(np.float64)) ** 2)
    return float("inf") if mse == 0 else 10 * np.log10(1.0 / mse)


def convert(net, out_path):
    example = torch.rand(1, 3, TILE, TILE)
    with torch.no_grad():
        traced = torch.jit.trace(net, example)
    mlmodel = ct.convert(
        traced,
        inputs=[ct.TensorType(name="input", shape=(1, 3, TILE, TILE), dtype=np.float16)],
        outputs=[ct.TensorType(name="output", dtype=np.float16)],
        minimum_deployment_target=ct.target.macOS15,
        compute_precision=ct.precision.FLOAT16,
    )
    mlmodel.save(str(out_path))


def check(net, out_path):
    torch.manual_seed(0)
    x = torch.rand(1, 3, TILE, TILE)
    with torch.no_grad():
        ref = net(x).numpy()
    loaded = ct.models.MLModel(str(out_path))
    got = loaded.predict({"input": x.numpy().astype(np.float16)})["output"]
    return psnr(ref, np.asarray(got, dtype=np.float32))


def main():
    anime = load_state("realesr-animevideov3")
    general = load_state("realesr-general-x4v3")
    wdn = load_state("realesr-general-wdn-x4v3")

    jobs = [
        ("AnimeV3", build(anime, 16)),
        ("GeneralV3Low", build(blend(general, wdn, 0.2), 32)),
        ("GeneralV3Medium", build(blend(general, wdn, 0.5), 32)),
        ("GeneralV3High", build(blend(general, wdn, 1.0), 32)),
    ]
    MODELS.mkdir(exist_ok=True)
    failed = False
    for name, net in jobs:
        out = MODELS / f"{name}.mlpackage"
        print(f"Convirtiendo {name} ...")
        convert(net, out)
        p = check(net, out)
        ok = p > MIN_PSNR
        print(f"{name}: PSNR = {p:.2f} dB {'OK' if ok else 'FALLO'}")
        failed |= not ok
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
