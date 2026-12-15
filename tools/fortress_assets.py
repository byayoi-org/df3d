"""Build the live fortress from the local voxel library, DF tiles and furniture finishes."""
import json
import os
from math import prod
from struct import unpack_from
from pathlib import Path
from xml.etree import ElementTree

ROOT = Path(__file__).resolve().parents[1]
OUT = ROOT / '.local'
XML = Path(os.environ.get('DFCN_DIR', ROOT.parent / 'dfcn')) / 'data/upstream/df-structures/df.d_basics.xml'
SIZE = 1024
LIBRARY = OUT / 'library.json'
ASSETS = OUT / 'assets.bin'
BASES = 23
DENSITIES = ('soil', 'rock', 'ramp', 'stone')
STRUCTURES = ('post', 'wall', 'floor', 'block', 'beam', 'steps', 'stone', 'window')
# Local grain, end grain, dressed stone, weave, hide and brushed metal.
# Each tile spans 1.6 metres before the instance fitting transform.
JOINERY = [
    ('bcbcbc', .61, .0038), ('bcbcbc', .61, .0038), ('bcbcbc', .76, .005),
    ('bcbcbc', .88, .0028), ('bcbcbc', .52, .003), ('bcbcbc', .32, .0014),
]


def native_layers(info, source, stream):
    """Keep the two native resolutions and BC blocks, including sub-block mip tails."""
    import numpy as np
    from PIL import Image

    def channel(ref, fmt):
        meta = info['textures'][ref]
        side = meta['width']
        if meta['format'] != fmt or side != meta['height'] or meta['levels'] != side.bit_length():
            raise ValueError(f"Incomplete native texture {meta['name']}")
        source.seek(meta['offset'])
        raw = source.read(meta['size'])
        if len(raw) != meta['size']:
            raise ValueError(f"Truncated texture {meta['name']}")
        return raw

    def scalar(ref):
        return Image.frombytes('L', (1, 1), channel(ref, 139)[-8:], 'bcn', 4).getpixel((0, 0))/255

    def masks(indices, key, fmt, side):
        # One BC4 or BC1 block occupies eight bytes, including the two
        # sub-block mips. The grass masks have different source resolutions.
        size = ((side*side*4-16)//3+32)//2
        offset = stream.tell()
        for index in indices:
            texture = channel(info['materials'][index]['channels'][key], fmt)
            if len(texture) < size:
                raise ValueError(f'Incomplete {key} mip chain')
            stream.write(texture[-size:])
        return dict(offset=offset, size=size, side=side, count=len(indices), format=fmt)

    rows = []
    displacements = {}
    for i, entry in enumerate(info['materials']):
        c = entry['channels']
        side = info['textures'][c['albedo']]['width']
        if side not in (1024, 2048) or any(info['textures'][c[key]]['width'] != side
                                          for key in ('normal', 'roughness', 'ao')):
            raise ValueError(f"Invalid material dimensions for {entry['name']}")
        offset = stream.tell()
        pigment = channel(c['albedo'], 146)
        stream.write(pigment)
        stream.write(channel(c['normal'], 141))
        # BC5 is two BC4 blocks. Pair roughness with its matching AO block
        # without decoding, quantizing or regenerating any mip level.
        finish = np.column_stack([np.frombuffer(channel(c[key], 139), '<u8')
                                  for key in ('roughness', 'ao')])
        stream.write(finish.astype('<u8', copy=False).tobytes())
        # Average a small mip in linear light for the CPU irradiance field.
        small = Image.frombytes('RGBA', (16, 16), pigment[-368:], 'bcn', 7)
        color = np.asarray(small, dtype='f')[:, :, :3]/255
        linear = np.where(color <= .04045, color/12.92, ((color+.055)/1.055)**2.4)
        metal = scalar(c['metallic']) if 'metallic' in c else 0.
        spec = scalar(c['reflectance']) if 'reflectance' in c else .5
        # Native CPU height samples share their UV period with the surface.
        # One DF tile spans four source metres (eight half-metre samples).
        relief = []
        for start, _ in entry['displacement']:
            if not start:
                relief.append([0, 0, 0, 0])
                continue
            if start not in displacements:
                source.seek(info['world_materials']['displacement'][0] + start)
                frequency, amplitude, bias, w, h = unpack_from('<3fII', source.read(20))
                if w != h or not 0 < w <= 64:
                    raise ValueError('Invalid displacement field')
                # One wrapped texel on each side allows hardware bilinear
                # filtering even for the 30x30 soil field.
                grid = np.frombuffer(source.read(w*h), 'u1').reshape(h, w)
                patch = np.zeros((66, 66), dtype='u1')
                patch[:h+2, :w+2] = np.pad(grid, 1, mode='wrap')
                displacements[start] = (patch, [len(displacements), w, amplitude*.25, bias], 4*frequency)
            relief.append(displacements[start][1])
        frequency = next((displacements[p][2] for p, _ in entry['displacement'] if p),
                         .92 if i == 15 else (.49 if i >= 11 else .30))
        rows.append(dict(name=entry['name'], offset=offset, side=side, color=linear.mean((0, 1)).tolist(),
                         metal=metal, spec=spec, frequency=frequency, relief=relief))
    fields = dict(offset=stream.tell(), count=len(displacements))
    for patch, _, _ in displacements.values():
        stream.write(patch.tobytes())
    fields['maps'] = dict(grass_height=masks((2, 4), 'height', 139, 512),
                          metal_mask=masks((17, 18), 'metallic', 139, 1024),
                          ice_glow=masks((6,), 'emissive', 132, 2048),
                          mineral_glow=masks((19,), 'emissive', 132, 1024))
    return rows, fields


def voxel_brushes(info, source, stream):
    models = {}
    for key in dict.fromkeys(DENSITIES + STRUCTURES):
        model = info['models'][info['brushes'][key]]
        size = model['size']
        density = model['density']
        if min(size) < 1 or density != (key in DENSITIES):
            raise ValueError(f'Invalid voxel brush {key}')
        vertices, indices = (model['vertices'], model['indices']) if key in STRUCTURES else (0, 0)
        count = prod(size) + 32*vertices + 4*indices
        source.seek(model['offset'])
        payload = source.read(count)
        if len(payload) != count:
            raise ValueError(f'Truncated voxel brush {key}')
        models[key] = dict(offset=stream.tell(), size=size, density=density, vertices=vertices, indices=indices)
        stream.write(payload)
    return models


def blocks(image):
    import numpy as np
    height, width, channels = image.shape
    padded = np.pad(image, ((0, -height % 4), (0, -width % 4), (0, 0)), mode='edge')
    return padded.reshape((max(1, height//4), 4, -1, 4, channels)).transpose(0, 2, 1, 3, 4).reshape(-1, 16, channels)


def bc5(pixels):
    # Two independent BC4 ranges. The eight-entry table runs from high
    # to low, with the two endpoint codes preceding the interpolants.
    import numpy as np
    samples = pixels.astype('i')
    lo, hi = samples.min(1), samples.max(1)
    step = np.maximum(1, hi-lo)[:, None, :]
    t = ((hi[:, None, :]-samples)*7+step//2)//step
    code = np.where(t == 0, 0, np.where(t == 7, 1, t+1)).astype('<u8')
    bits = (code << (16+3*np.arange(16, dtype='<u8'))[:, None]).sum(axis=1)
    return (bits | (hi+(lo << 8)).astype('<u8')).astype('<u8').tobytes()


def bc7(pixels):
    # Single-subset RGBA mode. Use the principal variation in each
    # 4x4 block, including the height channel, to choose both endpoints.
    import numpy as np
    x = pixels.astype('f')
    mean = x.mean(1, keepdims=True)
    residual = x-mean
    axis = residual[np.arange(len(x)), np.argmax((residual**2).sum(2), axis=1)]
    projection = (residual*axis[:, None, :]).sum(2)
    a = pixels[np.arange(len(x)), projection.argmin(1)].astype('i')
    b = pixels[np.arange(len(x)), projection.argmax(1)].astype('i')
    for v in (a, b):
        p = ((v & 1).sum(1) >= 2).astype('i')[:, None]
        v[:] = (v & 254)+p
    diff = (b-a).astype('f')
    value = ((x-a[:, None, :])*diff[:, None, :]).sum(2)/np.maximum(1., (diff**2).sum(1)[:, None])
    ids = np.clip(np.rint(value*15), 0, 15).astype('<u8')
    flip = ids[:, 0] > 7
    a[flip], b[flip] = b[flip], a[flip]
    ids[flip] = 15-ids[flip]
    endpoints = np.stack((a, b), axis=2).reshape(-1, 8).astype('<u8')
    lower = (((endpoints >> 1) << (7+np.arange(8, dtype='<u8')*7)).sum(1)
             | (endpoints[:, 0] << 63) | 64)
    upper = (ids << (4*np.arange(16, dtype='<u8'))).sum(1)
    # Anchor texel zero uses only three bits. Its fourth bit is absent,
    # leaving the high word's bit zero for the second endpoint p-bit.
    upper = (upper & np.uint64(0xfffffffffffffff0)) | (ids[:, 0] << 1) | (endpoints[:, 1] & 1)
    return np.stack((lower, upper), axis=1).astype('<u8').tobytes()


def furniture(index, recipe, stream):
    import numpy as np
    tint, rough, relief = recipe
    metres = 1.6
    rng = np.random.default_rng(8407 + index)
    x = np.arange(SIZE, dtype='f')[None, :] / SIZE
    y = x.T

    def noise(w, h=None):
        h = h or w
        grid = rng.uniform(-1, 1, (h, w)).astype('f')
        def interp(field, uv, size, axis):
            t = uv * size
            i = t.astype('i')
            f = t - i.astype('f')
            return np.take(field, i.ravel(), axis) + np.take(
                np.roll(field, -1, axis) - field, i.ravel(), axis) * (f*f*(3-2*f))
        return interp(interp(grid, x, w, 1), y, h, 0)

    coarse, mid, grit = noise(6), noise(27), noise(219)
    grains = noise(719)
    oxide = 0.
    # Keep pigment, cuts, pore occlusion and polish independent.
    tau = 2*np.pi
    if index in (23, 24):
        fibres = noise(16, 640)
        radial = np.hypot(np.sin(np.pi*x), np.sin(np.pi*y))
        # The sawn face cuts through curved growth layers. Keep longer
        # figure visible after the individual pores have been filtered.
        figure = noise(3, 11)
        growth = (y*43 if index == 23 else radial*32) + 1.32*figure + .37*coarse + .12*mid
        latewood = (.5+.5*np.cos(tau*growth))**4
        pores = np.maximum(0, fibres if index == 23 else grit)**3
        pigment = 1.04-.21*latewood+.085*figure+.065*coarse+.051*fibres-.13*pores
        h = .53-.17*latewood-.3*pores+.04*grains
        variation = .08*noise(9, 180)+.12*pores
        cavity = .4*pores+.055*latewood
    elif index == 25:
        bands = noise(5, 42)
        chisel = np.maximum(0, np.cos(tau*(113*y+7*x+.16*mid)))**8
        chisel *= np.clip(.5+noise(16, 6), 0, 1)
        pits = np.maximum(0, grit-.32)**2
        pigment = 1.+.09*bands+.1*grit+.06*grains-.1*chisel
        h = .54+.11*bands+.07*grit-.32*chisel-.37*pits
        variation = .07*noise(64)+.09*chisel
        cavity = .22*chisel+.49*pits
    elif index == 26:
        warp = np.cos(tau*(128*x+.047*mid))
        weft = np.cos(tau*(128*y+.042*coarse))
        over = .5+.5*np.sin(tau*64*x)*np.sin(tau*64*y)
        thread = warp*over+weft*(1-over)
        nap = noise(487, 827)
        pigment = 1.+.087*thread+.066*nap+.052*noise(11, 150)
        h = .5+.24*thread+.084*nap
        variation = .058*nap+.036*coarse
        cavity = .17*np.maximum(0, -warp)*np.maximum(0, -weft)
    elif index == 27:
        pores = np.maximum(0, noise(384))**4
        crease = np.exp(-20*abs(noise(19)+.11*grit))
        pigment = 1.+.073*coarse+.047*mid-.15*pores-.1*crease
        h = .53+.13*mid-.31*pores-.21*crease+.035*grains
        variation = .083*noise(33)+.11*crease
        cavity = .32*pores+.16*crease
    elif index == 28:
        strokes = noise(15, 720)
        brush = noise(41, 173)
        hammer = noise(22, 17)
        score = np.maximum(0, np.cos(tau*(13*x+74*y+.12*coarse)))**16
        scratch = score*np.clip((noise(9, 51)-.44)*2.1, 0, 1)
        pits = np.maximum(0, grit+.29*grains-.52)**2
        oxide = np.clip((coarse+.53*mid+.16*grit-.63)*3, 0, 1)
        pigment = 1.+.049*strokes+.05*brush+.055*hammer-.19*oxide-.17*scratch-.28*pits
        h = .5+.046*strokes+.064*brush+.14*hammer-.29*scratch+.055*oxide*grit-.42*pits
        variation = .046*strokes+.055*brush+.058*hammer+.35*oxide+.09*scratch+.26*pits
        cavity = .24*scratch+.07*oxide+.46*pits

    base = np.array(list(bytes.fromhex(tint)), dtype='f')/255
    rgb = np.clip(pigment[..., None]*base, 0, 1)
    rgb = np.where(rgb <= .04045, rgb/12.92, ((rgb+.055)/1.055)**2.4)
    rgb *= .5 / rgb.mean(axis=(0, 1), dtype='d')
    if index == 28:
        rgb *= 1 + oxide[..., None]*np.array([.15, -.04, -.17], dtype='f')
    h = np.clip(h, 0, 1)
    slope = np.stack([np.roll(h, 1, i)-np.roll(h, -1, i) for i in (1, 0)], -1)*relief*SIZE/(2*metres)
    normal = np.concatenate((slope, np.ones_like(h)[..., None]), -1)
    normal /= np.linalg.norm(normal, axis=2, keepdims=True)
    occ = np.clip(.99 - cavity, .4, 1)
    rough2 = np.clip(rough + variation, .08, .99)**2

    def half(a):
        return (a[::2, ::2]+a[1::2, ::2]+a[::2, 1::2]+a[1::2, 1::2])*.25
    def pack(a):
        return np.clip(a*255+.5, 0, 255).astype('u1')

    chains = [[], [], []]
    while True:
        side = len(h)
        srgb = np.where(rgb <= .0031308, rgb*12.92, 1.055*rgb**(1/2.4)-.055)
        magnitude = np.linalg.norm(normal, axis=2)
        filtered = np.sqrt(rough2 + np.maximum(0, 1-magnitude))
        maps = [pack(np.dstack((srgb, h))),
                pack(normal[:, :, :2]*.5/magnitude[..., None]+.5), pack(np.dstack((filtered, occ)))]
        for dst, encode, data in zip(chains, (bc7, bc5, bc5), maps):
            dst.append(encode(blocks(data)))
        if side == 1:
            break
        rgb, h, normal, rough2, occ = map(half, (rgb, h, normal, rough2, occ))
    offset = stream.tell()
    for channel in chains:
        stream.write(b''.join(channel))
    return dict(offset=offset, side=SIZE, color=rgb[0, 0].tolist(), metal=0., spec=.5, frequency=2.)


def current(manifest, binary):
    try:
        generated = min(manifest.stat().st_mtime_ns, binary.stat().st_mtime_ns)
        if generated <= max(p.stat().st_mtime_ns for p in (XML, Path(__file__), LIBRARY, ASSETS)):
            return False
        data = json.loads(manifest.read_text(encoding='utf8'))
        return (isinstance(data, dict) and isinstance(data.get('tiles'), list) and bool(data['tiles'])
                and isinstance(data.get('recipes'), list) and len(data['recipes']) == BASES+len(JOINERY)
                and data.get('brushes') and data.get('fields')
                and data.get('bytes') == binary.stat().st_size > 0)
    except (FileNotFoundError, ValueError):
        return False


def build():
    OUT.mkdir(exist_ok=True)
    (OUT / '.gdignore').touch()
    manifest, binary = OUT / 'fortress.json', OUT / 'fortress.bin'
    if current(manifest, binary):
        return
    if not LIBRARY.is_file() or not ASSETS.is_file():
        raise FileNotFoundError('缺少本机体素与纹理源文件 .local/library.json 和 .local/assets.bin')
    info = json.loads(LIBRARY.read_text(encoding='utf8'))
    if (not info.get('models') or not info.get('brushes') or len(info['materials']) != BASES
            or ASSETS.stat().st_size != info['bytes']):
        raise ValueError('本机资源库缺少体素笔刷或纹理数据不完整')
    xml = ElementTree.parse(XML)
    tiles = []
    for element in xml.findall(".//enum-type[@type-name='tiletype']/enum-item"):
        fields = {a.get('name'): a.get('value') for a in element.findall('item-attr')}
        tiles.append([fields.get(key, '') for key in ('shape', 'material', 'special', 'caption')])
    if not tiles:
        raise ValueError('DF tile dictionary is empty')
    temp = OUT / f'fortress.{os.getpid()}.tmp'
    try:
        with ASSETS.open('rb') as source, temp.open('wb') as stream:
            brushes = voxel_brushes(info, source, stream)
            recipes, fields = native_layers(info, source, stream)
            recipes.extend(furniture(i, recipe, stream) for i, recipe in enumerate(JOINERY, BASES))
        temp.replace(binary)
        temp.write_text(json.dumps(dict(tiles=tiles, recipes=recipes, brushes=brushes,
                                       fields=fields, bytes=binary.stat().st_size)), encoding='utf8')
        temp.replace(manifest)
    finally:
        temp.unlink(missing_ok=True)


if __name__ == '__main__':
    build()
