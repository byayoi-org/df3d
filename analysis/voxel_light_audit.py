"""Read-only cross-checks for the post-implementation Build 27234833 review.

Run with the same Python environment as render_audit.py. Only writes JSON to stdout.
Uses the default .local/render sample, never changes the selected region or game.
"""
from collections import Counter
from hashlib import sha256
import json
from pathlib import Path
from struct import unpack_from

import numpy as np

from render_audit import Archive, HALO, LOCAL, World, enum_values, evaluate, pipeline_counts, span, u32
from bake import bake, normalized
from render_region import irradiance
from render_tables import decode


def histogram(values):
    keys, counts = np.unique(values, return_counts=True)
    return {str(int(k)): int(n) for k, n in zip(keys, counts)}


def building_rules(archive, grid, table):
    pe = archive.pe
    mapping = {v:k for k,v in enum_values(pe, "BuildingMappingType").items()}
    kinds = {v:k for k,v in enum_values(pe, "DecoObjectRuleType").items()}
    name = "BuildingMaterialParametersResource"
    (_, data), = archive.fetch(name)
    _, stride, m = pe.info("BuildingMaterialParameters")
    _, width, rule = pe.info("DecoObjectRuleSet")
    start, count = span(data, pe.field(name, "materials"), stride)
    pool, length = span(data, pe.field(name, "decoObjectModels"), 16)
    if (stride, width, count) != (12, 80, len(table["buildings"])):
        raise ValueError("Unexpected material or rule layout")
    totals, selected = Counter(), {}
    special = grid[(grid & 255) >= 128]
    for i in range(count):
        base = start + i*stride
        first, n = span(data, base + m["decoObjectRules"], width)
        types, indices = [], []
        flags = Counter()
        for pos in range(first, first+n*width, width):
            types.append(kinds[data[pos+rule["rule"]]])
            for field in ("onDestructionEdge", "hideUnderRoof", "limitOnePerVoxel", "symmetrical"):
                flags[field] += int(data[pos+rule[field]] != 0)
            for field in ("startModels", "middleModels", "endModels"):
                offset, size = span(data, pos + rule[field], 4)
                indices.extend(unpack_from(f"<{size}I", data, offset))
        if any(idx >= length for idx in indices):
            raise ValueError("Decoration model index outside table")
        mode = mapping[data[base+m["mapping"]]]
        totals.update({"rules":n, "slots_with_rules":int(n>0), mode:1})
        values = special[(special & 255) == 128+i]
        if len(values):
            selected[i] = dict(mapping=mode, samples=len(values), high_byte=histogram(values>>8),
                               rules=n, flags=dict(flags), rule_types=types,
                               unique_model_indices=len(set(indices)), model_refs=len(indices),
                               gi_albedo_refs=sum(bool(r["albedo"]) for r in table["buildings"][i]["gi"]))
    return dict(type_hash=hex(pe.info(name)[0]), bytes=len(data), material_slots=count,
                rule_types=len(kinds), model_slots=length, distinct_models=len({
                    data[p:p+16] for p in range(pool,pool+length*16,16)}),
                totals=dict(totals), active=selected)


def fog_resources(archive, guid):
    name = "VolumetricFog3ModelResource"
    fields = archive.pe.info(name)[2]
    counts = Counter()
    for owner, data in archive.fetch(name):
        tiles = u32(data, fields["tileCount"])
        key = data[fields["tileDataContent"]:fields["tileDataContent"]+16]
        if tiles:
            if len(archive.read_content(key)) != 4096*tiles:
                raise ValueError("Unexpected tile payload")
            if span(data, fields["tilePackedBounds"], 4)[1] != tiles:
                raise ValueError("Unexpected tile bounds")
            xyz = unpack_from("<3I", data, fields["sizeInTiles"])
            if span(data, fields["tileIndirectionData"], 2)[1] != int(np.prod(xyz)):
                raise ValueError("Unexpected indirection table")
        counts.update(records=1, nonempty=int(tiles>0), tiles=tiles, referenced_bytes=tiles*4096)
        if owner == guid:
            counts.update(world_records=1, world_nonempty=int(tiles>0), world_tiles=tiles)
    return dict(counts)


def probe_check(padded, stride, table):
    # Reproduce render_region.generate's binary occupancy, not the smoothed zero surface.
    mat = padded & 255
    special = mat >= 128
    occupied = np.where(special, (padded & 0xf00) != 0, (mat > 0) & (padded >= 32768))
    inner = (slice(HALO,-HALO),)*3
    fine = occupied[inner]
    sample = (slice(None,None,stride),)*3
    coarse = fine[sample]
    ids = mat[inner][sample]
    grid = np.where(coarse, np.where(ids>=128,ids,1),0).astype("u1")
    baked = irradiance(grid,table["buildings"]).transpose(2,1,0,3)
    if baked.tobytes() != (LOCAL/"render/probes.rgba").read_bytes():
        raise ValueError("Rebuilt probes differ from current cache")
    shape = tuple(i for n in coarse.shape for i in (n,stride))
    total = fine.reshape(shape).sum(axis=(1,3,5))
    mixed = (total > 0) & (total < stride**3)
    # Compare the SAME vertical ray from a coarse air point to the top of the selection.
    def sky(air):
        return np.logical_and.accumulate(air[:,::-1], axis=1)[:,::-1]
    a, b = sky(~coarse), sky(~fine)[sample]
    if np.any(b & ~a):
        raise ValueError("Unexpected sky classification")
    missed = a & ~b
    # Count emitted building quads bordering occupied ordinary samples, not visible pixels.
    building = special & occupied
    ordinary = ~special & occupied
    faces, buried = 0, 0
    for axis in range(3):
        for sign in (-1,1):
            at = list(inner)
            at[axis] = slice(HALO+sign,-HALO+sign)
            faces += np.count_nonzero(building[inner] & ~building[tuple(at)])
            buried += np.count_nonzero(building[inner] & ordinary[tuple(at)])
    return occupied, dict(stride_samples=stride, cells=coarse.size, mixed=int(mixed.sum()),
                          mixed_sampled_air=int((mixed & ~coarse).sum()),
                          sky_full_stride=int(a.sum()), sky_fine_step=int(b.sum()),
                          false_open=int(missed.sum()), affected_columns=int(missed.any(axis=1).sum()),
                          building_quads=int(faces), adjacent_ordinary_solid=int(buried))


def fog_mask(archive, world, origin, size):
    """Static lookup at initial state only. No simulated save/removal state."""
    guid = world.record["guid"]
    fog = World(guid + ":fog",world.level)
    if world.record["origin"] != fog.record["origin"]:
        raise ValueError("Different transforms")
    desc = dict(archive.fetch("VoxelWorldFog3Resource"))[guid]
    key = archive.pe.field("VoxelWorldFog3Resource","voxelMapping")
    data = dict(archive.fetch("FogVoxelMappingResource"))[desc[key:key+16].hex()]
    _,stride,fields = archive.pe.info("FogVoxelMappingInfo")
    first,count = span(data,archive.pe.field("FogVoxelMappingResource","mapping"),stride)
    types = enum_values(archive.pe,"FogVoxelMappingType")
    lookup = np.zeros(256,"u1")
    for i in range(count):
        p = first+i*stride
        if data[p+fields["type"]] == types["Gameplay"]:
            lookup[i+1] = (data[p+fields["level"]]+1) & 255
    raw = fog.read(origin,size)
    if (raw & 255).max() > count:
        raise ValueError("Unknown mapping row")
    return lookup[raw & 255] != 0, dict(
        mapping_types=types, medium_types=enum_values(archive.pe,"VolumetricFog3MaterialType"),
        rows=count, raw_with_halo=histogram(raw), active_lookup_rows=int(np.count_nonzero(lookup)))


def terrain_check(padded, occupied, table, level, mask):
    # Mirror the base draw pages, including duplicate boundary records. No near subdivision.
    top = np.where(occupied,np.arange(padded.shape[1])[None,:,None],-1).max(axis=1)-HALO
    totals = Counter()
    parts = []
    for page in level["pages"]:
        x,y,z = map(int, Path(page["path"]).stem.split("-")[1:])
        box = padded[x:x+64+2*HALO,y:y+64+2*HALO,z:z+64+2*HALO]
        p,n,f,r = evaluate(box,"terrain")
        if not len(p):
            continue
        q,m,h,s = evaluate(box,"terrain-wide")
        for a,b in ((p,q),(n,m),(f,h)):
            np.testing.assert_array_equal(a,b)
        # Use integer page coordinates, just like the exporter.
        cells = np.floor(p).astype(int)+[x+HALO,y+HALO,z+HALO]
        ceiling = top[cells[:,0],cells[:,2]]
        under = ceiling > y+p[:,1]+2
        parts.append((r,n,under))
        totals.update(records=len(p), triangles=len(f), underground=int(under.sum()),
                      wide_changes_material_or_weight=int(np.any(r[:,:5]!=s[:,:5],axis=1).sum()),
                      wide_changes_primary=int((r[:,0]!=s[:,0]).sum()))
    r,n,under = [np.concatenate(arrays) for arrays in zip(*parts)]
    for field, key in (("records","records"),("triangles","terrain"),("underground","underground")):
        if totals[field] != level["stats"][key]:
            raise ValueError("Manifest mismatch: "+key)
    # Isolate the two scalar quantizers. No claim of a native frame or full bake parity.
    secondary = r[:,3:5].astype("i4")
    codes = secondary >> 5
    project = codes/8
    expanded = (codes*255//7)/255
    _, weights = bake(n,r,under,table["layers"],True)
    if mask.any():
        raise ValueError("This control requires an entirely zero local Underworld mask")
    # Isolate the area flag on identical df3d vertices before quantizing any weights.
    ids, w = bake(n,r,under,table["layers"])
    surface_ids, surface_w = bake(n,r,np.zeros_like(under),table["layers"])
    changed = np.any((ids!=surface_ids) | (w!=surface_w),axis=1)
    dominant = lambda a,b: a[np.arange(len(a)),b.argmax(axis=1)]
    totals.update(area_changes_layer_or_weight=int(changed.sum()),
                  area_changes_dominant=int((dominant(ids,w)!=dominant(surface_ids,surface_w)).sum()))
    independent = np.floor(weights.astype(float)*15/255+.5).astype("u1")
    cumul = normalized(weights.astype(float),15)
    totals.update(secondary_nonzero=int(np.any(secondary!=0,axis=1).sum()),
                  secondary_erased_records=int(np.any((secondary>0)&(codes==0),axis=1).sum()),
                  secondary_decode_diff=int(np.any(project!=expanded,axis=1).sum()),
                  max_secondary_abs_diff=float(np.abs(project-expanded).max()),
                  nibble_rounding_diff=int(np.any(independent!=cumul,axis=1).sum()))
    return dict(**totals, area_changed_by_primary=histogram(r[changed,0]),
                secondary_codes=histogram(codes), independent_nibble_sum=histogram(independent.sum(axis=1)))


def textures(manifest, info):
    refs = {ref for kind in ("layers","buildings") for layer in manifest[kind].values()
            for row in layer["rows"] for ref in row["channels"].values()}
    images = [info["textures"][key] for key in refs]
    bpp = sum(1 if r["format"] in (146,141) else .5 for r in images)
    report = {"used":len(refs),"original_width":histogram([r["width"] for r in images])}
    for renderer,width in (("forward_plus",1024),("gl",512)):
        while width>128 and bpp*width*width*1.34>256*1024**2:
            width //= 2
        report[renderer] = dict(array_width=width, reduced=sum(r["width"]>width for r in images))
    return report


def audit():
    archive = Archive()
    exe = sha256(archive.pe.exe).hexdigest()
    kfc = sha256(archive.index).hexdigest()
    baseline = json.loads(Path(__file__).with_name("render_audit_27234833.json").read_text("utf-8"))
    pipelines = pipeline_counts(archive)
    if (exe,kfc,json.loads(json.dumps(pipelines))) != (baseline["exe"],baseline["kfc"],baseline["pipelines"]):
        raise ValueError("Different game build or compute pipelines")
    info = json.loads((LOCAL/"library.json").read_text("utf-8"))
    manifest = json.loads((LOCAL/"render/manifest.json").read_text("utf-8"))
    selection = manifest["selection"]
    if (selection["source"] != kfc or info["worlds"] != kfc or manifest["version"] != 2
            or selection["size"] != [256]*3 or not manifest["detail"] or manifest["wide"]
            or manifest["area"] != "auto" or selection["level"]!=6):
        raise ValueError("Expected the default 256-cubed, level 6 render cache")
    world = World(selection["world"],selection["level"])
    guid = world.record["guid"]
    table = decode(info,guid)
    padded = world.read(selection["origin"],selection["size"])
    level = manifest["levels"][0]
    stride = int(manifest["probes"]["stride"]/world.spacing)
    occupied, probes = probe_check(padded,stride,table)
    mask, area = fog_mask(archive,world,selection["origin"],selection["size"])
    fog_box = [9744,1568,9408]
    fog_control, _ = fog_mask(archive,world,fog_box,[96]*3)
    area.update(fog_box=fog_box, fog_size=[96]*3,
                active_fog_samples=int(fog_control[HALO:-HALO,HALO:-HALO,HALO:-HALO].sum()))
    if 2*probes["building_quads"] != level["stats"]["buildings"]:
        raise ValueError("Building count changed")
    return dict(exe=exe, kfc=kfc, selection=selection,
                checked_variants=sum(group["compute_variants"] for group in pipelines.values()),
                building=building_rules(archive,padded[HALO:-HALO,HALO:-HALO,HALO:-HALO],table),
                terrain=terrain_check(padded,occupied,table,level,mask), area=area,
                textures=textures(manifest,info), probes=probes,
                fog=fog_resources(archive,guid))


if __name__ == "__main__":
    print(json.dumps(audit(), indent=2, allow_nan=False))
