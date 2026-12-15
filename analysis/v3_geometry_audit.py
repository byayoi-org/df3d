"""Audit the unedited, source-only v3 selection. No writes to game or project caches.

All vertical tests use voxel column centres and base geometry before visual displacement.
The terrain bake comparison is between two df3d paths, not a native GPU readback.
"""
import json
import re
from collections import Counter
from hashlib import sha256
from pathlib import Path
from struct import unpack, unpack_from

import numpy as np

import render_audit
from render_audit import Archive, World, LOCAL, span, pipeline_counts, enum_values
from prepare import GAME
from render_assets import label
from density import HALO, evaluate
from bake import bake, triangles
from render_tables import decode
from radiance import occupied
from scatter import populate
from edits import overlay, propagate


def read_json(file):
    return json.loads(file.read_text("utf8"))


def binary():
    archive = Archive()
    pe = archive.pe
    version = sha256(pe.exe).hexdigest()
    if version != "598f0973a2bc5752f0e9ce1f70a5fccbe1387f9b9a0a19100b8aa80dabdf21d6":
        raise ValueError("Expected Steam Windows Build 27234833")
    extra = {"snow_displacement_update", "weather_dynamic_wetness", "weather_dynamic_heightmap",
             "dynamic_heightmap", "chunklet_culling"}
    saved = render_audit.GPC
    try:
        render_audit.GPC = saved | extra
        counts = pipeline_counts(archive)
    finally:
        render_audit.GPC = saved
    fields = {}
    for name in ("GiQualitySettings", "GiProbeShadeHitsParameters", "GiProbeShootRaysParameters",
                 "GiReprojectionParameters", "WorldSdfQualitySettings", "ManyLightsShadowsQualitySettings",
                 "BrickCullingShaderParameters", "DecoObjectRuleSet", "SnowDisplacementUpdateParameters",
                 "RenderWeatherDynamicWetnessUpdateConstants"):
        _, stride, members = pe.info(name)
        fields[name] = dict(bytes=stride, offsets=members)
    base = pe.info("GpcResourceBase")[2]
    _, stride, layout = pe.info("GpcComputePipelineResource")
    names = {}
    for _, data in archive.fetch("GpcResource"):
        key = Path(label(data, base["debugName"])).stem
        if key not in counts:
            continue
        pos, n = span(data, base["computePipelines"], stride)
        candidates = [label(data, p + layout["name"]) for p in range(pos, pos+n*stride, stride)]
        if key in extra or key == "gi":
            names[key] = [s for s in candidates if key != "gi" or s.startswith("GiPopulateRaysPipeline_")]
    (_, data), = archive.fetch("RenderSystemResource")
    start = pe.field("RenderSystemResource", "weatherSurfaceMaterialSettings")
    weather = {k: round(unpack_from("<f", data, start+i)[0], 6)
               for k, i in pe.info("WeatherSurfaceMaterialSettings")[2].items() if i < 32}
    log = (GAME / "enshrouded.log").read_text("utf8", errors="replace")
    revision = re.search(r"version ([a-f0-9]{40})", log)
    runtime = {}
    if revision and revision[1].encode() in pe.exe:
        runtime["matching_revision"] = revision[1]
        for line in log.splitlines():
            if "creating render scene" in line and "BrickRenderer" in line:
                runtime["features"] = re.findall(r"[A-Za-z0-9]+", line.split("initial features:")[1])
            found = re.search(r"Created GI (.+?) \(size:\(([\d, ]+)\)\)", line)
            if found:
                runtime[found[1]] = list(map(int, found[2].split(",")))
    return dict(exe_sha256=version, kfc_sha256=sha256(archive.index).hexdigest(), log=runtime,
                groups=len(counts), variants=sum(c["compute_variants"] for c in counts.values()),
                pipelines=counts, selected_compute=names, fields=fields, weather=weather,
                gi_quality=enum_values(pe, "GiQuality"))


def raster_top(top, points, faces):
    """Two-sided vertical intersection, keeping the highest crossing in each XZ column."""
    if not len(faces):
        return
    triangles_xyz = points[faces].astype("f8")
    a, b, c = triangles_xyz.transpose(1, 0, 2)
    u, v = b-a, c-a
    det = u[:, 0]*v[:, 2] - u[:, 2]*v[:, 0]
    lower = np.ceil(triangles_xyz.min(axis=1)[:, ::2]-.5).astype(int).clip(0, top.shape)
    upper = np.floor(triangles_xyz.max(axis=1)[:, ::2]-.5).astype(int).clip(-1, np.array(top.shape)-1)
    width = upper-lower+1
    for dx in range(int(width[:, 0].max())):
        for dz in range(int(width[:, 1].max())):
            i = np.flatnonzero((width[:, 0]>dx) & (width[:, 1]>dz) & (np.abs(det)>1.e-10))
            x, z = lower[i].T + np.array([[dx], [dz]])
            rx, rz = x+.5-a[i, 0], z+.5-a[i, 2]
            s = (rx*v[i, 2]-rz*v[i, 0])/det[i]
            t = (rz*u[i, 0]-rx*u[i, 2])/det[i]
            hit = (s>=-1.e-7) & (t>=-1.e-7) & (s+t<=1.0000001)
            y = a[i, 1]+s*u[i, 1]+t*v[i, 1]
            np.maximum.at(top, (x[hit], z[hit]), y[hit])


def compare_top(grid, tops, spacing):
    solid = occupied(grid)
    raw = np.where(solid, np.arange(grid.shape[1])[None, :, None]+1, 0).max(axis=1)
    total = np.maximum(*tops)
    valid = (raw>1) & (raw<grid.shape[1]) & np.isfinite(total)
    valid[[0,-1], :] = False
    valid[:, [0,-1]] = False
    delta = (total-raw)*spacing
    counts = {}
    for k, take in (("all", valid), ("terrain_top", valid & (tops[0]>tops[1])),
                    ("building_top", valid & (tops[0]<=tops[1]))):
        error = np.abs(delta[take])
        counts[k] = dict(columns=len(error), median_m=float(np.median(error)),
                         p95_m=float(np.quantile(error, .95)), over_half_cell=int((error>spacing/2).sum()),
                         over_one_cell=int((error>spacing).sum()),
                         mesh_higher_by_half_cell=int((delta[take]>spacing/2).sum()),
                         mesh_lower_by_half_cell=int((delta[take]<-spacing/2).sum()))
    return counts


def parent_check(world, origin, size, volume, slots):
    """Compare all native parents with applying the project's octet filter to unchanged data."""
    parent = World(world.name, world.level-1).read(origin//2, size//2)
    core = (slice(HALO, -HALO),)*3
    native = parent[core]
    expected = np.zeros_like(native)
    # Reproduce bincount/argmax, including ties won by the lowest material ID.
    for x in range(len(native)):
        raw = volume[core][2*x:2*x+2].reshape(2, size[1]//2, 2, size[2]//2, 2)
        octets = raw.transpose(1,3,0,2,4).reshape(-1,8)
        ids = octets & 255
        density = np.where(ids>=128, ((octets>>8)&15)*17, np.where(ids>0, octets>>8, 0))
        scores = np.zeros((len(ids), 256), dtype="i4")
        rows = np.arange(len(ids))
        for j in range(8):
            scores[rows, ids[:,j]] += density[:,j]
        winners = scores.argmax(axis=1)
        first = (ids==winners[:,None])
        ordinary = winners | (np.rint(density.mean(axis=1)).astype("i4")<<8)
        building = np.where(first.sum(axis=1)>=4, octets[rows, first.argmax(axis=1)], 0)
        expected[x] = np.where(winners>=128, building, ordinary).reshape(native[x].shape)
    diff = native!=expected
    flip = occupied(native)!=occupied(expected)
    examples = []
    candidates = np.argwhere(flip)
    centre = np.asarray(native.shape)*.5
    order = np.argsort(np.linalg.norm(candidates-centre, axis=1), kind="stable")
    for q in candidates[order[:3]]:
        cell = origin+2*q
        word = int(volume[tuple(q*2+HALO)])
        same, changes = overlay(volume, origin, size, [dict(at=cell.tolist(),word=word)], slots)
        after, _ = propagate(parent, origin//2, same, origin, changes)
        got = int(after[tuple(q+HALO)])
        if got != expected[tuple(q)] or not np.array_equal(volume, same):
            raise ValueError("Vectorized parent projection disagrees with actual edits")
        examples.append(dict(child=cell.tolist(), original_word=word, parent=(cell//2).tolist(),
                             native_parent=int(native[tuple(q)]), after_identical_write=got))
    return dict(count=native.size, word_diff=int(diff.sum()), material_diff=int(((native&255)!=(expected&255)).sum()),
                occupancy_flip=int(flip.sum()), filled_to_empty=int((flip & occupied(native)).sum()),
                empty_to_filled=int((flip & occupied(expected)).sum()), checked_examples=examples)


def geometry():
    path = LOCAL/"render-v3"
    manifest = read_json(path/"manifest.json")
    path /= manifest["snapshot"]
    s = manifest["selection"]
    if (s["level"] != 6 or s["size"] != [256]*3 or s["origin"] != [10112, 1520, 10112]
            or manifest["edits"] or manifest["strict"] or manifest["wide"] or manifest["quantized"]
            or not manifest["source_only"] or s["collision"] or manifest["levels"][0]["region_samples"]):
        raise ValueError("Expected the original surface-only, unedited audit selection")
    world = World(s["world"], s["level"])
    table = decode(read_json(LOCAL/"library.json"), world.record["guid"])
    origin, size = np.array(s["origin"]), np.array(s["size"])
    volume = world.read(origin, size)
    inner = volume[(slice(HALO, -HALO),)*3]
    shape = tuple(size[::-1])+(4,)
    visibility = np.memmap(path/"visibility.rgba", "u1", mode="r", shape=shape).swapaxes(0, 2)
    if not np.array_equal(occupied(inner), visibility[...,0]>0):
        raise ValueError("Visibility R channel differs from the expected source geometry")
    vegetation, lights = populate(volume, np.zeros_like(volume), world, origin, table, manifest["water"], path)
    stats = Counter()
    tops = [np.full((size[0], size[2]), -np.inf) for _ in range(2)]
    for page in manifest["levels"][0]["pages"]:
        offset = np.array(list(map(int, page["path"][:-4].split("-")[1:])))
        box = volume[tuple(slice(i, i+64+2*HALO) for i in offset)]
        p, n, f, raw = evaluate(box, "terrain")
        under = np.zeros(len(n), bool)
        if len(f):
            ids, weights = bake(n, raw, under, table["layers"])
            ids2, weights2 = bake(n, raw, under, table["layers"], strict=True)
            primary = ids[np.arange(len(p)), weights.argmax(axis=1)]
            other = ids2[np.arange(len(p)), weights2.argmax(axis=1)]
            stats.update(records=len(p), mixed_raw=int((raw[:,3:5]>0).any(axis=1).sum()),
                         mixed_layers=int(((weights>0).sum(axis=1)>1).sum()),
                         strict_delta=int(((ids!=ids2)|(weights!=weights2)).any(axis=1).sum()),
                         strict_primary_delta=int((primary!=other).sum()),
                         strict_empty=int((weights2.sum(axis=1)==0).sum()))
            src, idx, palette, mix = triangles(ids, weights, f)
            _, idx2, pal2, mix2 = triangles(ids2, weights2, f, strict=True)
            diff = (palette[idx[:,0]]!=pal2[idx2[:,0]]).any(axis=1) | (mix[idx]!=mix2[idx2]).any(axis=(1,2))
            stats.update(triangles=len(f), strict_triangle_delta=int(diff.sum()),
                         strict_nonunit_corners=int((mix2[idx2].sum(axis=2)!=255).sum()))
        with (path/page["path"]).open("rb") as stream:
            for kind in (0,1):
                count, length = unpack("<II", stream.read(8))
                pos = np.fromfile(stream, "<f4", count*3).reshape(-1,3)
                stream.seek(12*count, 1)
                if kind == 0 and count:
                    actual = np.fromfile(stream, "u1", count*12).reshape(3,count,4).transpose(1,0,2).reshape(count,12)
                    first = np.fromfile(stream, "u1", count*8).reshape(2,count,4).transpose(1,0,2).reshape(count,8)
                    tail = np.fromfile(stream, "<f4", count*4).reshape(2,count,2).transpose(1,0,2).reshape(count,4)
                    if not (np.array_equal(actual,palette) and np.array_equal(first,mix[:,:8])
                            and np.array_equal(np.rint(tail*255),mix[:,8:])):
                        raise ValueError("Current terrain bake differs from cached draw " + page["path"])
                else:
                    stream.seek(4*count, 1)
                faces = np.fromfile(stream, "<u4", length).reshape(-1,3)
                if kind==0 and (len(faces)!=len(f) or (count and not np.array_equal(faces, idx))):
                    raise ValueError("Terrain topology differs from cached draw")
                raster_top(tops[kind], (pos-manifest["start"])/s["spacing"], faces)
            if stream.read(1):
                raise ValueError("Unexpected page suffix")
    probes = {}
    for label_, prefix in (("base",""), ("near","near-")):
        spec = manifest["probes"] if not prefix else manifest["probes"]["near"]
        data = np.fromfile(path/(prefix+"bounce.rgba16"), "<f2").reshape(-1,4)
        hits = np.fromfile(path/(prefix+"hits.bin"), "u1").reshape(-1,12)
        valid = data[:,3]>.5
        d = hits[valid,:6]
        probes[label_] = dict(active=int(valid.sum()), pitch_m=spec["stride"], axes_total=int(d.size),
                              reach_axis_m=spec["reach"]*s["spacing"], directions=spec["rays"],
                              no_axial_hit=int((d==255).sum()), prop_hits=int((hits[valid,6:]==255).sum()),
                              beyond_pack_7=int(((d>7)&(d<255)).sum()))
    return dict(snapshot=manifest["snapshot"], selection=s, source_only=manifest["source_only"],
                levels=[dict(level=q["level"], pages=len(q["pages"]), parents=len(q.get("parents",[])),
                             **q["stats"]) for q in manifest["levels"]], bake=dict(stats),
                top_vs_occupancy=compare_top(inner,tops,s["spacing"]), probes=probes,
                parent_filter=parent_check(world,origin,size,volume,len(table["buildings"])),
                zero_fog_samples=int((visibility[...,3]<128).sum()),
                placed=sum(manifest["instances"].values()), decoration_counts=manifest["decorations"],
                default_lights=len(manifest["lights"]), estimated_scatter={k:len(v) for k,v in vegetation.items()},
                estimated_lights=len(lights), water=manifest["water"])


if __name__ == "__main__":
    print(json.dumps(dict(reference=binary(), current=geometry()), indent=2, allow_nan=False))
