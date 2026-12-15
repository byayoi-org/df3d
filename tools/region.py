"""Read a spatial selection of native voxels with a complete cross-page halo."""

import argparse
from hashlib import sha256
import json
from math import ceil
import os
from struct import pack, unpack_from
import subprocess

import numpy as np

from density import HALO, evaluate
from worlds import CACHE, INDEX, LOCAL, WORKER


class World:
    def __init__(self, name=None, level=6):
        index = json.loads(INDEX.read_text('utf-8'))
        if index['schema'] != 1 or CACHE.stat().st_size != index['bytes']:
            raise ValueError('Incomplete world cache; run tools/worlds.py')
        self.contents = index['contents']
        records = index['records']
        self.name = name or max((key for key in records if key.endswith(':solid')),
                                key=lambda key: np.prod(records[key]['size']))
        self.record = records[self.name]
        if not 0 <= level < len(self.record['levels']):
            raise ValueError('No such level')
        self.level = level
        self.grid = self.record['levels'][level]
        self.spacing = 32.0 / (1 << level)
        self.extent = tuple(ceil(length / self.spacing) for length in self.record['size'])

    def content(self, key):
        offset, length, digest = self.contents[key]
        with CACHE.open('rb') as file:
            file.seek(offset)
            data = file.read(length)
        if len(data) != length or sha256(data).hexdigest() != digest:
            raise ValueError('Corrupt world payload ' + key)
        return data

    def read(self, origin, size):
        left, bottom, back = origin
        width, height, depth = size
        if min(size) < 1:
            raise ValueError('Empty region')
        page_width, page_depth = self.grid['shape']
        pages = []
        for row in range(max(0, (back - HALO) // page_depth),
                         min(self.grid['rows'], (back + depth + HALO - 1) // page_depth + 1)):
            for col in range(max(0, (left - HALO) // page_width),
                             min(self.grid['cols'], (left + width + HALO - 1) // page_width + 1)):
                key = self.grid['pages'][row * self.grid['cols'] + col]
                data = self.content(key)
                if data[0] * 8 > page_width or data[1] * 8 > page_depth:
                    raise ValueError('Tile larger than descriptor')
                header = pack('<3iI', col * page_width - left, -bottom, row * page_depth - back, len(data))
                pages.append(header + data)
        request = pack('<3iI', *size, len(pages)) + b''.join(pages)
        response = subprocess.check_output([WORKER, 'region'], input=request)
        shape = tuple(length + 2 * HALO for length in size)
        return np.frombuffer(response, '<u2').reshape(shape, order='F')

    def displace(self, points, normals, layers):
        if 'cpuDisplacement' not in self.record:
            return points
        data = self.content(self.record['cpuDisplacement'])
        offsets = np.frombuffer(data, '<u4', 256)
        facing = normals[:, 1]
        side = facing < .707
        slots = layers[:, 0].astype('i4') * 2 + side
        active = (facing > -.707) & (layers[:, 0] > 0)
        result = points.copy()
        for slot in np.unique(slots[active]):
            offset = int(offsets[slot])
            if not offset:
                continue
            freq, scale, bias, width, height = unpack_from('<3fII', data, offset)
            if offset < offsets.nbytes or not width or not height:
                raise ValueError('Invalid CPU displacement record')
            samples = np.frombuffer(data, 'u1', width * height, offset + 20).reshape(height, width)
            mask = active & (slots == slot)
            east, up, south = points[mask].T
            if slot % 2:
                normal_x, _, normal_z = normals[mask].T
                east = np.where(abs(normal_z) < abs(normal_x), -south, east)
                east = np.where(normal_z + normal_x > 0, -east, east)
                south = -up
            cols = np.floor((east.astype(float) * freq % 1) * width).astype(int) % width
            rows = np.floor((south.astype(float) * freq % 1) * height).astype(int) % height
            displacement = (samples[rows, cols] / 255 - bias) * scale
            result[mask] += normals[mask] * displacement[:, None]
        return result

    def export(self, origin, size, collision=False, render=True):
        if self.record['kind'] != 'solid':
            raise ValueError('Fog samples are not solid surfaces. Use World.read to access them.')
        target = LOCAL / 'region.bin'
        temp = target.with_suffix(f'.{os.getpid()}.tmp')
        used = set()
        stats = dict(world=self.name, level=self.level, origin=origin, size=size, spacing=self.spacing,
                     collision=collision, vertices=0, triangles=0, chunks=0)
        try:
            with temp.open('wb') as output:
                for depth in range(0, size[2], self.grid['shape'][1]):
                    for col in range(0, size[0], self.grid['shape'][0]):
                        for row in range(0, size[1], 64):
                            start = np.array(origin) + [col, row, depth]
                            extent = np.minimum(np.array(size) - [col, row, depth],
                                                [self.grid['shape'][0], 64, self.grid['shape'][1]])
                            samples = self.read(start, extent)
                            points, normals, triangles, layers = evaluate(samples)
                            if not len(triangles):
                                continue
                            used.update(map(int, np.unique(layers[:, :3])))
                            points = (points.astype(float) + start) * self.spacing + self.record['origin']
                            if collision:
                                points = self.displace(points, normals, layers)
                            output.write(pack('<II', len(points), triangles.size))
                            output.write(points.astype('<f4').tobytes())
                            output.write(normals.tobytes())
                            output.write(layers.tobytes())
                            output.write(triangles.tobytes())
                            stats['chunks'] += 1
                            stats['vertices'] += len(points)
                            stats['triangles'] += len(triangles)
            if not stats['chunks']:
                raise ValueError('No solid interface in this volume; previous selection not replaced')
            stats['materials'] = sorted(used - {0})
            stats['bytes'] = temp.stat().st_size
            stats['source'] = json.loads(INDEX.read_text('utf-8'))['source']
            if render:
                from render_region import generate
                generate(stats, LOCAL/'render-v4',publish=True)
            temp.replace(target)
            (LOCAL / 'region.json').write_text(json.dumps(stats), encoding='utf-8')
        finally:
            temp.unlink(missing_ok=True)
        return stats


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--world', help='GUID:solid (default: largest solid world)')
    parser.add_argument('--level', type=int, default=6)
    parser.add_argument('--collision', action='store_true', help='Apply CPU collision displacement, not GPU rendering')
    selection = parser.add_mutually_exclusive_group(required=True)
    selection.add_argument('--box', type=int, nargs=6, metavar=('X', 'Y', 'Z', 'WIDTH', 'HEIGHT', 'DEPTH'))
    selection.add_argument('--tile', type=int, nargs=2, metavar=('COL', 'ROW'))
    args = parser.parse_args()
    world = World(args.world, args.level)
    if args.box:
        origin, size = args.box[:3], args.box[3:]
    else:
        width, depth = world.grid['shape']
        origin = [args.tile[0] * width, 0, args.tile[1] * depth]
        size = [min(width, world.extent[0] - origin[0]), world.extent[1], min(depth, world.extent[2] - origin[2])]
    if min(size) <= 0 or min(origin) < 0 or any(start + length > limit for start, length, limit in zip(origin, size, world.extent)):
        parser.error(f'Selection outside level {world.level} dimensions {world.extent}')
    print(world.export(origin, size, args.collision))
