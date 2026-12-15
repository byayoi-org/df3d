"""Compare display code values of local df3d captures only. No image modification."""
from pathlib import Path
import json
import numpy as np
from PIL import Image

ROOT = Path(__file__).resolve().parents[1]/".local"/"preview"


def read(tag, side):
    with Image.open(ROOT/f"audit-{tag}.png") as image:
        if image.size != (3840,2160):
            raise ValueError(f"Expected a 3840x2160 capture, got {image.size}")
        pixels = np.asarray(image)
        y, x = 1080-side//2, 1920-side//2
        return pixels[y:y+side,x:x+side,:3].astype("i2")


def compare(reference, targets, side):
    a = read(reference,side)
    out = {"center_square_px":side}
    for target in targets:
        b = read(target,side)
        delta = np.abs(b-a)
        out[target] = dict(mean_abs_rgb=round(float(delta.mean()),4),
                           pixels_max_delta_ge_8=int((delta.max(axis=2)>=8).sum()),
                           pct_max_delta_ge_8=round(float((delta.max(axis=2)>=8).mean()*100),3))
    return out


if __name__ == "__main__":
    print(json.dumps({
        "near":compare("near",["near-repeat","near-surface","near-gi"],2048),
        "under":compare("under",["under-repeat","under-surface","under-gi"],2048),
        "main":compare("main",["main-repeat","main-surface"],2048),
        "far6":compare("far6",["far6repeat","far5"],768),
        "threshold6":compare("threshold6",["threshold6repeat","threshold5"],256)
    },indent=2))
