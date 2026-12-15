"""Read-only evidence for the df3d rendering audit. Emits counts, never shader code."""

from collections import Counter
from hashlib import sha256
import json
from pathlib import Path
from struct import pack, unpack_from
import subprocess
import sys

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "tools"))
from density import HALO, evaluate
from prepare import Archive, u32
from region import World
from render_assets import label, span
from worlds import LOCAL, WORKER


def enum_values(pe, name):
    """This build uses 40-byte enum entries, distinct from the struct field table."""
    data = pe.exe
    raw = ("keen::" + name).encode()
    string = data.index(b"\0" + raw + b"\0", pe.start - 1, pe.end) + 1
    record = data.index(pack("<QQ", string + pe.delta, len(raw)), pe.start, pe.end) - 32
    start, count = pe.file_offset(record + 96), u32(data, record + 72)
    if not count or start + 40 * count > pe.end:
        raise ValueError("Invalid enum table for " + name)
    values = {}
    for p in range(start, start + 40 * count, 40):
        s, n = pe.file_offset(p), u32(data, p + 8)
        if s + n > pe.end or not n:
            raise ValueError("Invalid enum entry for " + name)
        values[data[s:s+n].decode()] = u32(data, p + 16)
    return values


def inspect_compute(blob, start, size, group):
    """Check SPIR-V module boundaries, GLCompute entry, LocalSize and ray queries."""
    end = start + size
    if end > len(blob) or size < 20 or size % 4 or u32(blob, start) != 0x07230203:
        raise ValueError("Invalid SPIR-V range")
    p = start + 20
    entries, local_sizes, queries = set(), {}, 0
    while p < end:
        op, words = unpack_from("<HH", blob, p)
        if not words or p + 4 * words > end:
            raise ValueError("Invalid SPIR-V instruction length")
        if op == 15 and words >= 4 and u32(blob, p + 4) == 5:
            entries.add(u32(blob, p + 8))
        elif op == 16 and words == 6 and u32(blob, p + 8) == 17:
            local_sizes[u32(blob, p + 4)] = unpack_from("<3I", blob, p + 12)
        elif op == 4473:  # OpRayQueryInitializeKHR
            queries += 1
        p += 4 * words
    if not any(local_sizes.get(entry) == group for entry in entries):
        raise ValueError("Compute group mismatch")
    return queries


GPC = {
    "bake_voxel_materials", "brick_renderer", "gi", "world_sdf", "many_lights_shadows",
    "volumetric_fog3", "shadow_mask", "gtao", "post_processing", "water",
    "stochastic_screen_space_reflections", "renderer", "scatter_objects",
}


def pipeline_counts(archive):
    pe = archive.pe
    base = pe.info("GpcResourceBase")[2]
    stripped = pe.field("GpcResource", "strippedCode")
    _, stride, fields = pe.info("GpcComputePipelineResource")
    _, variant_size, variant = pe.info("GpcShaderVariant")
    shader = fields["computeShader"] + pe.field("GpcShaderResource", "variants")
    results = {}
    for _, data in archive.fetch("GpcResource"):
        name = Path(label(data, base["debugName"])).stem
        if name not in GPC:
            continue
        if name in results:
            raise ValueError("Duplicate pipeline group " + name)
        blob = archive.read_content(data[stripped:stripped+16])
        _, raster = span(data, base["rasterPipelines"], pe.info("GpcRasterPipelineResource")[1])
        start, count = span(data, base["computePipelines"], stride)
        modules, rt, ray_queries, baking = 0, [], [], {}
        for p in range(start, start + stride * count, stride):
            title = label(data, p + fields["name"])
            group = unpack_from("<3I", data, p + fields["groupSize"])
            if data[p + fields["requiresRaytracing"]]:
                rt.append(title)
            first, length = span(data, p + shader, variant_size)
            for q in range(first, first + length * variant_size, variant_size):
                offset, size = unpack_from("<II", data, q + variant["strippedCode"])
                if inspect_compute(blob, offset, size, group):
                    ray_queries.append(title)
                if name == "bake_voxel_materials":
                    baking[title] = dict(group=group, size=size,
                                         sha256=sha256(blob[offset:offset+size]).hexdigest())
                modules += 1
        results[name] = dict(raster=raster, compute=count, compute_variants=modules,
                             requires_rt=rt, ray_query_pipelines=sorted(set(ray_queries)))
        if baking:
            results[name]["baking"] = baking
    if results.keys() != GPC:
        raise ValueError(f"Missing pipeline groups: {GPC - results.keys()}")
    return results


def terrain_example(archive, table, material=86):
    """Read the two FP16 pairs omitted from the JSON layer summary."""
    name = "WorldMaterialBlending2Resource"
    (_, data), = archive.fetch(name)
    pe = archive.pe
    base = pe.field(name, "bakingLayerDataBlock") + pe.field("RenderDataBlock", "data")
    start, size = span(data, base)
    _, stride, layout = pe.info("WorldMaterialBlending2BakingLayerShaderData")
    rows = []
    for layer in table["layers"][material]:
        p = layer["index"] * stride
        if p + stride > size or u32(data, start + p + layout["flags"]) != layer["mask"]:
            raise ValueError("Layer does not match the cache")
        top = unpack_from("<2e", data, start + p + layout["topSideMapping"])
        bottom = unpack_from("<2e", data, start + p + layout["bottomSideMapping"])
        rows.append(dict(index=layer["index"], mask=layer["mask"], top=top, bottom=bottom))
    return rows


def slots(table, group):
    """Mirror scripts/world.gd load_maps. Count distinct color references per slot."""
    counts = []
    for material, layers in enumerate(table["layers"]):
        for side, axis in enumerate((4, 16)):
            rows = table["slot_rows"][2 * material + side]
            candidates = set()
            for layer in layers:
                mask = layer["mask"]
                if mask & 3 and not mask & group or mask & 28 and not mask & axis:
                    continue
                for row in layer["rows"]:
                    if row in rows:
                        candidates.add(table["rows"][row]["channels"]["albedo"])
            counts.append(len(candidates))
    return np.array(counts)


def sample(world, origin, size):
    return world.read(origin, size)[(slice(HALO, -HALO),) * 3]


def region_stats(table):
    """Rebuild the reference selection in memory, leaving the user's region untouched."""
    solid = World(level=6)
    fog = World(solid.record["guid"] + ":fog", 6)
    origin = (10112, 1520, 10112)
    layers, ny, special_ids = [], [], Counter()
    triangles = 0
    for y in range(0, 256, 64):
        volume = solid.read((origin[0], origin[1] + y, origin[2]), (256, 64, 256))
        raw = volume[(slice(HALO, -HALO),) * 3] & 255
        for mid, count in enumerate(np.bincount(raw.ravel(), minlength=256)):
            if mid >= 128 and count:
                special_ids[mid] += int(count)
        _, normals, faces, attributes = evaluate(volume)
        layers.append(attributes)
        ny.append(normals[:, 1])
        triangles += len(faces)
    layers, ny = np.concatenate(layers), np.concatenate(ny)
    ids = layers[:, :3].astype(int)
    secondary = layers[:, 3:5].astype(int)
    weights = np.column_stack((256 - secondary.sum(axis=1), secondary))
    result = dict(world=solid.name, origin=origin, vertices=len(ids), triangles=triangles,
                  special_ids=dict(special_ids), special_samples=sum(special_ids.values()),
                  special_corners_present=int((layers[:, 5] > 0).sum()),
                  primary_zero=int((ids[:, 0] == 0).sum()), downward=int((ny <= -.707).sum()),
                  nonzero_second_weight=int((weights[:, 1] > 0).sum()),
                  nonzero_third_weight=int((weights[:, 2] > 0).sum()),
                  second_weight_below_32=int(((weights[:, 1] > 0) & (weights[:, 1] < 32)).sum()))
    # This is an estimate at unquantized vertices. It does not measure visible pixels.
    for group, key in [(1, "surface"), (2, "underworld")]:
        counts = slots(table, group)
        bound = (counts[2 * ids + (ny[:, None] < .707)] == 1) & (ny[:, None] > -.707)
        result[key] = dict(all_slot_candidate_histogram=dict(Counter(counts.tolist())),
                           primary_unbound=int((~bound[:, 0]).sum()),
                           any_unbound_weight=int(((weights > 0) & ~bound).any(axis=1).sum()),
                           unbound_weight_fraction=float(weights[~bound].sum() / weights.sum()))
    result["fog_nonzero_same_box"] = int(np.count_nonzero(sample(fog, origin, (256,) * 3)))
    probe = sample(fog, (9744, 1568, 9408), (96,) * 3)
    words, counts = np.unique(probe, return_counts=True)
    result["fog_9744_1568_9408_96cubed"] = dict(zip(words.tolist(), counts.tolist(), strict=True))
    return result


def scene_check(library):
    """Only the second wall changes. Inspect the first wall's pre-shader attributes."""
    brushes = bytearray()
    with (LOCAL / "assets.bin").open("rb") as file:
        for name in ("soil", "rock", "ramp"):
            model = library["models"][library["brushes"][name]]
            file.seek(model["offset"])
            brushes.extend(file.read(int(np.prod(model["size"]))))

    def wall(first_tint, second_side):
        cells = np.zeros((18, 18, 4), "u1")
        cells[3, 3] = [2, 9, 0, first_tint]
        cells[15, 15] = [2, 9, second_side, 0]
        data = subprocess.check_output([WORKER, "scene"], input=brushes + cells.tobytes())
        n, k = unpack_from("<II", data)
        if not n or len(data) != 8 + 40 * n + 4 * k:
            raise ValueError("Invalid scene response")
        pos = np.frombuffer(data, "<f4", n * 3, 8).reshape(n, 3)
        attrs = np.frombuffer(data, "<f4", n * 4, 8 + n * 24).reshape(n, 4)
        return pos[pos[:, 0] < 5], attrs[pos[:, 0] < 5]

    pos, base = wall(6, 0)
    moved, changed = wall(6, 9)
    _, untinted = wall(0, 0)
    return dict(first_wall_vertices=len(pos), positions_equal=np.array_equal(pos, moved),
                pair_before=np.unique(base[:, 0]).tolist(), pair_after=np.unique(changed[:, 0]).tolist(),
                changed_vertices=int((base != changed).any(axis=1).sum()),
                tint_changed_attributes=not np.array_equal(base, untinted),
                y_range=[float(pos[:, 1].min()), float(pos[:, 1].max())])


def main():
    archive = Archive()
    library = json.loads((LOCAL / "library.json").read_text("utf-8"))
    worlds = json.loads((LOCAL / "worlds.json").read_text("utf-8"))
    source = sha256(archive.index).hexdigest()
    if source != library["worlds"] or source != worlds["source"] or library["schema"] != 5:
        raise ValueError("Expected matching schema 5 assets and world index")
    table = library["world_materials"]
    counts = {}
    for name, field in [("WorldMaterialBlending2Resource", "layerCount"),
                        ("BuildingMaterialBlendingResource", "layerCount"),
                        ("GiVoxelBuildingMaterialResource", "materialCount")]:
        (_, raw), = archive.fetch(name)
        counts[name] = u32(raw, archive.pe.field(name, field))
    pipelines = pipeline_counts(archive)
    report = dict(exe=sha256(archive.pe.exe).hexdigest(), kfc=source,
                  enums={name: enum_values(archive.pe, name) for name in (
                      "WorldMaterialBlending2BakingLayerFlag", "WorldMaterialBlending2MaterialLayerFlag",
                      "GiProbeType", "WorldSdfRayHitType", "VolumetricFog3MaterialType")},
                  compute_variants_checked=sum(p["compute_variants"] for p in pipelines.values()),
                  pipelines=pipelines, native_counts=counts,
                  terrain_86=terrain_example(archive, table),
                  terrain_ids_with_layers=sum(map(bool, table["layers"])), texture_rows=len(table["rows"]),
                  df_materials=len(library["materials"]),
                  df_displacement_slots=sum(bool(slot[0]) for mat in library["materials"]
                                            for slot in mat["displacement"]),
                  region=region_stats(table), scene=scene_check(library))
    print(json.dumps(report, indent=2))


if __name__ == "__main__":
    main()
