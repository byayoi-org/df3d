"""Read native brush grids and cache their surfaces in voxel units."""

from hashlib import sha256
from itertools import product
from math import prod
from struct import unpack_from

import numpy as np

from density import density_surface
from render_assets import span

AXES = np.eye(3, dtype=int)


def blueprints(archive):
    registry = "VoxelBlueprintItemRegistryResource"
    items = archive.pe.field(registry, "blueprintItems")
    _, stride, fields = archive.pe.info("VoxelBlueprintItem")
    result = {}
    for guid, data in archive.fetch(registry):
        start, count = span(data, items, stride)
        for offset in range(start, start + count * stride, stride):
            item = unpack_from("<I", data, offset + fields["itemId"])[0]
            size = unpack_from("<3I", data, offset + fields["size"])
            packed = data[offset + fields["isDataCompressed"]]
            begin, length = span(data, offset + fields["data"])
            expected = (prod(size) + 7) // 8 if packed else prod(size)
            if packed not in (0, 1) or not expected or length != expected:
                raise ValueError(f"Invalid voxel blueprint {guid}:{item}")
            cells = data[begin:begin + length]
            if packed:
                cells = np.unpackbits(np.frombuffer(cells, 'u1'), bitorder='little')[:prod(size)].tobytes()
            result.setdefault((size, packed, cells), []).append(item)
    return result


def block_surface(grid):
    vertices, normals, codes, triangles = [], [], [], []
    for axis, sign in product(range(3), (-1, 1)):
        horizontal, vertical = (axis + 1) % 3, (axis + 2) % 3
        layers = grid.transpose(axis, vertical, horizontal)
        depth, rows, cols = layers.shape
        for layer, cells in enumerate(layers):
            mask = cells.copy()
            if 0 <= layer + sign < depth:
                mask[layers[layer + sign] != 0] = 0
            for row, col in zip(*np.nonzero(mask)):
                code = mask[row, col]
                if not code:
                    continue
                right, bottom = col + 1, row + 1
                while right < cols and mask[row, right] == code:
                    right += 1
                while bottom < rows and (mask[bottom, col:right] == code).all():
                    bottom += 1
                mask[row:bottom, col:right] = 0
                origin = AXES[axis] * (layer + int(sign > 0)) + AXES[horizontal] * col + AXES[vertical] * row
                across = AXES[horizontal] * (right - col)
                down = AXES[vertical] * (bottom - row)
                base = len(vertices)
                vertices.extend((origin, origin + across, origin + across + down, origin + down))
                normals.extend([AXES[axis] * sign] * 4)
                codes.extend([code] * 4)
                faces = np.array([[0, 1, 2], [0, 2, 3]]) + base
                triangles.extend(faces[:, ::-1] if sign > 0 else faces)
    if not vertices:
        raise ValueError("Empty voxel model")
    return np.asarray(vertices), np.asarray(normals), np.asarray(triangles), codes


def building_grid(grid, registry):
    candidates = []
    for code in np.unique(grid):
        if not code:
            continue
        occupied = grid == code
        matches = registry.get((grid.shape, 1, occupied.tobytes(order="F")))
        if matches:
            candidates.append((occupied, matches))
    if len(candidates) == 1:
        occupied, matches = candidates[0]
        return np.where(occupied, grid, 0), matches
    return grid, registry.get((grid.shape, 1, (grid != 0).tobytes(order="F")), [])


def encode_model(data, fields, registry):
    size = unpack_from("<3I", data, fields["size"])
    start, count = span(data, fields["data"])
    terrain = data[fields["isTerrain"]]
    if not count or count != prod(size) or terrain not in (0, 1):
        raise ValueError("Invalid voxel dimensions or density flag")
    cells = data[start:start + count]
    values = np.frombuffer(cells, 'u1')
    grid = values.reshape(size, order="F")
    if terrain:
        matches = registry.get((size, 0, cells), [])
        positions, normals, indices = density_surface(grid)
        codes = np.zeros(len(positions))
    else:
        grid, matches = building_grid(grid, registry)
        positions, normals, indices, codes = block_surface(grid)
    positions = (positions - np.array([size[0] * 0.5, 0, size[2] * 0.5])).astype('<f4')
    attributes = np.column_stack((codes, positions[:, 1] / size[1])).astype('<f4')
    if not np.isfinite(normals).all() or not np.isfinite(positions).all():
        raise ValueError("Non-finite voxel geometry")
    payload = b''.join((cells, positions.tobytes(), normals.astype('<f4').tobytes(),
                        attributes.tobytes(), indices.astype('<i4').tobytes()))
    meta = dict(size=size, density=bool(terrain), blueprints=matches, vertices=len(positions),
                indices=indices.size, cells_sha256=sha256(cells).hexdigest(), sha256=sha256(payload).hexdigest())
    return meta, payload


def extract_models(archive, assets, aliases):
    registry = blueprints(archive)
    fields = archive.pe.info("VoxelModelResource")[2]
    models = {}
    for guid, data in archive.fetch("VoxelModelResource"):
        if guid in models:
            raise ValueError(f"Duplicate voxel model {guid}")
        meta, payload = encode_model(data, fields, registry)
        meta['offset'] = assets.save(payload)
        models[guid] = meta
    for name, guid in aliases.items():
        if guid not in models:
            raise ValueError(f"Missing voxel brush: {name} ({guid})")
    return models
