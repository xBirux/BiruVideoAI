#!/usr/bin/env python3
"""Convierte los pesos Real-ESRGAN v3 y Real-CUGAN (PyTorch) a Core ML (.mlpackage).

Solo genera los .mlpackage que faltan en Models/; `--force` los regenera todos.
"""
import argparse
import functools
import hashlib
import shutil
import sys
import urllib.request
from pathlib import Path

import coremltools as ct
import numpy as np
import torch
import torch.nn as nn
import torch.nn.functional as F
from spandrel import ModelLoader
# Módulo privado de spandrel: la ruta y su `F` a nivel de módulo dependen de la versión
# fijada en requirements.txt (spandrel==0.4.2); revisar el shim si se actualiza.
import spandrel.architectures.RealCUGAN.__arch.upcunet_v3 as cugan_arch

ROOT = Path(__file__).resolve().parent.parent
WEIGHTS = ROOT / "tools" / "weights"
MODELS = ROOT / "Models"
BASE_URL = "https://github.com/xinntao/Real-ESRGAN/releases/download/v0.2.5.0/"
CUGAN_URL = "https://huggingface.co/spaces/mayhug/Real-CUGAN/resolve/main/weights/"
CUGAN_SHA256 = {
    "up2x-latest-conservative": "6cfe3b23687915d08ba96010f25198d9cfe8a683aa4131f1acf7eaa58ee1de93",
    "up4x-latest-conservative": "a8c8185def699b0883662a02df0ef2e6db3b0275170b6cc0d28089b64b273427",
}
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


# --- Real-CUGAN -------------------------------------------------------------


class _CropPadShim:
    """Real-CUGAN recorta mapas con F.pad(x, (-k, -k, -k, -k)); el pad de Core ML no
    admite valores negativos, así que ese caso se convierte en slicing (misma cuenta)."""

    def __getattr__(self, name):
        return getattr(F, name)

    @staticmethod
    def pad(x, pad, mode="constant", value=None):
        if len(pad) == 4 and all(p < 0 for p in pad):
            l, r, t, b = (-p for p in pad)
            return x[:, :, t:-b, l:-r]
        return F.pad(x, pad, mode) if value is None else F.pad(x, pad, mode, value)


cugan_arch.F = _CropPadShim()


class Cugan2x(nn.Module):
    """UpCunet2x.forward para una entrada de lado par: mantiene el reflect pad de 18
    dentro del modelo, así que 256 → 512 igual que en PyTorch."""

    def __init__(self, net):
        super().__init__()
        assert type(net).__name__ == "UpCunet2x" and net.pro is None
        self.net = net

    def forward(self, x):
        x = F.pad(x, (18, 18, 18, 18), "reflect")
        x = self.net.unet1(x)
        x0 = self.net.unet2(x, 1.0)
        return x0 + x[:, :, 20:-20, 20:-20]


class Cugan4x(nn.Module):
    """UpCunet4x.forward para una entrada de lado par: reflect pad de 19, recorte de 20
    y de 1 (antes del PixelShuffle) y suma del nearest ×4, así que 256 → 1024."""

    def __init__(self, net):
        super().__init__()
        assert type(net).__name__ == "UpCunet4x" and net.pro is None
        self.net = net

    def forward(self, x):
        x00 = x
        x = F.pad(x, (19, 19, 19, 19), "reflect")
        x = self.net.unet1(x)
        x0 = self.net.unet2(x, 1.0)
        x = self.net.conv_final(x0 + x[:, :, 20:-20, 20:-20])
        x = self.net.ps(x[:, :, 1:-1, 1:-1])
        return x + F.interpolate(x00, scale_factor=4, mode="nearest")


# --- Pesos ------------------------------------------------------------------


def sha256(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def download(name, base_url=BASE_URL, expected_sha256=None):
    WEIGHTS.mkdir(parents=True, exist_ok=True)
    path = WEIGHTS / f"{name}.pth"
    if not path.exists():
        print(f"Descargando {name}.pth ...")
        tmp = path.with_suffix(".tmp")
        urllib.request.urlretrieve(base_url + f"{name}.pth", tmp)
        if expected_sha256 and sha256(tmp) != expected_sha256:
            tmp.unlink()
            sys.exit(f"{name}.pth: SHA-256 no coincide con el fijado; descarga descartada")
        tmp.rename(path)
    elif expected_sha256 and sha256(path) != expected_sha256:
        sys.exit(f"{path}: SHA-256 no coincide con el fijado; bórralo para volver a descargarlo")
    return path


@functools.cache
def load_state(name):
    ckpt = torch.load(download(name), map_location="cpu", weights_only=True)
    return ckpt["params"] if "params" in ckpt else ckpt["params_ema"]


def build(state, num_conv):
    net = SRVGGNetCompact(num_feat=64, num_conv=num_conv, upscale=SCALE)
    net.load_state_dict(state, strict=True)
    return net.eval()


def blend(general, wdn, d):
    return {k: d * general[k] + (1 - d) * wdn[k] for k in general}


def general_v3(d):
    return build(blend(load_state("realesr-general-x4v3"), load_state("realesr-general-wdn-x4v3"), d), 32)


def cugan(name, wrapper):
    path = download(name, CUGAN_URL, CUGAN_SHA256[name])
    state = torch.load(path, map_location="cpu", weights_only=True)
    desc = ModelLoader().load_from_state_dict(state)
    assert desc.architecture.name == "RealCUGAN", desc.architecture.name
    return wrapper(desc.model.eval()).eval()


# --- Conversión -------------------------------------------------------------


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


def check(net, out_path, scale):
    torch.manual_seed(0)
    x = torch.rand(1, 3, TILE, TILE)
    with torch.no_grad():
        ref = net(x).numpy()
    loaded = ct.models.MLModel(str(out_path))
    got = np.asarray(loaded.predict({"input": x.numpy().astype(np.float16)})["output"], dtype=np.float32)
    side = TILE * scale
    if got.shape != (1, 3, side, side):
        print(f"Salida inesperada {got.shape}, se esperaba (1, 3, {side}, {side})")
        return float("-inf")
    return psnr(ref, got)


# (nombre del .mlpackage, escala nativa, constructor de la red PyTorch)
JOBS = [
    ("AnimeV3", 4, lambda: build(load_state("realesr-animevideov3"), 16)),
    ("GeneralV3Low", 4, lambda: general_v3(0.2)),
    ("GeneralV3Medium", 4, lambda: general_v3(0.5)),
    ("GeneralV3High", 4, lambda: general_v3(1.0)),
    ("AnimeCUGAN2x", 2, lambda: cugan("up2x-latest-conservative", Cugan2x)),
    ("AnimeCUGAN4x", 4, lambda: cugan("up4x-latest-conservative", Cugan4x)),
]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--force", action="store_true", help="regenera también los .mlpackage que ya existen")
    args = parser.parse_args()

    MODELS.mkdir(exist_ok=True)
    failed = False
    for name, scale, make_net in JOBS:
        out = MODELS / f"{name}.mlpackage"
        if out.exists() and not args.force:
            print(f"{name}: ya existe, se omite (usa --force para regenerarlo)")
            continue
        net = make_net()
        # Se convierte en un temporal oculto (no lo recoge `Models/*.mlpackage`) y solo se
        # mueve a su sitio si pasa el PSNR: un fallo o una interrupción no deja un paquete
        # que la siguiente ejecución daría por bueno.
        tmp = MODELS / f".{name}.partial.mlpackage"
        shutil.rmtree(tmp, ignore_errors=True)
        try:
            print(f"Convirtiendo {name} ...")
            convert(net, tmp)
            p = check(net, tmp, scale)
            ok = p > MIN_PSNR
            print(f"{name}: PSNR = {p:.2f} dB {'OK' if ok else 'FALLO (no se guarda)'}")
            if ok:
                shutil.rmtree(out, ignore_errors=True)
                tmp.rename(out)
            failed |= not ok
        finally:
            shutil.rmtree(tmp, ignore_errors=True)
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
