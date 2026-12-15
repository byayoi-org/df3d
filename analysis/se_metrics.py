"""Collect scalar measurements only. Run after both se_compare.gd captures."""
import argparse
import collections
import hashlib
import json
import re
import struct
from pathlib import Path
from xml.etree import ElementTree as ET

import numpy as np
from PIL import Image

ROOT = Path(__file__).resolve().parents[1]
CACHE = ROOT / ".local"
FRAMES = CACHE / "finish-check"
CLIP = CACHE / "engraving-live.bin"
ROIS = {
    "wall_top": (190, 207, 416, 263),
    "wall_side": (295, 341, 433, 462),
    "steps": (540, 305, 660, 430),
    "floor": (275, 488, 915, 700),
}
RENDERERS = ("gl_compatibility", "forward_plus")


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def masonry(library):
    """Dry host rock at full body mask, before patina, mips and weather."""
    result = {}
    with (CACHE / "assets.bin").open("rb") as f:
        for index in (11, 12):
            row = library["materials"][index]
            spec = library["textures"][row["channels"]["roughness"]]
            assert spec["format"] == 139  # BC4
            f.seek(spec["offset"])
            size = (spec["width"], spec["height"])
            image = Image.frombytes("L", size, f.read(spec["size"]), "bcn", 4)
            r = np.asarray(image, dtype=np.float32) / 255
            p = np.percentile(r, [5, 50, 95])
            final = np.clip(.76 + .31 * (p - .65), .13, .98)
            result[index] = dict(size=size, source_p05_p50_p95=p.round(4).tolist(),
                                 legacy_p05_p50_p95=final.round(4).tolist(),
                                 calibrated_p05_p50_p95=np.clip(.791 + .81 * (p - .75), .13, .98).round(4).tolist())
    return result


def recording():
    library = json.loads((CACHE / "library.json").read_text(encoding="utf-8"))
    brushes = {}
    for name in ("wall", "floor", "steps", "block"):
        model = library["models"][library["brushes"][name]]
        brushes[name] = {"vertices": model["vertices"], "triangles": model["indices"] // 3}
    blocks, sources = {}, {}
    with CLIP.open("rb") as f:
        while size := f.read(4):
            packet = f.read(int.from_bytes(size, "little"))
            if packet[0] == ord("M"):
                i = 1
                while i < len(packet):
                    index = struct.unpack_from("<H", packet, i)[0]
                    pos = i + 14 + packet[i + 13]
                    i = pos + 1 + packet[pos]
                    sources[index] = packet[pos + 1:i].decode("ascii")
            elif packet[0] in (ord("D"), ord("T")):
                stride = 1542 if packet[0] == ord("D") else 1030
                for i in range(1, len(packet), stride):
                    key = struct.unpack_from("<3H", packet, i)
                    cells = np.frombuffer(packet, "<u4", 256, i + 6)
                    ids = np.frombuffer(packet, "<u2", 256, i + 1030) if stride == 1542 else [0] * 256
                    blocks[key] = (cells, ids)
    counts = collections.Counter()
    nearby = collections.Counter()
    for (x, y, z), (cells, ids) in blocks.items():
        for index in np.flatnonzero(cells):
            tile = library["tiles"][int(cells[index]) & 65535]
            if tile[1] != "CONSTRUCTION":
                continue
            name = sources.get(int(ids[index]) & 4095) or "other"
            counts[name] += 1
            if z == 141 and 80 <= x * 16 + index % 16 < 106 and 105 <= y * 16 + index // 16 < 129:
                nearby[name] += 1
    return dict(sha256=digest(CLIP), brushes=brushes, roughness=masonry(library), constructions=sum(counts.values()),
                claystone=counts["CLAYSTONE"], nearby=dict(nearby))


def installation(se):
    manifest = (se.parents[1] / "appmanifest_244850.acf").read_text(encoding="utf-8")
    build = re.search(r'"buildid"\s+"(\d+)"', manifest)[1]
    dlls = {k: digest(se / "Bin64" / k) for k in
            ("VRage.Render11.dll", "VRage.Render.dll", "Sandbox.Game.dll")}
    materials = ET.parse(se / "Content/Data/VoxelMaterials_planetary.sbc").findall(".//VoxelMaterial")
    # Count explicit fields only. Absent overrides may inherit material defaults.
    fields = ("ColorMetalXZnYFar1", "ColorMetalXZnYFar2", "NormalGlossXZnYFar1", "NormalGlossXZnYFar2")
    present = {key: sum(bool(m.findtext(key)) for m in materials) for key in fields}
    samples = {}
    for stem, suffixes in (("Models/Cubes/armor/large_square_plate", ["cm", "ng", "add"]),
                           ("Voxels/Soil", ["cm", "ng"]), ("Voxels/Soil_Far1", ["cm", "ng"]),
                           ("Voxels/Soil_Far2", ["cm", "ng"])):
        for channel in suffixes:
            path = se / "Content/Textures" / f"{stem}_{channel}.dds"
            with Image.open(path) as img:
                assert img.mode == "RGBA"
                stride = 8 if img.width >= 8 else 1
                pixels = np.asarray(img)[::stride, ::stride].reshape(-1, 4)
                samples[path.name] = dict(size=img.size, stride=stride,
                    rgba_p05_p50_p95=np.percentile(pixels, [5, 50, 95], axis=0).round(1).tolist())
    return dict(build=build, sha256=dlls, planetary_definitions=len(materials),
                explicit_fields=present, dds_samples=samples)


def read(renderer, name):
    with Image.open(FRAMES / f"{renderer}-{name}.png") as img:
        assert img.size == (1280, 720)
        return np.asarray(img, dtype=np.float32)[:, :, :3]


def luma(pixels):
    return pixels @ np.array([.2126, .7152, .0722], dtype=np.float32)


def summary(rgb):
    y = luma(rgb)
    s = 1 - rgb.min(axis=-1) / np.maximum(1, rgb.max(axis=-1))
    s[rgb.max(axis=-1) == 0] = 0
    return dict(mean_y=round(float(y.mean()), 2), mean_s=round(float(s.mean()), 4),
                p05_p50_p95=np.percentile(y, [5, 50, 95]).round(2).tolist())


def floor_crossings(rgb):
    # Approximate the flat floor, ignoring displacement, projection jitter and
    # engravings. Compare the same pairs of adjacent pixels in both captures.
    h, w = rgb.shape[:2]
    a, b, c, d = ROIS["floor"]
    y, x = np.mgrid[b:d, a:c] + .5
    yaw, pitch = -2.38, .12
    f = np.tan(np.deg2rad(66 / 2)) / h
    u, v = f * (2 * x - w), f * (h - 2 * y)
    t = -.39 / (np.cos(pitch) * v - np.sin(pitch))
    z = -np.sin(pitch) * v - np.cos(pitch)
    cells = np.floor(np.stack([100.5 + t * (u*np.cos(yaw) + z*np.sin(yaw)),
                               85.5 + t * (z*np.cos(yaw) - u*np.sin(yaw))], axis=-1))
    mask = np.concatenate([np.any(np.diff(cells, axis=i), axis=-1).ravel() for i in (0, 1)])
    delta = np.concatenate([abs(np.diff(luma(rgb[b:d, a:c]), axis=i)).ravel() for i in (0, 1)])
    return dict(n_cross=int(mask.sum()), crossing=round(float(delta[mask].mean()), 3),
                internal=round(float(delta[~mask].mean()), 3))


def captures(renderer, archive=False):
    out = {}
    steps = ["steps", "steps-repeat", "steps-palette", "steps-gain", "steps-edges", "steps-finish"]
    if renderer == "forward_plus":
        steps.append("steps-noao")
    base = read(renderer, "steps")
    for name in steps:
        shot = read(renderer, name)
        detail = {}
        for k, (x1, y1, x2, y2) in ROIS.items():
            if k == "floor":
                continue
            region = shot[y1:y2, x1:x2]
            delta = abs(luma(region) - luma(base[y1:y2, x1:x2]))
            detail[k] = dict(**summary(region), mae_y_vs_base=round(float(delta.mean()), 3))
        out[name] = detail
    tests = ("hall-lit", "hall-stone") if archive else ("hall-nearest", "hall-view-light", "hall-repeat")
    for tag in ("hall", "hall-nospot", "hall-immersive", "hall-smooth", "hall-shaded", *tests):
        rgb = read(renderer, tag)
        a, b, c, d = ROIS["floor"]
        out[tag] = dict(full=summary(rgb), floor=summary(rgb[b:d, a:c]), grid=floor_crossings(rgb))
    if not archive:
        for tag in ("grazing-1", "grazing-4", "grazing-12", "field"):
            out[tag] = summary(read(renderer, tag))
        before = out["hall-nearest"]["grid"]
        after = out["hall-smooth"]["grid"]
        assert before["n_cross"] == after["n_cross"] == 1235
        assert after["crossing"] < before["crossing"]
        assert abs(after["internal"] - before["internal"]) < .3
        assert out["hall-immersive"]["floor"]["mean_y"] < 2
        assert out["hall-view-light"]["floor"]["mean_y"] > 10
        assert out["steps-finish"]["wall_side"]["mean_s"] < out["steps"]["wall_side"]["mean_s"] * .6
        assert out["steps-edges"]["steps"]["mae_y_vs_base"] != out["steps-gain"]["steps"]["mae_y_vs_base"]
    return out


def benchmark(renderer):
    data = json.loads((FRAMES / f"{renderer}-bench.json").read_text(encoding="utf-8"))
    assert set(data) == {"classic", "current"} and len(data["classic"]) == len(data["current"]) > 0
    fields = ("frame_ms", "viewport_cpu_ms", "viewport_gpu_ms", "draw_calls", "primitives")
    result = {}
    for mode, runs in data.items():
        assert all(r["renderer"] == renderer and r["size"] == [3840, 2160] and
                   len(r["frames"]) == 240 and r["blocks"] == 320 for r in runs)
        samples = np.asarray([r["frames"] for r in runs])
        assert np.isfinite(samples).all() and np.all(samples[:, :, 2] > 0)
        percentiles = np.percentile(samples, [50, 95, 99], axis=(0, 1))
        result[mode] = dict(device=runs[0]["device"], size=runs[0]["size"], blocks=320,
                            frames=len(runs) * 240, per_run_median_frame_ms=np.median(samples[:, :, 0], axis=1).round(3).tolist(),
                            per_run_median_gpu_ms=np.median(samples[:, :, 2], axis=1).round(3).tolist(),
                            p50_p95_p99=dict(zip(fields, percentiles.T.round(3).tolist())))
    return result


def controls(renderer):
    rooms = json.loads((FRAMES / f"{renderer}-rooms.json").read_text(encoding="utf-8"))
    assert rooms["failures"] == 0
    assert len(rooms["views"]) == 15
    for name, values in rooms["views"].items():
        frame = read(renderer, name)
        assert abs(float(luma(frame[180:620:4, 300:980:4]).mean()) - values["y"]) < .01
        values["y"] = round(values["y"], 3)
    return rooms["views"]


def motion(renderer):
    """Compare identical points on a level test bed while the camera is moving."""
    comparison = {}
    offsets = [5, 10, 15]
    for height, width in [(2, 240), (26, 110), (64, 46)]:
        frames = [luma(read(renderer, f"pan-{height}-{i}")) for i in [0, *offsets]]
        for surface, start in [("slab", 630-width), ("natural", 650)]:
            rows = slice(360-width, 360+width)
            ref = frames[0][rows, start:start+width]
            aligned, fixed = [], []
            for moved, offset in zip(frames[1:], offsets):
                aligned.append(np.abs(moved[rows, start-offset:start+width-offset] - ref).mean())
                fixed.append(np.abs(moved[rows, start:start+width] - ref).mean())
            # Reject blank images and screen-locked patterns independently.
            assert ref.std() > 1 and np.mean(fixed) > 1
            assert np.mean(aligned) < min(2, .4*np.mean(fixed))
            comparison[f"{surface}_{height}"] = {
                "xyxy": [start, rows.start, start+width, rows.stop],
                "mean_aligned_mae_y": round(float(np.mean(aligned)), 4),
                "mean_fixed_mae_y": round(float(np.mean(fixed)), 4),
                "aligned_mae_y": np.array(aligned, dtype=float).round(4).tolist(),
            }
    # Same camera-to-body transform over 80 frames. The rectangle is a
    # combined face & torso sample, not a segmentation of the armour.
    resident = [summary(read(renderer, f"crossing-{i}")[210:500, 600:680])["mean_y"]
                for i in range(0, 81, 20)]
    assert resident[0] > min(resident[2:]) + 10
    return {"offsets_px": offsets, "surfaces": comparison,
            "resident_xyxy": [600, 210, 680, 500], "resident_y_every_20_frames": resident}


def world_views(renderer):
    """Independent 4K original-world debug passes. No fortress ROIs apply."""
    result = {}
    for view in (1, 4, 5, 10):
        stem = CACHE / "preview" / f"finish-{renderer}-{view}"
        meta = json.loads(stem.with_suffix(".json").read_text(encoding="utf-8"))
        assert meta["renderer"] == renderer and meta["view"] == view
        assert [meta["width"], meta["height"]] == [3840, 2160] and meta["scale"] == 1
        with Image.open(stem.with_suffix(".png")) as img:
            assert img.size == (3840, 2160)
            samples = np.asarray(img)[::8, ::8, :3].astype(np.float32)
            assert samples.std() > 1
            result[view] = dict(world=meta["world"], revision=meta["snapshot"],
                                mean_y=summary(samples)["mean_y"])
    return result


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--se", type=Path, help="Space Engineers installation root for the optional static checks")
    parser.add_argument("--archive", action="store_true", help="Use original offline experiment images")
    parser.add_argument("--full", action="store_true", help="Require rooms, pans, optional settings and 4K runs")
    parser.add_argument("--world", action="store_true", help="Check separate original-world debug views")
    args = parser.parse_args()
    if args.archive and args.full:
        parser.error("The original archive contains no motion or room controls")
    if args.archive:
        FRAMES = CACHE / "se-audit"
    inputs = ("scripts/main.gd", "scripts/lighting.gd", "scripts/materials.gd", "scripts/probes.gd",
              "scripts/terrain.gd", "scripts/stairs.gd", "shaders/voxel.gdshader", "shaders/df_material.gdshaderinc",
              "shaders/surface.gdshaderinc", "shaders/resident_trim.gdshader", "analysis/se_compare.gd",
              "scripts/bevels.gd", "scripts/batch.gd", "scripts/objects.gd", "scripts/interior_light.gd",
              "scripts/brushes.gd", "scripts/resident.gd", "scripts/hud.gd", "shaders/static_prop.gdshader",
              "shaders/animal.gdshader", "shaders/building.gdshader", "shaders/water.gdshader",
              "shaders/engravings.gdshaderinc", "shaders/vegetation.gdshader", "shaders/resident_toon.gdshader",
              "shaders/resident_art.gdshaderinc", "analysis/se_rooms.gd", "analysis/se_motion.gd", "tests/finish.gd",
              "analysis/se_bench.py", "analysis/se_metrics.py")
    result = {"recording": recording(), "rectangles_xyxy": ROIS,
              "source_sha256_at_measurement": {k: digest(ROOT / k) for k in inputs},
              **{r: captures(r, args.archive) for r in RENDERERS}}
    if args.full:
        result["controls"] = {r: controls(r) for r in RENDERERS}
        result["motion"] = {r: motion(r) for r in RENDERERS}
        result["optional_controls"] = {r: controls(r + "-optional") for r in RENDERERS}
        result["continuous_4k"] = {r: benchmark(r) for r in RENDERERS}
    if args.world:
        result["original_world"] = {r: world_views(r) for r in RENDERERS}
    if args.se:
        result["se"] = installation(args.se)
    print(json.dumps(result, ensure_ascii=False, indent=2))
