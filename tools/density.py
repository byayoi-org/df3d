"""Shared 3D field and surface interface. Arrays are indexed [x, y, z]."""

from struct import pack, unpack_from
import subprocess

import numpy as np

from worlds import WORKER

HALO = 3


def evaluate(padded, operation='mesh', regions=None):
    extent = tuple(side - 2 * HALO for side in padded.shape)
    if len(extent) != 3 or min(extent) <= 0 or padded.dtype != np.dtype('<u2'):
        raise ValueError('Expected padded native uint16 samples')
    request = pack('<3i', *extent) + padded.tobytes(order='F')
    if regions is not None:
        if operation not in ('terrain', 'terrain-wide') or regions.shape != padded.shape:
            raise ValueError('Region words must match the padded terrain grid')
        operation = operation.replace('terrain', 'terrain-area')
        request += regions.astype('<u2', copy=False).tobytes(order='F')
    result = subprocess.check_output([WORKER, operation], input=request)
    if operation == 'field':
        return np.frombuffer(result, '<f4').reshape(extent, order='F')
    count, length = unpack_from('<II', result)
    if len(result) != 8 + 32 * count + 4 * length or length % 3:
        raise ValueError('Incomplete mesh response')
    positions = np.frombuffer(result, '<f4', 3 * count, 8).reshape(-1, 3)
    normals = np.frombuffer(result, '<f4', 3 * count, 8 + count * 12).reshape(-1, 3)
    layers = np.frombuffer(result, 'u1', 8 * count, 8 + count * 24).reshape(-1, 8)
    triangles = np.frombuffer(result, '<u4', length, 8 + count * 32).reshape(-1, 3)
    if length and triangles.max() >= count:
        raise ValueError('Mesh index outside vertex buffer')
    return positions, normals, triangles, layers


def density_surface(grid):
    samples = (grid.astype('<u2') << 8) | (grid != 0)
    return evaluate(np.pad(samples, HALO))[:3]
