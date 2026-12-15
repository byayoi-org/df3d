"""Fixed-camera df3d comparisons. No game launch, game writes or reference images."""
import argparse
import json
from pathlib import Path

import numpy as np
from PIL import Image

from verify_voxel_light import LOCAL, VIEWS, render


CASES = {
    "near": "near", "repeat": "near", "bare": "near --no-scatter",
    "no_shadows": "near --no-shadows",
    "under": "under", "under_repeat": "under", "under_direct": "under --direct",
    "night": "under --hour=0", "night_direct": "under --hour=0 --direct",
    "fog": "cliff", "clear": "cliff --no-fog",
    "far": "far", "far_repeat": "far", "far1": "far --lod=1", "far2": "far --lod=2",
    "under_copy": "under --copy-shader", "under_gate": "under --gate-ambient",
    "near_gate": "near --gate-ambient", "far_auto": "far --auto-lod",
    "clear_repeat": "cliff --no-fog", "clear_strict": "cliff --no-fog",
}
PAIRS = [
    ("near", "repeat"), ("near", "bare"), ("near", "no_shadows"),
    ("under", "under_repeat"), ("under", "under_direct"), ("night", "night_direct"),
    ("fog", "clear"), ("far", "far_repeat"), ("far", "far1"), ("far", "far2"),
    ("under", "under_copy"), ("under_copy", "under_gate"), ("near", "near_gate"), ("far", "far_auto"),
    ("clear", "clear_repeat"), ("clear", "clear_strict"),
]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--godot", type=Path, help="Render the df3d frames before measuring them")
    parser.add_argument("--only-controls", action="store_true", help="Reuse existing baseline frames")
    parser.add_argument("--only-cliff", action="store_true", help="Render only the cliff controls")
    args = parser.parse_args()
    images, out = {}, {"frames": {}, "comparisons": {}}
    # The comparison changes only the bake. Check both the medium and light cache bytes.
    for file in ("visibility.rgba", "fog.rgba", "bounce.rgba16", "direction.rgba16", "glow.rgba16",
                 "near-bounce.rgba16", "near-direction.rgba16", "near-glow.rgba16"):
        if (LOCAL/"render-source-cliff"/file).read_bytes() != (LOCAL/"audit3-cliff-strict"/file).read_bytes():
            raise ValueError("Cliff controls differ: " + file)
    for name, opts in CASES.items():
        base, _, extra = opts.partition(" ")
        params = f"--capture --name=audit3-{name} --materials {VIEWS[base]} {extra}".strip()
        if name == "clear_strict":
            params = params.replace("render-source-cliff", "audit3-cliff-strict")
        control = name.endswith(("_gate", "_auto", "_copy"))
        script = "analysis/v3_control.gd" if control else "scripts/world.gd"
        if args.godot and (control or not args.only_controls) and (not args.only_cliff or name in ("clear_repeat", "clear_strict")):
            render(str(args.godot), "audit3-"+name, script, params)
        path = LOCAL / "preview" / ("audit3-" + name)
        meta = json.loads(path.with_suffix(".json").read_text("utf8"))
        image = np.asarray(Image.open(path.with_suffix(".png")).convert("RGB"))
        if image.shape != (meta["height"], meta["width"], 3) or meta["renderer"] != "forward_plus":
            raise ValueError(name + " unexpected frame configuration")
        images[name] = image
        rgb = image.reshape(-1, 3)
        result = dict(script=script, options=params, camera=meta, mean_rgb=rgb.mean(axis=0).round(3).tolist())
        if control:
            log = (LOCAL / f"review-audit3-{name}.log").read_text("utf8")
            result["stream"] = json.loads(log.split("Audit stream ")[1].splitlines()[0])
        out["frames"][name] = result
    for a, b in PAIRS:
        for k in ("eye", "pitch", "yaw", "fov", "width", "height", "hour", "exposure", "weather", "scale", "source"):
            if out["frames"][a]["camera"][k] != out["frames"][b]["camera"][k]:
                raise ValueError("Camera mismatch: " + k)
        delta = np.abs(images[a].astype("i2") - images[b])
        h, w = delta.shape[:2]
        # Report the central quarter of the frame separately for the distant, small selection.
        center = delta[h//4:3*h//4, w//4:3*w//4]
        out["comparisons"][a+"__"+b] = dict(
            mae_rgb=float(delta.mean()), pixels_ge_8=int((delta.max(axis=2) >= 8).sum()),
            fraction_ge_8=float((delta.max(axis=2) >= 8).mean()),
            center_fraction_ge_8=float((center.max(axis=2) >= 8).mean()))
    print(json.dumps(out, indent=2))


if __name__ == "__main__":
    main()
