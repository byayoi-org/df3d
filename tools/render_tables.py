"""Read the cached schema-5 draw blocks, including fields omitted from the summary."""
import json
from hashlib import sha256
from struct import unpack_from

from render_assets import span
from worlds import LOCAL


def fog_settings(archive):
    def medium(raw, offset):
        extinction, *rgba, scale = unpack_from('<f4Bf', raw, offset)
        return dict(extinction=extinction, color=[(x/255)**2.2 for x in rgba[:3]], scale=scale)

    (_, raw), = archive.fetch('VolumetricFog3Resource')
    media = [dict(**medium(raw, i), noise=unpack_from('<f', raw, i+12)[0]) for i in range(48, 128, 16)]
    models = {}
    for guid, model in archive.fetch('VolumetricFog3ModelResource'):
        models.setdefault(guid, []).append(dict(tiles=unpack_from('<I', model)[0], content=model[8:24].hex(),
                            grid=unpack_from('<3I', model, 48), bounds=unpack_from('<6i', model, 68),
                            origin=unpack_from('<3i', model, 92)))
    return dict(media=media, height=medium(raw, 140), height_params=unpack_from('<4f', raw, 164),
                noise=unpack_from('<4f', raw, 16), precipitation=unpack_from('<3f', raw, 128), models=models)


def decode(info, guid):
    table = info['world_materials']

    def block(name, key=None):
        records = table['resources'][name + 'Resource']
        item = records[key] if key else next(iter(records.values()))
        with (LOCAL/'assets.bin').open('rb') as data:
            data.seek(item['offset'])
            raw = data.read(item['size'])
        if sha256(raw).hexdigest() != item['sha256']:
            raise ValueError('Corrupt draw block ' + name)
        return raw, item.get('textures', {})

    data, _ = block('WorldMaterialBlending2')
    bake, _ = span(data, 60)
    draw, _ = span(data, 104)
    rows, _ = span(data, 148)
    for i, row in enumerate(table['rows']):
        row['intensity'], row['exposure'] = unpack_from('<2f', data, rows + i*52 + 8)
        row['gi'], = unpack_from('<f', data, rows + i*52 + 44)
    for layers in table['layers']:
        for layer in layers:
            i = layer['index']
            mask, *directions = unpack_from('<I4e', data, bake + i*12)
            flags, start, height, *params = unpack_from('<2If4e4f2e', data, draw + i*40)
            if (mask, flags, start) != (layer['mask'], layer['flags'], layer['rows'][0]):
                raise ValueError('Mismatched layer metadata')
            layer.update(top=directions[:2], bottom=directions[2:], height=height, detail=params[:4],
                         front=params[4:8], blend=params[8:], overlays=flags >> 24)

    data, patches = block('BuildingMaterialBlending')
    draw, size = span(data, 16)
    gi, gi_patches = block('GiVoxelBuildingMaterial')
    light, length = span(gi, 12)
    count, = unpack_from('<I', data)
    if count != unpack_from('<I', gi, 44)[0] or count*392 > size or count*180 > length:
        raise ValueError('Incompatible building material tables')
    channels = {0:'emissive', 12:'albedo', 16:'metallic', 20:'roughness', 24:'reflectance',
                28:'normal', 32:'height', 36:'ao'}
    buildings = []
    for i in range(count):
        base = draw + i*392
        height, noise_height, curve, side_only, a, b, bevel, roof = unpack_from('<3fI3fI', data, base+360)
        textures, bounce = [], []
        for j in range(6):
            slot = 392*i + 60*j
            refs = {name:patches[str(slot+k)] for k, name in channels.items() if str(slot+k) in patches}
            frequency, amplitude, add, emission = unpack_from('<4f', data, draw+slot+44)
            intensity, exposure = unpack_from('<2f', data, draw+slot+4)
            textures.append(dict(channels=refs, frequency=frequency, amplitude=amplitude, add=add, gi=emission,
                                 intensity=intensity, exposure=exposure))
        for j in range(3):
            slot = 180*i + 60*j
            values = unpack_from('<13f', gi, light+slot)
            bounce.append(dict(color=values[:3], roughness=values[3], emission=values[4:7], gain=values[7],
                               metallic=values[10], reflectance=values[11], frequency=values[12],
                               albedo=gi_patches.get(str(slot+56)), emissive=gi_patches.get(str(slot+52))))
        buildings.append(dict(rows=textures, gi=bounce, bevel=bevel, roof=bool(roof), height=height,
                              noise_height=noise_height, curve=curve, side_only=side_only, noise=[a,b]))
    fog = {}
    if guid in table['resources']['VoxelWorldFog3Resource']:
        raw, _ = block('VoxelWorldFog3', guid)
        mapping, _ = block('FogVoxelMapping', raw[:16].hex())
        first, count = span(mapping, 0, 48)
        for i in range(count):
            p = first + 48*i
            kind, level, removal = unpack_from('<BB2xI', mapping, p)
            fog[i+1] = dict(kind=kind, level=level, removal=removal, offset=0,
                            bounds=unpack_from('<3f4x3f', mapping, p+16))
        first, count = span(raw, 16, 36)
        for i in range(count):
            resource, part, y, kind, level, removal = unpack_from('<16sIf3I', raw, first+36*i)
            if part+1 in fog:
                fog[part+1].update(resource=resource.hex(), part=part, offset=y,
                                   instance_kind=kind, instance_level=level, instance_removal=removal)
    return dict(layers=table['layers'], rows=table['rows'], buildings=buildings, fog=fog)


def load_atmosphere(info):
    if 'atmosphere' in info['world_materials']:
        return info['world_materials']['atmosphere']
    cache = LOCAL/'atmosphere.json'
    if cache.exists():
        data = json.loads(cache.read_text('utf-8'))
        if data['source'] == info['worlds'] and isinstance(next(iter(data['atmosphere']['models'].values())), list):
            return data['atmosphere']
    from prepare import Archive, GAME
    if (GAME/'enshrouded.kfc').is_file():
        archive = Archive()
        if sha256(archive.index).hexdigest() != info['worlds']:
            raise ValueError('Archive changed since initial import')
        settings = fog_settings(archive)
        cache.write_text(json.dumps(dict(source=info['worlds'], atmosphere=settings)), encoding='utf-8')
        return settings
    # Old offline caches do not contain the global medium.
    return dict(media=[dict(extinction=.1, color=[.7,.8,.9], scale=.3, noise=.5)],
                precipitation=[.001,.002,.002], models={})
