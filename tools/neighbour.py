"""On-demand neighbouring world tiles, keyed by source and immutable viewer settings."""
from pathlib import Path
import json
import os
import sys
import shutil
from hashlib import sha256
from itertools import product
from time import perf_counter
from uuid import uuid4

sys.path.insert(0,str(Path(__file__).resolve().parents[1]/'.local'/'python'))
import numpy as np
from worlds import LOCAL
from region import World
import medium, scene_assets, placements, radiance, water
from render_tables import decode, load_atmosphere
from render_region import page
from architecture import decorations
from density import HALO

VERSION = 4


def catalog(table,dest,selection):
    layers = {i['index']:dict(i,rows=[table['rows'][j] for j in i['rows']])
              for group in table['layers'] for i in group}
    buildings = dict(enumerate(table['buildings']))
    data = dict(selection=selection,layers=layers,buildings=buildings)
    tmp = dest/('materials.'+uuid4().hex+'.tmp')
    tmp.write_text(json.dumps(data,allow_nan=False),'utf8')
    try:
        # Atomic create, never replace a catalogue another tile already opened.
        os.link(tmp,dest/'materials.json')
    except FileExistsError:
        pass
    finally:
        tmp.unlink(missing_ok=True)


def build(cache,x,z,lod):
    if Path(cache).name!=cache or (x,z)==(0,0) or lod not in (0,1,2):
        raise ValueError('Invalid tile request')
    base = LOCAL/cache
    doc = json.loads((base/'manifest.json').read_text('utf8'))
    sel = doc['selection']
    info = json.loads((LOCAL/'library.json').read_text('utf8'))
    if sel['source']!=info['worlds']:
        raise ValueError('Stale world selection')
    tools=Path(__file__).parent
    codec=sha256(b''.join((tools/name).read_bytes() for name in
                          ('neighbour.py','render_region.py','placements.py','fixtures.py','radiance.py',
                           'architecture.py','medium.py','water.py','surface_field.py','visibility.py'))).hexdigest()
    token = sha256(json.dumps([codec,sel,doc['area'],doc['strict'],doc['wide'],doc['quantized'],
                               doc['fog']['removed'],doc['fog']['resistance'],doc['detail'],doc['source_only'],VERSION],sort_keys=True).encode()).hexdigest()[:16]
    root = base/('tiles-'+token)
    root.mkdir(exist_ok=True)
    path = root/f'{x}_{z}_{lod}'
    if (path/'tile.json').exists():
        return path
    t0 = perf_counter()
    dest = root/('staging-'+uuid4().hex)
    dest.mkdir()
    level = max(0,sel['level']-lod)
    factor = 1<<(sel['level']-level)
    world = World(sel['world'],level)
    extent = np.asarray(sel['size'])
    raw = np.asarray(sel['origin'])+extent*[x,0,z]
    start = np.maximum(0,raw//factor)
    size = np.minimum(world.extent,(raw+extent)//factor)-start
    pages = []
    layers,slots = set(),set()
    data = dict(selection=sel,levels=[],instances={},water={},lights=[],pose_floats=7,lod=lod)
    table = decode(info,world.record['guid'])
    scene = scene_assets.load(info['worlds'])
    table['rules']=scene['slots']
    for rule,building in zip(table['rules'],table['buildings']):
        building['side_only'] = rule['side'] or building['side_only']
    if not (root/'materials.json').exists():
        catalog(table,root,sel)
    if np.all(size>0):
        origin = start*world.spacing+world.record['origin']
        grid = world.read(start,size)
        words = medium.read_words(world,start,size,table['fog'],doc['fog']['removed'])
        data['fog']=medium.volume(world,start,size,words,table['fog'],load_atmosphere(info),scene,dest,
                                  doc['fog']['removed'],doc['fog']['resistance'])
        t1 = perf_counter()
        for offset in product(*(range(0,k,64) for k in size)):
            shape = np.minimum(size-offset,64)
            region = tuple(slice(i,i+n+2*HALO) for i,n in zip(offset,shape))
            box = grid[region]
            if not (box&255).any():
                continue
            p = start+offset
            name = 'page-'+'-'.join(map(str,offset))+'.bin'
            with (dest/name).open('wb') as out:
                counts,ids,used = page(world,p,shape,box,words[region],table,out,doc['quantized'],doc['detail'] and not lod,
                                  doc['area'],sel['collision'],doc['wide'],doc['strict'],False,
                                  (start,size) if lod else None)
            layers.update(ids)
            slots.update(used)
            if counts:
                pages.append(dict(path=name,bytes=(dest/name).stat().st_size,
                                  center=(origin+(offset+shape*.5)*world.spacing).tolist(),
                                  radius=float(np.linalg.norm(shape)*world.spacing*.5)))
        t2 = perf_counter()
        if pages:
            data['levels']=[dict(level=level,spacing=world.spacing,pages=pages)]
        data['start']=origin.tolist()
        data['size']=(size*world.spacing).tolist()
        poses,lights,metadata = placements.load(world,data['start'],data['size'],info,scene,dest)
        data['water']=water.build(scene,world.record['guid'],origin,size*world.spacing,dest)
        if not doc['source_only']:
            from scatter import populate
            extra,estimated=populate(grid,words,world,start,table,data['water'],dest)
            for key,items in extra.items():
                if not poses.get(key):
                    poses[key]=items
            if not lights:
                lights=estimated
        if not lod:
            trim,_ = decorations(grid,start,scene['slots'],world.spacing,world.record['origin'])
            for key,values in trim.items():
                poses.setdefault(key,[]).extend([*v,1.] for v in values)
        poses = {k:[p if len(p)==7 else [*p,1.] for p in rows] for k,rows in poses.items()}
        with (dest/'instances.bin').open('wb') as f:
            for name,rows in poses.items():
                data['instances'][name]=len(rows)
                np.asarray(rows,'<f4').tofile(f)
        data.update(lights=lights,entities=metadata)
        if not lod:
            data['layers'] = {i['index']:dict(i, rows=[table['rows'][j] for j in i['rows']])
                              for group in table['layers'] for i in group if i['index'] in layers}
            data['buildings'] = {i:table['buildings'][i] for i in sorted(slots)}
            stride = max(2, 1 << max(0, int(np.ceil(np.log2(max(size)/64)))))
            data['probes']=radiance.build(world,grid,words,start,stride,table,info,dest,poses,lights,scene,pages=pages)
        else:
            # Distant tiles retain column ceilings and use the same weather masks.
            step=max(1,int(np.ceil(max(size)/80)))
            cells = grid[medium.INNER]
            materials = np.where(radiance.occupied(cells),np.maximum(1,cells&255),0).astype('u1')
            roof = ((materials!=0)*np.arange(1,size[1]+1)[None,:,None]).max(axis=1)
            (roof.T*world.spacing+origin[1]).astype('<f4').tofile(dest/'shelter.f32')
            materials[(materials>0)&(materials<128)] = 1
            for axis in range(3):
                materials = np.maximum.reduceat(materials,np.arange(0,size[axis],step),axis)
            from render_region import irradiance
            light = irradiance(materials,table['buildings'])
            radiance.write_volume(dest,'probes.rgba',light,'u1')
            data['probes']=dict(size=materials.shape,stride=step*world.spacing,
                                shelter=dict(size=size.tolist(),stride=world.spacing))
        data['timings_ms']=[round(1000*v,2) for v in (t1-t0,t2-t1,perf_counter()-t2)]
    (dest/'tile.json').write_text(json.dumps(data,allow_nan=False),'utf8')
    try:
        dest.rename(path)
    except OSError:
        if not (path/'tile.json').exists():
            raise
        shutil.rmtree(dest)
    return path


if __name__=='__main__':
    print(build(sys.argv[1],*map(int,sys.argv[2:])).relative_to(LOCAL).as_posix())

