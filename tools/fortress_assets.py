"""Compile the fortress material recipes, periodic mip pages and DF tile table."""
import json
import os
from pathlib import Path
from xml.etree import ElementTree

ROOT = Path(__file__).resolve().parents[1]
OUT = ROOT / '.local'
XML = Path(os.environ.get('DFCN_DIR', ROOT.parent / 'dfcn')) / 'data/upstream/df-structures/df.d_basics.xml'
SIZE = 1024
# Order is Brushes.Mat. Pigment, dry roughness, relief in metres.
RECIPES = [
    ('827d74', .79, .024), ('7e5d42', .91, .015), ('718748', .85, .013),
    ('b09658', .86, .01), ('677048', .85, .012), ('586838', .89, .018),
    ('8cb8c0', .17, .004), ('e6ebee', .78, .006), ('ab7058', .81, .009),
    ('676460', .87, .028), ('cfb67d', .92, .005), ('a59f8b', .75, .012),
    ('88847b', .80, .022), ('915f37', .62, .008), ('b07e50', .64, .008),
    ('6d4b34', .90, .029), ('cdc7bd', .28, .002), ('807e78', .39, .002),
    ('ad7940', .33, .002), ('9f4939', .79, .01), ('92897b', .76, .014),
    ('a25940', .83, .014), ('754329', .49, .005),
]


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


def material(index, recipe, stream):
    import numpy as np
    tint, rough, relief = recipe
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
    h = .50 + .19*coarse + .13*mid + .049*grit + .024*grains
    vein = np.sin((x*3 + y*5 + .24*coarse + mid*.047)*np.pi*2)
    pigment = .97 + .084*mid + .09*coarse + .085*grit + .064*grains
    if index in (0, 9, 16):
        seams = np.exp(-np.abs(vein)*13)
        strata = noise(4, 45)
        h += .125*strata - seams*.15
        pigment += .12*strata - seams*(.32 if index == 16 else .15)
    elif index in (2, 3, 4, 5):
        blades = noise(320, 59)
        h += blades*.14
        pigment += .26*blades + .08*noise(140)
    elif index in (13, 14, 15, 22):
        rings = np.sin((y*44 + .57*coarse + .16*mid)*np.pi*2)
        grain = noise(11, 460)
        h += rings*.08 + grain*.105
        pigment += .12*rings + grain*.18
        if index == 15:
            fissure = np.maximum(0, noise(68, 9))**2
            h -= .45*fissure
            pigment -= .48*fissure
        if index == 14:
            h -= .26*(np.abs((y*6+.5)%1-.5)<.021)
    elif index in (11, 12, 20, 21):
        rows = 7 if index == 21 else (5 if index == 12 else 3)
        t = rows*y + .018*mid + .009*grit
        s = x*(4 if index == 21 else 2) + .5*(np.floor(t)%2) + .02*mid
        edge = np.minimum(abs((s+.5)%1-.5)*1.7, abs((t+.5)%1-.5))
        mortar = np.clip((.045-edge)*36, 0, 1)
        pigment += mortar*(.24 if index == 21 else -.28)
        h -= mortar*.35
    elif index in (17, 18):
        pigment += noise(6, 718)*.11
        h = .5 + .02*mid + .056*grains
    elif index == 6:
        pigment += .2*np.exp(-np.abs(vein)*17)

    base = np.array(list(bytes.fromhex(tint)), dtype='f')/255
    rgb = np.clip(pigment[..., None]*base, 0, 1)
    rgb = np.where(rgb <= .04045, rgb/12.92, ((rgb+.055)/1.055)**2.4)
    h = np.clip(h, 0, 1)
    slope = np.stack([np.roll(h, 1, i)-np.roll(h, -1, i) for i in (1, 0)], -1)*relief*SIZE*.5
    normal = np.concatenate((slope, np.ones_like(h)[..., None]), -1)
    normal /= np.linalg.norm(normal, axis=2, keepdims=True)
    occ = np.clip(.99 - np.maximum(.0, .52-h)*.57, .4, 1)
    rough2 = np.clip(rough + .054*mid + .042*grains, .08, .99)**2

    def half(a):
        return (a[::2, ::2]+a[1::2, ::2]+a[::2, 1::2]+a[1::2, 1::2])*.25
    def pack(a):
        return np.clip(a*255+.5, 0, 255).astype('u1')

    tail = [[], [], []]
    while True:
        side = len(h)
        srgb = np.where(rgb <= .0031308, rgb*12.92, 1.055*rgb**(1/2.4)-.055)
        magnitude = np.linalg.norm(normal, axis=2)
        filtered = np.sqrt(rough2 + np.maximum(0, 1-magnitude))
        maps = [pack(np.dstack((srgb, h))),
                pack(normal[:, :, :2]*.5/magnitude[..., None]+.5), pack(np.dstack((filtered, occ)))]
        if side > 128:
            padded = [np.pad(m, ((4, 4), (4, 4), (0, 0)), mode='wrap') for m in maps]
            for v in range(0, side, 128):
                for u in range(0, side, 128):
                    for encode, data in zip((bc7, bc5, bc5), padded):
                        stream.write(encode(blocks(data[v:v+136, u:u+136])))
        else:
            for dst, encode, data in zip(tail, (bc7, bc5, bc5), maps):
                dst.append(encode(blocks(data)))
        if side == 1:
            break
        rgb, h, normal, rough2, occ = map(half, (rgb, h, normal, rough2, occ))
    for channel in tail:
        stream.write(b''.join(channel))
    return [*rgb[0, 0].tolist(), int(maps[2][0, 0, 0]), 245 if index in (17, 18) else 0, relief]


def build():
    OUT.mkdir(exist_ok=True)
    (OUT / '.gdignore').touch()
    manifest, binary = OUT / 'fortress.json', OUT / 'fortress.bin'
    if min((p.stat().st_mtime_ns if p.exists() else 0) for p in (manifest, binary)) > max(
            XML.stat().st_mtime_ns, Path(__file__).stat().st_mtime_ns):
        return
    xml = ElementTree.parse(XML)
    tiles = []
    for element in xml.findall(".//enum-type[@type-name='tiletype']/enum-item"):
        fields = {a.get('name'): a.get('value') for a in element.findall('item-attr')}
        tiles.append([fields.get(key, '') for key in ('shape', 'material', 'special', 'caption')])
    if not tiles:
        raise ValueError('DF tile dictionary is empty')
    temp = OUT / f'fortress.{os.getpid()}.tmp'
    try:
        with temp.open('wb') as stream:
            recipes = [material(i, recipe, stream) for i, recipe in enumerate(RECIPES)]
        temp.replace(binary)
        temp.write_text(json.dumps(dict(tiles=tiles, recipes=recipes, bytes=binary.stat().st_size)), encoding='utf8')
        temp.replace(manifest)
    finally:
        temp.unlink(missing_ok=True)


if __name__ == '__main__':
    build()
