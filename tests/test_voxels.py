import json
import os
from pathlib import Path
from struct import pack, unpack_from
import sys
import unittest

import numpy as np

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'tools'))

from density import HALO, density_surface, evaluate
from voxels import block_surface, encode_model


def surface_volume(positions, triangles):
    first, second, third = positions[triangles].astype(float).transpose(1, 0, 2)
    return np.sum(first * np.cross(third - first, second - first)) / 6


class VoxelTests(unittest.TestCase):
    def check_density(self, samples):
        positions, normals, triangles = density_surface(samples)
        self.assertTrue(np.isfinite(normals).all())
        self.assertGreater(surface_volume(positions, triangles), 0)
        points = np.unique(positions, axis=0, return_inverse=True)[1].reshape(-1)[triangles]
        edges = np.concatenate([points[:, pair] for pair in ((0, 1), (1, 2), (2, 0))])
        counts = np.unique(np.sort(edges, axis=1), axis=0, return_counts=True)[1]
        self.assertTrue((counts == 2).all())
        return positions

    def test_uniform_field_all_256_densities(self):
        samples = np.repeat(np.arange(256, dtype='<u2'), 3)[:, None, None] * 256 + 1
        padded = np.pad(samples, HALO, mode='edge')
        field = evaluate(padded, 'field')[1::3, 0, 0]
        self.assertEqual((field[0], field[-1]), (1.5, -1.5))
        np.testing.assert_allclose(field, -field[::-1], atol=2e-6)
        self.assertEqual(len(np.unique(field)), 256)

    def test_stencil_and_positive_y_special(self):
        samples = np.full((7, 7, 7), 0xff01, dtype='<u2')
        samples[3, 3, 3] = 0x1080
        samples[3, 4, 3] = 0x8001
        self.assertGreater(evaluate(samples, 'field').item(), 0)
        samples[3, 4, 3] = 0x8101
        result = evaluate(samples, 'field').item()
        samples[3, 3, 3] = 0xf080
        self.assertEqual(evaluate(samples, 'field').item(), result)
        samples[3, 4, 3] = 0x8001
        self.assertNotEqual(evaluate(samples, 'field').item(), result)
        samples[3, 3, 3] = 0xff00
        mean_term = 3 * (.5 - (25 + 128 / 255) / 27)
        self.assertAlmostEqual(evaluate(samples, 'field').item(), .75 * (.75 - .5 * mean_term), places=6)

    def test_air_gap_and_slope(self):
        shell = np.full((11, 11, 11), 255, dtype='u1')
        shell[3:8, 3:8, 3:8] = 0
        points = self.check_density(shell)
        center = points[(points[:, 0] == 5) & (points[:, 2] == 5)]
        np.testing.assert_allclose(np.sort(center[:, 1]), [0, 3, 8, 11], atol=1e-6)
        ramp = np.where(np.indices((8, 8, 8))[1] <= np.indices((8, 8, 8))[2], 255, 0).astype('u1')
        original = self.check_density(ramp)
        ramp[:, 4, 5] = 254
        self.assertFalse(np.array_equal(original, self.check_density(ramp)))

    def test_palette_boundaries_and_hole(self):
        samples = np.full((3, 1, 3), 18, dtype='u1')
        samples[1, 0, 1] = 0
        samples[2, 0, 0] = 1
        positions, _, indices, codes = block_surface(samples)
        self.assertEqual(surface_volume(positions, indices), 8)
        self.assertEqual(set(codes), {1, 18})
        vertices = positions[indices]
        first, second, third = vertices.transpose(1, 0, 2)
        self.assertEqual(np.linalg.norm(np.cross(second - first, third - first), axis=1).sum() / 2, 32)

    def test_truncated_and_inconsistent_payloads(self):
        fields = dict(size=0, data=12, isTerrain=20)
        for length in (1, 2):
            data = pack('<5IB3xB', 2, 1, 1, 12, length, 1, 255)
            with self.assertRaises(ValueError):
                encode_model(data, fields, {})

    @unittest.skipUnless(os.getenv('ENSHROUDED_DIR'), 'Set ENSHROUDED_DIR to check the local archive')
    def test_entire_archive_against_cache(self):
        from prepare import Archive
        archive = Archive()
        manifest = json.loads((ROOT / '.local/library.json').read_text(encoding='utf-8'))
        source = dict(archive.fetch('VoxelModelResource'))
        self.assertEqual(source.keys(), manifest['models'].keys())
        with (ROOT / '.local/assets.bin').open('rb') as cached:
            for guid, data in source.items():
                with self.subTest(guid=guid):
                    model = manifest['models'][guid]
                    width, height, depth, relative, count = unpack_from('<5I', data)
                    self.assertEqual([width, height, depth], model['size'])
                    self.assertEqual(count, width * height * depth)
                    self.assertEqual(data[20], model['density'])
                    raw = data[12 + relative:12 + relative + count]
                    cached.seek(model['offset'])
                    self.assertEqual(raw, cached.read(count))
                    if model['density']:
                        self.check_density(np.frombuffer(raw, 'u1').reshape(model['size'], order='F'))


if __name__ == '__main__':
    unittest.main()
