"""Index native KFC4 solid/fog worlds without expanding their uniform brick runs."""

from hashlib import sha256
import json
import os
from pathlib import Path
from struct import pack, unpack_from
import subprocess

from render_assets import span

LOCAL = Path(__file__).resolve().parents[1] / '.local'
WORKER = LOCAL / 'bin' / ('voxel.exe' if os.name == 'nt' else 'voxel')
INDEX = LOCAL / 'worlds.json'
CACHE = LOCAL / 'worlds.bin'


def descriptors(archive):
    _, _, fields = archive.pe.info('VoxelWorldResource')
    _, stride, layout = archive.pe.info('VoxelWorldLevel')
    levels, extra = divmod(fields['voxelHashes'] - fields['voxelLevels'], stride)
    if not levels or extra:
        raise ValueError('Unexpected voxel level layout')
    for guid, raw in archive.fetch('VoxelWorldResource'):
        kind = raw[fields['type']]
        if kind not in (0, 1):
            raise ValueError(f'Unknown world type {kind}')
        info = dict(guid=guid, kind=('solid', 'fog')[kind], levels=[],
                    size=unpack_from('<3I', raw, fields['size']), origin=unpack_from('<3i', raw, fields['origin']),
                    default=raw[fields['defaultTerrainMaterial']])
        begin = fields['materialGuids']
        info['materials'] = [raw[pos:pos+16].hex() for pos in range(begin, fields['defaultTerrainMaterial'], 16)]
        for field in ('cpuDisplacement', 'voxelHashes'):
            offset = fields[field]
            key = raw[offset:offset+16]
            if any(key):
                info[field] = key.hex()
        for level in range(levels):
            base = fields['voxelLevels'] + level * stride
            shape = unpack_from('<2I', raw, base + layout['tileSize'])
            cols, rows = unpack_from('<2I', raw, base + layout['tileCount'])
            start, count = span(raw, base + layout['tiles'], 32)
            if count != cols * rows or not count or not all(shape):
                raise ValueError(f'Invalid tile grid {guid}:{kind}:{level}')
            pages = [raw[pos:pos+16].hex() for pos in range(start, start + 32 * count, 32)]
            info['levels'].append(dict(shape=shape, cols=cols, rows=rows, pages=pages))
        yield info, raw


def verify(path):
    report = subprocess.check_output([WORKER, 'validate', path], text=True)
    return dict(zip(('pages', 'columns', 'uniform', 'compressed'), map(int, report.split()), strict=True))


def build_worlds(archive, force=False):
    records = list(descriptors(archive))
    if not records:
        raise ValueError('Missing VoxelWorldResource')
    source = sha256(archive.index).hexdigest()
    if not force and INDEX.exists() and CACHE.exists():
        previous = json.loads(INDEX.read_text('utf-8'))
        if (previous.get('schema') == 1 and previous['source'] == source
                and previous['bytes'] == CACHE.stat().st_size):
            return previous
    pages = {key for info, _ in records for level in info['levels'] for key in level['pages']}
    extra = {info[key] for info, _ in records for key in ('cpuDisplacement', 'voxelHashes') if key in info}
    def physical(key):
        offset, _, number = archive.contents[bytes.fromhex(key)]
        return number, offset
    index = dict(schema=1, source=source, records={}, contents={})
    temp = CACHE.with_suffix(f'.{os.getpid()}.tmp')
    manifest = INDEX.with_suffix(f'.{os.getpid()}.index.tmp')
    try:
        with temp.open('wb') as output:
            def save(payload):
                offset = output.tell()
                output.write(payload)
                return [offset, len(payload), sha256(payload).hexdigest()]
            output.write(pack('<I', len(pages)))
            for key in sorted(pages, key=physical):
                data = archive.read_content(bytes.fromhex(key))
                output.write(pack('<I', len(data)))
                index['contents'][key] = save(data)
            for key in sorted(extra - pages):
                index['contents'][key] = save(archive.read_content(bytes.fromhex(key)))
            for info, raw in records:
                name = info['guid'] + ':' + info['kind']
                if name in index['records']:
                    raise ValueError('Duplicate world ' + name)
                info['descriptor'] = save(raw)
                index['records'][name] = info
            index['bytes'] = output.tell()
        print(f'校验 {len(records)} 个世界记录、{len(pages)} 个独立瓦片，{index["bytes"]:,} 字节', flush=True)
        index['validation'] = verify(temp)
        if index['validation']['pages'] != len(pages):
            raise ValueError('World validation incomplete')
        manifest.write_text(json.dumps(index, separators=(',', ':')), encoding='utf-8')
        temp.replace(CACHE)
        manifest.replace(INDEX)
        return index
    finally:
        temp.unlink(missing_ok=True)
        manifest.unlink(missing_ok=True)


if __name__ == '__main__':
    from prepare import Archive
    LOCAL.mkdir(exist_ok=True)
    (LOCAL / '.gdignore').touch()
    archive = Archive()
    archive.resources.sort(key=lambda item: item[1][0])
    print(build_worlds(archive, force=True)['validation'])
