from collections import defaultdict
from hashlib import sha256
import json
import os
from pathlib import Path
from struct import pack, unpack_from
import subprocess
import sys
import unittest

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'tools'))

from density import HALO, evaluate
from region import World
from worlds import CACHE, INDEX, LOCAL, WORKER, descriptors


def bits(digits):
    return np.packbits([int(bit) for bit in digits], bitorder='little').tobytes()


def decode(column):
    tile = b'\x01\x01\0\0\0' + column
    request = pack('<3iI3iI', 8, 24, 8, 1, 0, 0, 0, len(tile)) + tile
    raw = subprocess.check_output([WORKER, 'region'], input=request, stderr=subprocess.PIPE)
    return np.frombuffer(raw, '<u2').reshape((14, 30, 14), order='F')[3:-3, 3:-3, 3:-3]


class CodecTests(unittest.TestCase):
    def test_mixed_column_and_history(self):
        run_512 = '10' * 9 + '0'
        brick = bits('1' + run_512 + '0' + run_512) + b'\x07'
        control = bits('0011' + '01' + f'{len(brick):010b}'[::-1] + '000')
        decoded = decode(pack('<HH', 3, len(control)) + control + b'\x12\x32' + brick)
        self.assertTrue((decoded[:, :8] == 0x3212).all())
        self.assertTrue((decoded[:, 8:16] == 0xff07).all())
        self.assertTrue((decoded[:, 16:] == 0x3212).all())

    def test_reject_corrupt_runs(self):
        for column in (b'\x01', pack('<HHB', 1, 1, 1), pack('<HHB', 1, 1, 2), pack('<HHBB', 1, 1, 0, 3)):
            with self.assertRaises(subprocess.CalledProcessError):
                decode(column)

    def test_material_order_and_plane(self):
        samples = np.zeros((10, 10, 10), '<u2')
        samples[:, :5] = 0xff01
        samples[5:, :5] = 0xff02
        points, normals, triangles, layers = evaluate(samples)
        self.assertEqual(len(triangles), 32)
        np.testing.assert_allclose(points[:, 1], 2)
        np.testing.assert_allclose(normals, np.tile([0, 1, 0], (len(points), 1)), atol=1e-6)
        self.assertTrue((layers[points[:, 0] == 2, :4] == [1, 2, 0, 128]).all())


@unittest.skipUnless(INDEX.exists(), 'Run tools/prepare.py to import the worlds')
class WorldTests(unittest.TestCase):
    def test_scene_boundary_and_ramp_rotation(self):
        info = json.loads((LOCAL / 'library.json').read_text('utf-8'))
        request = bytearray()
        with (LOCAL / 'assets.bin').open('rb') as file:
            for name in ('soil', 'rock', 'ramp'):
                brush = info['models'][info['brushes'][name]]
                file.seek(brush['offset'])
                request.extend(file.read(int(np.prod(brush['size']))))
        field = np.zeros((18, 34, 4), 'u1')
        field[:, :17] = [1, 2, 1, 0]
        field[:, 17:] = [1, 1, 1, 0]
        field[3:6, 16:18] = [2, 0, 9, 0]
        for turn in range(4):
            field[10, 3 + 3 * turn] = [3 + turn, 2, 1, 0]
        for start in (0, 16):
            request.extend(field[:, start:start+18].tobytes())
        reply = subprocess.check_output([WORKER, 'scene'], input=request)
        cursor = 0
        shared = []
        for start in (0, 16):
            count, length = unpack_from('<II', reply, cursor)
            cursor += 8
            points = np.frombuffer(reply, '<f4', 3 * count, cursor).reshape(-1, 3)
            normals = np.frombuffer(reply, '<f4', 3 * count, cursor + 12 * count).reshape(-1, 3)
            attributes = np.frombuffer(reply, '<f4', 4 * count, cursor + 24 * count).reshape(-1, 4)
            indices = np.frombuffer(reply, '<u4', length, cursor + 40 * count)
            cursor += 40 * count + 4 * length
            self.assertLess(indices.max(), count)
            self.assertTrue((attributes[:, 3] == 128).any())
            seam = points[:, 0] == 16 - start
            data = np.column_stack([points[seam, 1:], normals[seam], attributes[seam]])
            self.assertGreater(len(data), 128)
            shared.append(data[np.lexsort(data.T)])
            if start == 0:
                for turn, direction in enumerate(((0, 1), (1, 0), (0, -1), (-1, 0))):
                    delta = points[:, [0, 2]] - [2.5 + 3 * turn, 9.5]
                    mask = (abs(delta).max(axis=1) < .4) & (points[:, 1] > 0)
                    self.assertGreater(np.corrcoef(delta[mask] @ direction, points[mask, 1])[0, 1], .95)
        self.assertEqual(cursor, len(reply))
        np.testing.assert_array_equal(*shared)

    def test_original_material_tables_and_cpu_projection(self):
        info = json.loads((LOCAL / 'library.json').read_text('utf-8'))
        table = info['world_materials']
        with (LOCAL / 'assets.bin').open('rb') as file:
            for group in table['resources'].values():
                for item in group.values():
                    file.seek(item['offset'])
                    self.assertEqual(sha256(file.read(item['size'])).hexdigest(), item['sha256'])
                    self.assertTrue(set(item.get('textures', {}).values()) <= info['textures'].keys())
        world = World()
        raw = world.content(world.record['cpuDisplacement'])
        points = np.zeros((3, 3), 'f8')
        normals = np.array([[0, 1, 0], [1, 0, 0], [0, -1, 0]], 'f4')
        result = world.displace(points, normals, np.ones((3, 8), 'u1'))
        for side in (0, 1):
            offset, = unpack_from('<I', raw, (2 + side) * 4)
            _, scale, bias = unpack_from('<3f', raw, offset)
            np.testing.assert_allclose(result[side], normals[side] * ((raw[offset + 20] / 255 - bias) * scale))
        np.testing.assert_array_equal(result[2], points[2])

    def test_full_native_page_seam(self):
        world = World()
        origin = (10224, 1560, 10224)
        full = world.read(origin, (32, 160, 32))
        vertices, normals, triangles, layers = evaluate(full)
        self.assertGreater(len(triangles), 0)
        expected = np.column_stack([vertices, normals, layers])[triangles]
        parts = []
        for east in (0, 16):
            for up in (0, 80):
                for south in (0, 16):
                    shift = np.array([east, up, south])
                    part = world.read(origin + shift, (16, 80, 16))
                    np.testing.assert_array_equal(part, full[east:east+22, up:up+86, south:south+22])
                    points, directions, faces, attributes = evaluate(part)
                    parts.append(np.column_stack([points + shift, directions, attributes])[faces])
        actual = np.concatenate(parts)
        self.assertEqual(expected.shape, actual.shape)
        remaining = defaultdict(list)
        for face in actual:
            remaining[face[:, 3:].astype('<f4').tobytes()].append(face[:, :3])
        for face in expected:
            candidates = remaining[face[:, 3:].astype('<f4').tobytes()]
            self.assertTrue(candidates, 'Mismatched normal, material, or triangle winding')
            errors = np.max(np.abs(candidates - face[:, :3]), axis=(1, 2))
            closest = int(errors.argmin())
            self.assertLessEqual(errors[closest], np.spacing(np.float32(full.shape[1])))
            candidates.pop(closest)

    def test_separate_fog_and_solid_all_levels(self):
        solid = World()
        for level in range(len(solid.record['levels'])):
            for kind in ('solid', 'fog'):
                world = World(solid.record['guid'] + ':' + kind, level)
                section = world.read((0, 0, 0), (8, 8, 8))
                self.assertEqual(section.shape, (8 + 2 * HALO,) * 3)
                self.assertEqual(section.dtype, np.dtype('<u2'))

    @unittest.skipUnless(os.getenv('ENSHROUDED_DIR'), 'Set ENSHROUDED_DIR to verify all DAT payloads')
    def test_every_world_against_source(self):
        from prepare import Archive
        archive = Archive()
        archive.resources.sort(key=lambda item: item[1][0])
        index = json.loads(INDEX.read_text('utf-8'))
        self.assertEqual(index['source'], sha256(archive.index).hexdigest())
        refs, records = set(), set()
        with CACHE.open('rb') as file:
            for info, raw in descriptors(archive):
                key = info['guid'] + ':' + info['kind']
                records.add(key)
                record = index['records'][key]
                offset, length, digest = record['descriptor']
                file.seek(offset)
                self.assertEqual(raw, file.read(length))
                self.assertEqual(digest, sha256(raw).hexdigest())
                self.assertEqual(record['levels'], json.loads(json.dumps(info['levels'])))
                for level in info['levels']:
                    refs.update(level['pages'])
                refs.update(info[field] for field in ('cpuDisplacement', 'voxelHashes') if field in info)
            self.assertEqual(records, set(index['records']))
            self.assertEqual(refs, set(index['contents']))
            for key, (offset, length, digest) in index['contents'].items():
                file.seek(offset)
                payload = file.read(length)
                self.assertEqual(sha256(payload).hexdigest(), digest, key)
                self.assertTrue(payload == archive.read_content(bytes.fromhex(key)), key)


if __name__ == '__main__':
    unittest.main()
