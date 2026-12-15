"""Optional scene payloads for existing schema-5 libraries, keyed by KFC digest."""
from hashlib import sha256
import json
import os
from struct import unpack_from
from render_assets import RenderAssets, span
from worlds import LOCAL

RULES = """RoofTop RoofTopSmall RoofSideLeft RoofSideRight RoofBottomSideLeft RoofBottomSideRight
RoofBottom RoofBrokenSideLeft RoofBrokenSideRight RoofBrokenTop SupportBeams MaterialEdgeTop
MaterialEdgeTopCornerOuter MaterialEdgeBottom MaterialEdgeBottomCornerOuter MaterialEdgeLeft
MaterialEdgeRight MaterialEdgeSideBoth WallCornerOuter WallCornerOuterSmall WallCeilingCorner
WallCeilingCornerSmall WallCeilingCornerOuter WallCeilingCornerOuterSmall WallFloorCorner
WallFloorCornerOuter WallEndSide VoxelEdgeSide VoxelEdgeTop VoxelEdgeBottom Stairs HangingCeilingEdge
MaterialChangeTop MaterialChangeTopIn MaterialChangeTopOut""".split()


def parameters(archive):
    (_, data), = archive.fetch('BuildingMaterialParametersResource')
    first, count = span(data, 0, 12)
    pool, length = span(data, 8, 16)
    models = [data[p:p+16].hex() for p in range(pool,pool+length*16,16)]
    slots = []
    for i in range(count):
        base = first+i*12
        start,n = span(data,base+4,80)
        rules = []
        for p in range(start,start+80*n,80):
            typ,mode,damage,limit,sym = unpack_from('<5B',data,p)
            groups = []
            for field in (52,60,68):
                off,num = span(data,p+field,4)
                groups.append([models[k] for k in unpack_from(f'<{num}I',data,off)])
            rules.append(dict(type=RULES[typ], mode=mode, damage=bool(damage), limit=bool(limit),
                              symmetric=bool(sym), density=unpack_from('<f',data,p+8)[0],
                              offset=unpack_from('<3f',data,p+16), rotation=unpack_from('<3f',data,p+32),
                              fixed=bool(data[p+48]), hide=bool(data[p+49]), parts=groups))
        slots.append(dict(mapping=data[base],side=bool(data[base+1]),rules=rules))
    return slots, set(models)


def build(archive, source, output):
    slots,wanted = parameters(archive)
    assets = RenderAssets(archive,output)
    volumes = {}
    for guid,part,d in archive.fetch_parts('VolumetricFog3ModelResource'):
        count, = unpack_from('<I',d)
        if not count:
            continue
        size = unpack_from('<3I',d,48)
        ind,n = span(d,60,2)
        ranges,num = span(d,40,4)
        payload = archive.read_content(d[8:24])
        if n!=size[0]*size[1]*size[2] or num!=count or len(payload)!=count*4096:
            raise ValueError('Invalid fog tile payload')
        key = f'{guid}:{part}'
        if key in volumes:
            raise ValueError('Duplicate model part')
        volumes[key] = dict(size=size, origin=unpack_from('<3i',d,92), bounds=unpack_from('<6i',d,68),
                            count=count, index=assets.save(d[ind:ind+n*2]),
                            ranges=assets.save(d[ranges:ranges+4*count]), data=assets.save(payload))
    water = {}
    for guid,d in archive.fetch('WaterWorldResource'):
        water[guid] = dict(size=unpack_from('<2I',d),origin=unpack_from('<3f',d,8),chunks={})
    for guid,part,d in archive.fetch_parts('WaterChunkResource'):
        if d[32]:
            pos,n = span(d,36,8)
            raw = archive.read_content(d[:16])
            water[guid]['chunks'][str(part)] = [assets.save(d[pos:pos+n*8]),n,len(raw)]
            assets.save(raw)
    archive.resources.sort(key=lambda v:v[1][0])
    assets.source_materials = dict(archive.fetch('RenderMaterialResource'))
    props = {}
    for guid,d in archive.fetch('RenderModel'):
        if guid in wanted:
            props[guid] = assets.model(guid,d,False)
    if props.keys()!=wanted:
        raise ValueError('Missing decoration models')
    return dict(version=2,water=water,source=source,slots=slots,volumes=volumes,props=props,
                surfaces=assets.materials,textures=assets.textures,bytes=output.tell(),
                sha256=assets.digest.hexdigest())


def load(source, archive=None):
    manifest = LOCAL/'scene.json'
    binary = LOCAL/'scene.bin'
    if manifest.exists() and binary.exists():
        data = json.loads(manifest.read_text('utf-8'))
        if data.get('version')==2 and data['source']==source and binary.stat().st_size==data['bytes']:
            return data
    if archive is None:
        from prepare import Archive, GAME
        if not (GAME/'enshrouded.kfc').exists():
            raise ValueError('First scene import requires ENSHROUDED_DIR or a matching .local/scene cache')
        archive = Archive()
    if sha256(archive.index).hexdigest()!=source:
        raise ValueError('KFC mismatch, rebuild the library')
    tmp = LOCAL/f'scene.{os.getpid()}.tmp'
    meta = tmp.with_suffix('.json.tmp')
    try:
        with tmp.open('wb') as f:
            data = build(archive,source,f)
        meta.write_text(json.dumps(data,separators=(',',':')),encoding='utf-8')
        tmp.replace(binary)
        meta.replace(manifest)
    finally:
        tmp.unlink(missing_ok=True)
        meta.unlink(missing_ok=True)
    return data


if __name__ == '__main__':
    data = load(json.loads((LOCAL/'library.json').read_text('utf-8'))['worlds'])
    print(len(data['props']),len(data['volumes']),data['bytes'])
