"""Build indexed, independently streamable draw pages alongside a read-only region."""
import argparse
from collections import Counter
from hashlib import sha256
from itertools import product
import json
import os
from pathlib import Path
from struct import pack

import numpy as np

from bake import bake, buildings, triangles, refine, simplify, pack_triangles, MISSING
import medium
import edits as overlays
from uuid import uuid4
import scene_assets
import placements
import water
import radiance
import brick
from architecture import decorations
from scatter import populate
from density import evaluate, HALO
from region import World
from render_tables import decode, load_atmosphere
from worlds import LOCAL, INDEX

VERSION = 4


def irradiance(grid, buildings):
    """Diffuse sky and GI material radiance through empty coarse cells, never across a solid."""
    # grid stores 0 for air, 1 for ordinary occupied cells, 128+ for building slots.
    air = (grid == 0)
    sky = np.logical_and.accumulate(air[:, ::-1], axis=1)[:, ::-1]
    light = np.zeros((*grid.shape,4), 'f4')
    light[sky,3] = 1
    for axis in range(3):
        for step in (-1,1):
            source = np.roll(grid, step, axis=axis)
            source.swapaxes(axis,0)[0 if step==1 else -1] = 0
            face = (0 if step>0 else 2) if axis==1 else 1
            lookup = np.zeros((256,3), 'f4')
            lookup[1] = [.15,.14,.13]
            glow = np.zeros_like(lookup)
            for i, building in enumerate(buildings):
                material = building['gi'][face]
                lookup[128+i] = np.array(material['color'])*(1-material['metallic'])
                glow[128+i] = np.array(material['emission'])*material['gain']
            light[...,:3] += (lookup[source]*sky[...,None]*.25 + glow[source]) * air[...,None]
    source_light = light.copy()
    for _ in range(6):
        previous = light
        light = source_light.copy()
        for axis in range(3):
            for step in (-1,1):
                neighbour = np.roll(previous, step, axis=axis)
                neighbour.swapaxes(axis,0)[0 if step==1 else -1] = 0
                light[...,:3] += neighbour[...,:3]*(.69/6.)*air[...,None]
                light[...,3] = np.maximum(light[...,3],neighbour[...,3]*.69*air)
    return np.rint(np.clip(light,0,1)*255).astype('u1')


def write_mesh(out, points, normals, faces, attributes):
    out.write(pack('<2I', len(points), faces.size))
    for a in (points, normals):
        out.write(a.astype('<f4').tobytes())
    for array in attributes:
        out.write(array.tobytes())
    out.write(faces.astype('<u4').tobytes())


def seal_edges(p,n,r,f,start,extent,seam):
    # Project the perimeter inward along the face normal, with a small outward
    # overlap. Use the original corner attributes on both ends of each strip.
    lo,size = seam
    shifts = []
    edges = []
    pairs = f[:,[[0,1],[1,2],[2,0]]].reshape(-1,2)
    for axis in (0,2):
        for sign in (-1,1):
            high = sign>0
            if start[axis]+high*extent[axis]!=lo[axis]+high*size[axis]:
                continue
            near = np.abs(p[:,axis]-high*extent[axis])<1.05
            candidates = pairs[near[pairs].all(axis=1)]
            _,ids,count = np.unique(np.sort(candidates,axis=1),axis=0,return_index=True,return_counts=True)
            chosen = candidates[ids[count==1]]
            if len(chosen):
                edges.append(chosen)
                shifts.append(np.broadcast_to(np.eye(3)[axis]*sign*1.15,(len(chosen)*2,3)))
    if not edges:
        return p,n,r,f
    edge = np.concatenate(edges)
    src = edge.ravel()
    generated = np.arange(len(src)).reshape(-1,2)+len(p)
    strip = np.column_stack((edge,generated))[:,[1,0,2,1,2,3]].reshape(-1,3)
    return (np.vstack((p,p[src]+np.concatenate(shifts)-n[src]*1.75)),
            np.vstack((n,n[src])),np.vstack((r,r[src])),np.vstack((f,strip)))


def page(world, start, extent, grid, words, table, output, quantized, subdivide, area, collision, wide=False, strict=False, far=False, seam=None):
    used, slots = set(), set()
    # Building cells are not air-filled terrain samples and do not enter ordinary layer weights.
    p, n, f, r = evaluate(grid, "terrain-wide" if wide else "terrain", words)
    if seam is not None and len(f):
        p,n,r,f = seal_edges(p,n,r,f,start,extent,seam)
    if far and len(f):
        p,n,r,f = simplify(p,n,r,f,extent)
    if subdivide and len(f):
        p,n,r,f = refine(p,n,r,f,extent)
    origin = world.record['origin']
    stats = Counter()
    if len(f):
        underground = r[:,7]!=0
        if area != 'auto':
            underground[:] = area == 'underground'
        ids, weights = bake(n, r, underground, table['layers'], quantized, strict)
        stats.update(records=len(p), underground=int(underground.sum()), terrain=len(f),
                     missing=int(np.any(ids==MISSING, axis=1).sum()))
        used.update(int(i) for i in np.unique(ids) if i<MISSING)
        p = (p.astype(float)+start) * world.spacing + origin
        if collision:
            p = world.displace(p,n,r)
        src, index, palette, mixes = triangles(ids, weights, f, quantized, strict)
        if strict:
            Path(str(output.name)+'.tri32').write_bytes(pack_triangles(ids,weights,f).tobytes())
        stats['submitted'] = len(src)
        # Custom0-2 hold flat IDs, custom3 and color hold 8 UNORM8 weights.
        # The final four weights occupy UV and UV2.
        attrs = [palette[:,i:i+4] for i in (0,4,8)] + [mixes[:,0:4],mixes[:,4:8]]
        attrs.extend(mixes[:,i:i+2].astype('<f4')/255 for i in (8,10))
        write_mesh(output, p[src], n[src], index, attrs)
    else:
        output.write(bytes(8))
    parts = list(buildings(grid,slots=table['rules'],far=far))
    if parts:
        points, normals, attrs, indices = zip(*parts)
        off = np.cumsum([0]+[len(v) for v in points[:-1]])
        index = np.concatenate([v.ravel()+i for v,i in zip(indices,off)])
        attrs = np.concatenate(attrs)
        slots.update(map(int,np.unique(attrs[:,0])))
        if max(slots) >= len(table['buildings']):
            raise ValueError('Building ID outside draw table')
        points = (np.concatenate(points)+start)*world.spacing + origin
        stats.update(buildings=index.size//3, submitted=len(points))
        write_mesh(output, points, np.concatenate(normals), index, [attrs])
    else:
        output.write(bytes(8))
    return stats, used, slots


def generate(selection, dest, quantized=False, area='auto', detail=True, levels=3, wide=False, strict=False, removed=(), resistance=7, edits=(), publish=False, expected=None, source_only=True):
    info = json.loads((LOCAL/'library.json').read_text('utf-8'))
    if selection['source'] != info['worlds'] or selection['source'] != json.loads(INDEX.read_text('utf-8'))['source']:
        raise ValueError('Region and library have different source archives')
    selection = dict(selection)
    for key in ('vertices','triangles','chunks','bytes','materials'):
        selection.pop(key,None)
    top = selection['level']
    world = World(selection['world'], top)
    table = decode(info, world.record['guid'])
    atmosphere = load_atmosphere(info)
    scene = scene_assets.load(info['worlds'])
    table['rules'] = scene['slots']
    if len(table['rules'])!=len(table['buildings']):
        raise ValueError('Inconsistent building slots')
    for params,building in zip(table['rules'],table['buildings']):
        building['side_only'] = params['side'] or building['side_only']
    removed = frozenset(removed)
    if 0 in removed:
        raise ValueError('Removal ID zero is reserved')
    dest.mkdir(exist_ok=True, parents=True)
    index = dest/'manifest.json'
    snapshot = ''
    previous = {}
    prior = None
    old = {}
    if publish:
        if index.exists():
            old = json.loads(index.read_text('utf-8'))
            if old.get('snapshot') and old.get('selection')==selection:
                prior = dest/old['snapshot']
                if prior.resolve().parent!=dest.resolve():
                    raise ValueError('Invalid snapshot path')
                previous = {page['path']:page for level in old['levels'] for page in level['pages']}
        snapshot = 'revision-'+uuid4().hex
        dest = dest/snapshot
        dest.mkdir()
    offset = np.array(selection['origin'])
    size = np.array(selection['size'])
    if min(size)<1 or min(offset)<0 or np.any(offset+size>world.extent):
        raise ValueError('Invalid region bounds')
    result = dict(version=VERSION, strict=strict, selection=selection, area=area, quantized=quantized, wide=wide, detail=detail,
                  start=(offset*world.spacing+world.record['origin']).tolist(), size=(size*world.spacing).tolist(),
                  levels=[], atmosphere={k:v for k,v in atmosphere.items() if k!='models'})
    result.update(source_only=source_only,requested_levels=levels,snapshot=snapshot,edits=list(edits),reused=0)
    settings = json.dumps([VERSION,strict,area,wide,detail,quantized,selection],sort_keys=True).encode()
    if publish:
        for file in ('render_region.py','bake.py','strict_bake.py','architecture.py','render_tables.py'):
            settings += sha256(Path(__file__).with_name(file).read_bytes()).digest()
        from worlds import WORKER
        settings += sha256(WORKER.read_bytes()).digest()
    top_words = medium.read_words(world,offset,size,table['fog'],removed)
    result['fog'] = medium.volume(world,offset,size,top_words,table['fog'],atmosphere,scene,dest,removed,resistance)
    top_grid,touched = overlays.overlay(world.read(offset,size),offset,size,edits,len(scene['slots']))
    changes = (radiance.occupied(top_grid)[medium.INNER],touched,offset) if touched and world.spacing==.5 else None
    result['water'] = water.build(scene,world.record['guid'],np.array(result['start']),np.array(result['size']),dest,changes)
    result['net_edits'] = len(touched)
    instances,lights,entity_stats = placements.load(world,result['start'],result['size'],info,scene,dest)
    result['entities'] = entity_stats
    if not source_only:
        extra,estimated = populate(top_grid,top_words,world,offset,table,result['water'],dest)
        for key,items in extra.items():
            if not instances.get(key):
                instances[key] = items
        if not lights:
            lights = estimated
    result['lights'] = lights
    trim,counts = decorations(top_grid,offset,scene['slots'],world.spacing,world.record['origin'])
    for name,items in trim.items():
        instances.setdefault(name,[]).extend(items)
    instances = {k:[p if len(p)==7 else [*p,1.] for p in rows] for k,rows in instances.items()}
    result['decorations'] = counts
    result['pose_floats'] = 7
    result['instances'] = {key:len(items) for key,items in instances.items()}
    with (dest/'instances.bin').open('wb') as file:
        for items in instances.values():
            np.asarray(items,'<f4').tofile(file)
    print('Instances',sum(result['instances'].values()),'lights',len(lights),'water quads',result['water'].get('quads',0),flush=True)
    layers, slots = set(), set()
    stride = max(2, 1 << max(0, int(np.ceil(np.log2(max(size)/64)))))
    for lod in range(min(top+1, levels)):
        factor = 1 << lod
        source = World(world.name, top-lod)
        lo = offset//factor
        lengths = (offset+size+factor-1)//factor-lo
        stats = Counter()
        pages = []
        words = top_words if not lod else medium.read_words(source,lo,lengths,table['fog'],removed)
        level_grid = top_grid if not lod else source.read(lo,lengths)
        if lod and touched:
            level_grid,touched = overlays.propagate(level_grid,lo,child,child_origin,touched,scene['slots'])
        child,child_origin = level_grid,lo
        step = 64 if not lod else 96
        for x,z in product(range(0,lengths[0],step), range(0,lengths[2],step)):
            start = lo+[x,0,z]
            extent = np.minimum(lengths-[x,0,z], [step,lengths[1],step])
            for y in range(0,lengths[1],step):
                shape = np.minimum(extent-[0,y,0], step)
                region = tuple(slice(a,a+b+2*HALO) for a,b in zip((x,y,z),shape))
                box = level_grid[region]
                areas = words[region]
                if not np.any(box & 255):
                    continue
                p = start+[0,y,0]
                name = f'p{lod}-{x}-{y}-{z}.bin'
                key = overlays.signature(box,areas,settings) if publish else ''
                if name in previous and previous[name].get('signature')==key:
                    entry = previous[name]
                    overlays.reuse(entry,prior,dest,strict)
                    stats.update(entry['stats'])
                    layers.update(entry['layers'])
                    slots.update(entry['slots'])
                    pages.append(entry)
                    result['reused']+=1
                    continue
                path = dest/name
                with path.open('wb') as output:
                    counts, ids, buildings_used = page(source,p,shape,box,areas,table,output,quantized,
                                                       False,area,selection['collision'],wide,strict)
                if not counts:
                    path.unlink()
                    continue
                stats.update(counts)
                layers.update(ids)
                slots.update(buildings_used)
                entry = dict(path=name, bytes=path.stat().st_size,
                             center=((p+shape*.5)*source.spacing+source.record['origin']).tolist(),
                             radius=float(np.linalg.norm(shape)*source.spacing*.5))
                if detail and lod==0 and counts['terrain']:
                    near = dest/('near-'+name)
                    with near.open('wb') as output:
                        _, extra, _ = page(source,p,shape,box,areas,table,output,quantized,True,area,selection['collision'],wide,strict)
                    layers.update(extra)
                    ids.update(extra)
                    entry['near'] = dict(path=near.name, bytes=near.stat().st_size)
                if lod==0:
                    far = dest/('far-'+name)
                    with far.open('wb') as output:
                        distant,_,_ = page(source,p,shape,box,areas,table,output,quantized,False,area,selection['collision'],wide,strict,True)
                    entry['far'] = dict(path=far.name,bytes=far.stat().st_size,stats=distant)
                    entry['parent'] = f'cluster-{x//128}-{y//128}-{z//128}'
                if publish:
                    entry.update(stats=counts,signature=key,layers=sorted(ids),slots=sorted(buildings_used))
                pages.append(entry)
        if not pages:
            break
        result['levels'].append(dict(level=source.level, spacing=source.spacing, pages=pages, stats=stats, region_samples=int(np.count_nonzero(words>>8))))
        print('LOD',source.level,len(pages),'pages',dict(stats),flush=True)
        if lod==0:
            result['levels'][-1]['parents'] = brick.parents(pages,dest)
        if max(lengths) <= 16:
            break
    if not result['levels'] and 'size' not in result['fog']:
        raise ValueError('No visible surface or local fog')
    base_pages = result['levels'][0]['pages'] if result['levels'] else []
    result['probes'] = radiance.build(world,top_grid,top_words,offset,stride,table,info,dest,instances,lights,
                                       scene,prior,old,base_pages)
    print('Visibility',result['probes'],flush=True)
    result['layers'] = {i['index']:dict(i, rows=[table['rows'][j] for j in i['rows']])
                        for group in table['layers'] for i in group if i['index'] in layers}
    result['buildings'] = {i:table['buildings'][i] for i in sorted(slots)}
    result['content'] = overlays.signature(top_grid,top_words,settings)
    result['digest'] = sha256(json.dumps([selection,area,wide,strict,quantized,sorted(removed),resistance,detail,levels,result['content'],source_only],sort_keys=True).encode()).hexdigest()
    temp = index.parent/f'manifest.{os.getpid()}.tmp'
    temp.write_text(json.dumps(result,allow_nan=False), encoding='utf-8')
    if expected is not None and json.loads(index.read_text('utf8')).get('snapshot')!=expected:
        temp.unlink()
        raise ValueError('Concurrent publication, leaving newer version intact')
    temp.replace(index)
    return result


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--output', default='render-v4')
    parser.add_argument('--area', choices=['auto','surface','underground'],default='auto')
    parser.add_argument('--remove',type=lambda s:int(s,0),action='append',default=[],help='Fog removal ID, repeatable')
    parser.add_argument('--resistance',type=int,default=7,help='Static maximum Dangerous level, higher levels are Deadly')
    parser.add_argument('--strict',action='store_true',help='Use byte comparison path and emit tri32 records')
    parser.add_argument('--wide',action='store_true',help='Experimental 4x4x4 terrain weights')
    parser.add_argument('--quantized',action='store_true')
    parser.add_argument('--detail',action=argparse.BooleanOptionalAction,default=True)
    parser.add_argument('--collision',action='store_true',help='Compare collision mesh instead of shader displacement')
    parser.add_argument('--levels',type=int,choices=range(1,8),default=3)
    parser.add_argument('--edits',type=Path,help='JSON array of {at: [x,y,z], word: uint16} overlays in source sample coordinates')
    vegetation = parser.add_mutually_exclusive_group()
    vegetation.add_argument('--source-only',action='store_true',default=True,help='Use source terrain, structures and water (default)')
    vegetation.add_argument('--scatter',action='store_false',dest='source_only',help='Also estimate vegetation and local lamps from habitat and emission')
    parser.add_argument('--publish',action='store_true',help='Publish an immutable, watchable snapshot')
    parser.add_argument('--box',type=int,nargs=6)
    args = parser.parse_args()
    selection = json.loads((LOCAL/'region.json').read_text('utf-8'))
    if args.box:
        selection = {key:selection[key] for key in ['source','level','world','spacing']}
        selection.update(origin=args.box[:3], size=args.box[3:])
    selection['collision'] = args.collision
    changes = json.loads(args.edits.read_text('utf-8-sig')) if args.edits else []
    if not isinstance(changes,list):
        parser.error('Expected an array of edits')
    generate(selection, LOCAL/args.output, args.quantized, args.area, args.detail, args.levels,
             args.wide, args.strict, args.remove, args.resistance, changes, args.publish or bool(args.edits) or args.output=="render-v4",source_only=args.source_only)
