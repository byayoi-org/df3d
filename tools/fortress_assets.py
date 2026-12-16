"""Build the live fortress from the local voxel library, DF tiles and furniture finishes."""
import hashlib
import inspect
import io
import json
import re
from concurrent.futures import ThreadPoolExecutor
import os
import subprocess
import shutil
import tempfile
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
STRUCTURES = ('post', 'wall', 'floor', 'block', 'beam', 'steps')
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
        # Average a small mip in linear light for the CPU irradiance field.
        small = Image.frombytes('RGBA', (16, 16), pigment[-368:], 'bcn', 7)
        color = np.asarray(small, dtype='f')[:, :, :3]/255
        linear = np.where(color <= .04045, color/12.92, ((color+.055)/1.055)**2.4)
        metal = scalar(c['metallic']) if 'metallic' in c else 0.
        spec = scalar(c['reflectance']) if 'reflectance' in c else .5
        # Native CPU height samples share their UV period with the surface.
        # Asset measurements are metres. Runtime coordinates are DF tiles.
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
                displacements[start] = (patch, [len(displacements), w, amplitude/3.2, bias], 3.2*frequency)
            relief.append(displacements[start][1])
        frequency = next((displacements[p][2] for p, _ in entry['displacement'] if p),
                         .92 if i == 15 else (.49 if i >= 11 else .30))
        gain = max((abs(r[2])*3.2 for r in relief),default=0.)
        metres = 3.2/frequency
        height_side = info['textures'][c['height']]['width']
        maps = channel(c['height'],139),channel(c['normal'],141),channel(c['roughness'],139),channel(c['ao'],139)
        dependency = digest(functions(micro_finish,blocks,bc5),[side,height_side,metres,gain],*maps)
        finish = CACHE/f'{i}-{dependency}.bc'
        if not finish.exists():
            with finish.with_suffix('.tmp').open('wb') as packed:
                micro_finish(packed,side,height_side,metres,gain,*maps)
            finish.with_suffix('.tmp').replace(finish)
        stream.write(finish.read_bytes())
        rows.append(dict(input=digest(pigment,dependency),tile_m=metres, height_m=gain, normal_v=-1, roughness=scalar(c['roughness']),name=entry['name'], offset=offset, side=side, color=linear.mean((0, 1)).tolist(),
                         metal=metal, spec=spec, frequency=frequency, relief=relief))
    fields = dict(offset=stream.tell(), count=len(displacements))
    for patch, _, _ in displacements.values():
        stream.write(patch.tobytes())
    fields['maps'] = dict(grass_height=masks((2, 4), 'height', 139, 512),
                          metal_mask=masks((17, 18), 'metallic', 139, 1024),
                          ice_glow=masks((6,), 'emissive', 132, 2048),
                          mineral_glow=masks((19,), 'emissive', 132, 1024))
    return rows, fields


def aperture(points, indices, size):
    """Rasterize the same frame from both sides, including subpixel edge coverage."""
    import numpy as np
    from PIL import Image, ImageDraw
    position = points / np.array(size) + (.5, 0., .5)
    coverage = Image.new('L', (1024, 1024))
    pen = ImageDraw.Draw(coverage)
    for triangle in indices.reshape(-1, 3):
        poly = position[triangle, :2]*1024
        pen.polygon([tuple(p) for p in poly], fill=255)
    mask = np.asarray(coverage.resize((256, 256), Image.Resampling.BOX))
    return (255-mask).astype('u1').tobytes()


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


def micro_finish(stream,side,height_side,metres,gain,height,normals,roughness,occlusion):
    from PIL import Image
    import numpy as np
    def single(data,n):
        return Image.frombytes('L',(n,n),data,'bcn',4)
    def half(x):
        return (x[::2,::2]+x[1::2,::2]+x[::2,1::2]+x[1::2,1::2])*.25
    channels = np.frombuffer(normals,dtype='<u8',count=side*side//8).reshape(-1,2)
    xy = np.stack([np.asarray(single(channels[:,i].tobytes(),side),dtype='f')/127.5-1 for i in range(2)],axis=-1)
    if gain:
        # Remove the band already displaced in the CPU mesh. Preserve the
        # authored pore normals and use metre-spaced slopes for the residual.
        field = single(height,height_side)
        base = field.resize((min(64,height_side),)*2,Image.Resampling.BOX)
        residual = np.asarray(field.resize((side,side),Image.Resampling.BILINEAR),'f')
        residual -= np.asarray(base.resize((side,side),Image.Resampling.BILINEAR),'f')
        residual *= gain/(2*255*metres/side)
        for axis,k in ((1,0),(0,1)):
            slope = np.roll(residual,1,axis)-np.roll(residual,-1,axis)
            xy[...,k] += (.42 if k==0 else -.42)*np.clip(slope,-.81,.81)
    z = np.sqrt(np.maximum(.001,1.-np.sum(xy*xy,2)))
    v = np.dstack((xy,z))
    v /= np.linalg.norm(v,axis=2,keepdims=True)
    rms = (np.asarray(single(roughness,side),'f')/255)**2
    out = []
    off = 0
    while True:
        n = len(v)
        count = max(1,n*n//16)*8
        mag = np.linalg.norm(v,axis=2)
        normal = np.clip(v[...,:2]*127.5/np.maximum(.0001,mag[...,None])+128,0,255).astype('u1')
        filtered = np.clip(np.sqrt(rms+np.maximum(0.,1.-mag))*255+.5,0,255).astype('u1')
        for start in range(0,n,128):
            stream.write(bc5(blocks(normal[start:start+128])))
        bc4 = b''.join(bc5(blocks(filtered[start:start+128,:,None])) for start in range(0,n,128))
        out.append(np.column_stack([np.frombuffer(data,'<u8') for data in (bc4,occlusion[off:off+count])]).tobytes())
        off += count
        if n==1:
            break
        v,rms = half(v),half(rms)
    stream.write(b''.join(out))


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
    return dict(offset=offset, side=SIZE, tile_m=metres, normal_v=1, height_m=relief, roughness=rough, color=rgb[0, 0].tolist(), metal=0., spec=.5, frequency=2.)


def trim_pages(stream):
    from PIL import Image, ImageDraw, ImageFilter
    import math
    result = {}
    for name,columns in [('portal',7),('chalice',1)]:
        width = columns*480
        image = Image.new('L',(width,width),128)
        pen = ImageDraw.Draw(image)
        def chase(points,weight):
            pen.line(points,fill=181,width=weight+6,joint='curve')
            pen.line(points,fill=38,width=weight,joint='curve')
        if name=='portal':
            # Frame rebate, through tenons and edge scoring in local panel UV.
            for x in (138,width-138):
                for dx in (-32,32):
                    chase([(x+dx,32),(x+dx,width-32)],7)
                for y in (176,580,2780,3184):
                    for off in (-31,31):
                        chase([(x-27,y+off),(x+27,y+off)],6)
            for y in (403,2957):
                for dy in (-80,80):
                    chase([(86,y+dy),(width-86,y+dy)],6)
                for k in range(7):
                    x = round(width*(.08+.14*k))
                    pen.ellipse((x-52,y-52,x+52,y+52),outline=69,width=7)
            for x in (300,3060):
                for y in range(744,2680,94):
                    chase([(x-19,y),(x,y+26),(x+19,y)],4)
        else:
            for y in (26,40,75,317,357):
                chase([(0,y),(480,y)],3)
            for sign in (-1,1):
                chase([(i,round(58+sign*12*math.cos(i*math.pi/24))) for i in range(481)],2)
            for x in range(12,480,24):
                chase([(x-5,89),(x,94),(x+5,89)],2)
        image = image.filter(ImageFilter.GaussianBlur(1.15))
        result[name] = dict(offset=stream.tell(),columns=columns)
        pad = Image.new('L',(width+32,width+32),128)
        pad.paste(image,(16,16))
        for j in range(columns):
            for i in range(columns):
                u,v = i*480,j*480
                page = pad.crop((u,v,u+512,v+512))
                while True:
                    stream.write(page.tobytes())
                    if page.width==1: break
                    page = page.resize((page.width//2,)*2,Image.Resampling.BOX)
    return result


CACHE = OUT/'fortress-dcc'
SHADERS = ROOT/'shaders'


def digest(*inputs):
    h = hashlib.sha256()
    for value in inputs:
        if isinstance(value,Path):
            value = value.read_bytes()
        elif not isinstance(value,bytes):
            value = json.dumps(value,sort_keys=True).encode()
        h.update(len(value).to_bytes(8,'little'))
        h.update(value)
    return h.hexdigest()


def functions(*items):
    return digest(*[inspect.getsource(fn) for fn in items])


def shader_tree(path):
    deps = {}
    def visit(file):
        if file.name in deps:
            return
        deps[file.name] = digest(file)
        for name in re.findall(r'^\s*#include\s+["<]([^">]+)',file.read_text(),re.M):
            visit(ROOT/name[6:] if name.startswith('res://') else file.parent/name)
    visit(path)
    return deps


def pipelines():
    imports = {p.stem:shader_tree(p) for p in sorted(SHADERS.glob('*.glsl'))}
    output = ROOT/'.godot/imported'
    signature = digest(imports)
    stamp = CACHE/'imports'
    if (not stamp.is_file() or stamp.read_text()!=signature or
            any(not next(output.glob(f'{name}.glsl-*.res'),None) for name in imports)):
        print('正在导入要塞 GLSL → SPIR-V',flush=True)
        subprocess.run([os.environ.get('GODOT','godot'),'--headless','--path',str(ROOT),'--import','--quiet'],check=True)
        stamp.write_text(signature)
    catalog = CACHE/'features.json'
    fingerprint = digest(imports,ROOT/'project.godot',ROOT/'tools/fortress_programs.gd',
                         *sorted((ROOT/'scripts').rglob('*.gd')),*sorted(SHADERS.glob('*.gdshader*')))
    if not catalog.exists() or json.loads(catalog.read_text()).get('input')!=fingerprint:
        with tempfile.TemporaryDirectory(dir=CACHE) as tmp:
            target = Path(tmp)/'features'
            result = subprocess.run([os.environ.get('GODOT','godot'),'--headless','--path',str(ROOT),'--quiet',
                            '--script','res://tools/fortress_programs.gd','--',str(target)],stderr=subprocess.PIPE,text=True)
            if result.stderr:
                print(result.stderr,flush=True)
            if result.returncode or 'SCRIPT ERROR:' in result.stderr:
                raise RuntimeError('无法编译要塞场景与着色器目录')
            doc = json.loads(target.read_text())
            for row in doc['layouts']:
                deps = shader_tree(SHADERS/(row['shader']+'.gdshader')) if row['shader'] else {}
                row.update(input=digest(row,deps),dependencies=deps)
            doc.update(input=fingerprint,imports=imports)
            target.write_text(json.dumps(doc))
            target.replace(catalog)
    return json.loads(catalog.read_text())


def prototypes(folder, source_hash, bake_hash):
    parts = CACHE/'parts'
    if not parts.exists() or not (CACHE/'source').exists() or (CACHE/'source').read_text()!=source_hash:
        print('正在制作要塞原型',flush=True)
        subprocess.run([os.environ.get('GODOT','godot'),'--headless','--quiet','--path',str(ROOT),
                        '--script','res://tools/prototype_source.gd','--',str(folder/'source')],check=True)
        (folder/'source').replace(parts)
        (CACHE/'source').write_text(source_hash)
    index = CACHE/'index.json'
    if index.exists():
        data = json.loads(index.read_text())
        if data['input']==bake_hash and all((CACHE/(key+'.mesh')).exists() for key in data['rows']):
            return data['rows']
    print('正在烘焙构件、接触体与光学表面',flush=True)
    shutil.copyfile(parts,folder/'parts')
    workers = min(6,max(1,(os.cpu_count() or 2)//2))
    def bake(i):
        subprocess.run([os.environ.get('BLENDER','blender'),'-b','-t','1','--factory-startup','--python-exit-code','1',
                        '--python',str(ROOT/'tools/fortress_sculpt.py'),'--',str(folder),str(i),str(workers)],
                       env=dict(os.environ,OPENBLAS_NUM_THREADS='1',OMP_NUM_THREADS='1'),check=True)
        return json.loads((folder/f'catalog{i}.json').read_text())
    with ThreadPoolExecutor(workers) as executor:
        rows = dict(sorted((k,v) for shard in executor.map(bake,range(workers)) for k,v in shard.items()))
    (folder/'index').write_text(json.dumps(dict(rows=rows,input=bake_hash)))
    (folder/'index').replace(index)
    for file in CACHE.glob('*.mesh'):
        if file.stem not in rows:
            file.unlink()
            file.with_suffix('.json').unlink(missing_ok=True)
    return rows


def compile_materials(info,source,stream):
    recipes,fields = native_layers(info,source,stream)
    for i,recipe in enumerate(JOINERY,BASES):
        dependency = digest(i,recipe,SIZE,functions(furniture,blocks,bc5,bc7))
        layer = CACHE/f'{i}-{dependency}.bc'
        if not layer.exists():
            with layer.with_suffix('.tmp').open('wb') as data:
                row = furniture(i,recipe,data)
            layer.with_suffix('.json').write_text(json.dumps(row))
            layer.with_suffix('.tmp').replace(layer)
        row = json.loads(layer.with_suffix('.json').read_text())
        row.update(offset=stream.tell(),input=dependency)
        stream.write(layer.read_bytes())
        recipes.append(row)
    return recipes,fields


def layout(folder, info, models, stream):
    import numpy as np
    def copy(source, offset, length):
        at = stream.tell()
        source.seek(offset)
        data = source.read(length)
        if len(data)!=length:
            raise ValueError('Incomplete authoring data')
        stream.write(data)
        return at
    with ASSETS.open('rb') as source,(folder/'layers').open('w+b') as layers:
        brushes = voxel_brushes(info,source,stream)
        recipes,fields = compile_materials(info,source,layers)
        fields['offset'] = copy(layers,fields['offset'],fields['count']*66*66)
        for name in ('window','gem_frame','stone_embrasure','building_grate_wall','building_bars_vertical','building_grate_floor','building_bars_floor'):
            record = models[name]
            mesh = record['levels'][0]
            with (CACHE/(name+'.mesh')).open('rb') as f:
                f.seek(mesh['offset'])
                points = np.fromfile(f,'<f4',mesh['vertices']*3).reshape(-1,3)
                f.seek(mesh['offset']+mesh['vertices']*mesh['stride'])
                indices = np.fromfile(f,'<i4',mesh['indices'])
            if name.endswith('_floor'):
                points = points[:,[0,2,1]].copy()
                points[:,1] += .5
            elif name.startswith('building_'):
                points[:,1] /= points[:,1].max()
            pixels = aperture(points,indices,(1,1,1))
            record.update(aperture=stream.tell(),open_area=float(np.frombuffer(pixels,'u1').mean()/255.))
            stream.write(pixels)
        for name,record in models.items():
            with (CACHE/(name+'.mesh')).open('rb') as src:
                record['collision'] = copy(src,record['collision'],24*record['shapes'])
        header = stream.tell()
        def chain(side):
            return (side*side*4-16)//3+32
        tail = chain(256)
        for row in recipes:
            size = chain(row['side'])
            row.update(tail=stream.tell(),formats=['BC7_SRGB','BC5','BC5'],tail_bytes=tail,detail_bytes=size-tail)
            for c in range(3):
                copy(layers,row['offset']+(c+1)*size-tail,tail)
        def geometry(name,lod):
            with (CACHE/(name+'.mesh')).open('rb') as src:
                start = lod['offset']
                lod['offset'] = copy(src,start,lod['length'])
                for part in lod['ray_parts']:
                    part['offset']+=lod['offset']-start
        panels = [k for k,r in models.items() if 'aperture' in r]
        ordered = sorted(models,key=lambda k:(k not in panels and not k.startswith(('door','hatch')),k))
        for name in ordered:
            geometry(name,models[name]['levels'][-1])
        for row in fields['maps'].values():
            row['offset'] = copy(layers,row['offset'],row['size']*row['count'])
        for name in ordered:
            record = models[name]
            for level in reversed(record['levels'][:-1]):
                geometry(name,level)
            if 'detail' in record:
                page = record['detail']
                with (CACHE/(name+'.mesh')).open('rb') as f:
                    page['offset'] = copy(f,page['offset'],page['length'])
        for row in sorted(recipes,key=lambda r:r['side']):
            size = chain(row['side'])
            row['detail'] = stream.tell()
            start = row.pop('offset')
            for c in range(3):
                copy(layers,start+c*size,size-tail)
    trims = trim_pages(stream)
    return dict(header_bytes=header,prototypes=models,recipes=recipes,fields=fields,brushes=brushes,trims=trims)


def build():
    CACHE.mkdir(exist_ok=True,parents=True)
    (OUT/'.gdignore').touch()
    program = pipelines()
    manifest = OUT/'fortress.json'
    previous = json.loads(manifest.read_text(encoding='utf8')) if manifest.exists() else {}
    script = ROOT/'scripts'
    source_hash = digest(ROOT/'tools/prototype_source.gd',script/'fixture_catalog.gd',
                         *[script/'buildings'/f'{k}.gd' for k in ('mesh','joinery','furniture','structures','lamps','workstations','masonry')],
                         *[re.findall(r'(?ms)^const (?:GOODS|FAMILIES|SILHOUETTES|FITTINGS|TABLE_TOP|FOOT_INSET) := (?:\{.*?^\}|[^\n]+)',(script/file).read_text()) for file in ('objects.gd','batch.gd')])
    bake_hash = digest(source_hash,ROOT/'tools/fortress_sculpt.py',ROOT/'tools/surface_bake.py')
    # The library is large. Fingerprint its referenced ranges only after a source change.
    stamp = [ASSETS.stat().st_size,ASSETS.stat().st_mtime_ns]
    deps = dict(source=source_hash,bake=bake_hash,tiles=digest(XML),library=digest(LIBRARY),
                writer=digest(Path(__file__)),source_stamp=stamp)
    if previous.get('dependencies')==deps and (OUT/previous['binary']).is_file() and previous['pipelines']==program:
        return
    with tempfile.TemporaryDirectory(dir=OUT) as tmp:
        folder = Path(tmp)
        if previous.get('dependencies')==deps and (OUT/previous['binary']).is_file():
            doc = previous.copy()
        else:
            info = json.loads(LIBRARY.read_text(encoding='utf8'))
            if not info.get('brushes') or len(info['materials'])!=BASES or ASSETS.stat().st_size!=info['bytes']:
                raise ValueError('本机资源库缺少体素笔刷或纹理数据不完整')
            models = prototypes(folder,source_hash,bake_hash)
            xml = ElementTree.parse(XML)
            tiles = []
            for element in xml.findall(".//enum-type[@type-name='tiletype']/enum-item"):
                fields = {a.get('name'): a.get('value') for a in element.findall('item-attr')}
                tiles.append([fields.get(key,'') for key in ('shape','material','special','caption')])
            if not tiles:
                raise ValueError('DF tile dictionary is empty')
            binary = 'fortress-'+digest(deps)[:24]+'.bin'
            with (folder/'data').open('wb') as stream:
                doc = layout(folder,info,models,stream)
                doc.update(tiles=tiles,bytes=stream.tell(),binary=binary,dependencies=deps)
            (folder/'data').replace(OUT/binary)
        doc['pipelines'] = program
        (folder/'manifest').write_text(json.dumps(doc,separators=(',',':')),encoding='utf8')
        (folder/'manifest').replace(manifest)
        for old in OUT.glob('fortress*.bin'):
            if old.name!=doc['binary'] and (old.name=='fortress.bin' or re.fullmatch('fortress-[0-9a-f]{24}.bin',old.name)):
                old.unlink(missing_ok=True)


if __name__ == '__main__':
    build()
