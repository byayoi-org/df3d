"""Follow the render block patch points instead of treating brush names as world IDs."""

from hashlib import sha256
from math import isclose
from struct import unpack_from

from render_assets import label, span


def render_block(assets, resource, field, data):
    reflection = assets.archive.pe
    base = reflection.field(resource, field)
    _, _, layout = reflection.info('RenderDataBlock')
    stride = reflection.info('RenderDataBlockTextureParameter')[1]
    start, count = span(data, base + layout['textures'], stride)
    textures = []
    for pos in range(start, start + count * stride, stride):
        textures.append((label(data, pos + 80), assets.texture(data, pos)))
    patch_stride = reflection.info('RenderDataBlockPatchPoint')[1]
    if patch_stride != 16:
        raise ValueError('Unexpected patch point layout')
    first, length = span(data, base + layout['patchPoints'], patch_stride)
    _, size = span(data, base + layout['data'])
    bindings = {}
    for pos in range(first, first + length * patch_stride, patch_stride):
        kind, offset, width, index = unpack_from('<4I', data, pos)
        if offset + width > size:
            raise ValueError('Patch outside render block')
        if kind == 0:
            if width != 4 or index >= len(textures) or offset in bindings:
                raise ValueError('Invalid texture patch')
            bindings[offset] = textures[index]
    return bindings


def terrain_table(archive, data, bindings):
    fields = archive.pe.info('WorldMaterialBlending2Resource')[2]
    data_offset = archive.pe.field('RenderDataBlock', 'data')
    mapping, mapping_size = span(data, fields['bakingVoxelMaterialDataBlock'] + data_offset)
    baking, baking_size = span(data, fields['bakingLayerDataBlock'] + data_offset)
    layers, layers_size = span(data, fields['renderingLayerDataBlock'] + data_offset)
    textures, textures_size = span(data, fields['renderingTextureDataBlock'] + data_offset)
    count, = unpack_from('<I', data, fields['layerCount'])
    if mapping_size != 128 * 4 or count * 40 > layers_size or count * 12 > baking_size or textures_size % 52:
        raise ValueError('Unknown terrain table layout')
    rows = {}
    channels = {4: 'emissive', 16: 'albedo', 20: 'roughness', 24: 'normal', 28: 'height', 32: 'ao'}
    for offset, (name, ref) in bindings.items():
        index, field = divmod(offset, 52)
        if field not in channels or not name.endswith('_' + channels[field]):
            raise ValueError('Unexpected texture semantic ' + name)
        row = rows.setdefault(index, dict(channels={}))
        row['channels'][channels[field]] = ref
        if field == 16:
            row['name'] = name
            row['frequency'], = unpack_from('<f', data, textures + index * 52)
            row['amplitude'], row['add'] = unpack_from('<ff', data, textures + index * 52 + 36)
    if set(rows) != set(range(len(rows))) or any(not {'albedo', 'normal', 'height', 'ao', 'roughness'} <=
                                                row['channels'].keys() for row in rows.values()):
        raise ValueError('Incomplete world material row')
    layers_by_id = []
    for material in range(128):
        first, length = unpack_from('<HH', data, mapping + material * 4)
        if first + length > count:
            raise ValueError('Invalid voxel layer span')
        entries = []
        for index in range(first, first + length):
            flags, start = unpack_from('<II', data, layers + index * 40)
            end = unpack_from('<I', data, layers + (index + 1) * 40 + 4)[0] if index + 1 < count else len(rows)
            if not start < end <= len(rows):
                raise ValueError('Invalid voxel texture span')
            mask, = unpack_from('<I', data, baking + index * 12)
            entries.append(dict(index=index, flags=flags, mask=mask, rows=list(range(start, end))))
        layers_by_id.append(entries)
    return dict(layers=layers_by_id, rows=[rows[index] for index in range(len(rows))])


def import_tables(assets, worlds, materials):
    archive = assets.archive
    main = max((item for item in worlds['records'].values() if item['kind'] == 'solid'),
               key=lambda item: item['size'][0] * item['size'][2])
    displacement = archive.read_content(bytes.fromhex(main['cpuDisplacement']))
    slots = unpack_from('<256I', displacement)
    result = dict(resources={}, displacement=[assets.save(displacement), len(displacement), sha256(displacement).hexdigest()])
    blocks = {'WorldMaterialBlending2Resource': 'renderingTextureDataBlock',
              'BuildingMaterialBlendingResource': 'renderingDataBlock', 'GiVoxelBuildingMaterialResource': 'dataBlock'}
    for name in [*blocks, 'VoxelTemperatureResource', 'VoxelWorldFog3Resource', 'FogVoxelMappingResource',
                 'VoxelMaterialVfxDataResource', 'VoxelBlueprintMaterialPoolRegistryResource', 'VoxelBlueprintItemRegistryResource']:
        for guid, raw in archive.fetch(name):
            entry = dict(offset=assets.save(raw), size=len(raw), sha256=sha256(raw).hexdigest())
            result['resources'].setdefault(name, {})[guid] = entry
            if name in blocks:
                bindings = render_block(assets, name, blocks[name], raw)
                entry['textures'] = {offset: ref for offset, (_, ref) in bindings.items()}
                if name == 'WorldMaterialBlending2Resource':
                    result.update(terrain_table(archive, raw, bindings))
    matches = {}
    result['slot_rows'] = [[] for _ in slots]
    for index, layers in enumerate(result['layers']):
        for side in (0, 1):
            offset = slots[2 * index + side]
            if not offset:
                continue
            freq, scale, bias, width, height = unpack_from('<3fII', displacement, offset)
            if offset < 1024 or not width or not height or offset + 20 + width * height > len(displacement):
                raise ValueError('Invalid world displacement slot')
            for layer in layers:
                for row_id in layer['rows']:
                    row = result['rows'][row_id]
                    if (row['frequency'] == freq and row['amplitude'] == scale and
                            isclose(row['add'], -scale * bias, rel_tol=1e-6, abs_tol=1e-8)):
                        matches.setdefault((row['name'], side), set()).add((offset, freq))
                        result['slot_rows'][2 * index + side].append(row_id)
    for entry in materials:
        entry['displacement'] = []
        for side in (0, 1):
            found = matches.get((entry['name'], side), set())
            entry['displacement'].append(next(iter(found)) if len(found) == 1 else (0, 0))
    from render_tables import fog_settings
    result["atmosphere"] = fog_settings(archive)
    return result
