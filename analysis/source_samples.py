"""Independent checks using only unmodified native cells in the selected world."""
import json
import sys
from pathlib import Path
from collections import Counter
from hashlib import sha256
import numpy as np

sys.path.insert(0,str(Path(__file__).resolve().parents[1]/'tools'))
from bake import bake,buildings,pack_triangles
from density import HALO,evaluate
from medium import INNER,read_words
from radiance import occupied,sky_view
from region import World
from render_tables import decode
from scene_assets import load
from worlds import LOCAL


def samples(manifest):
    selection = manifest['selection']
    world = World(selection['world'],selection['level'])
    origin = np.array(selection['origin'])
    size = np.array(selection['size'])
    grid = world.read(origin,size)
    info = json.loads((LOCAL/'library.json').read_text('utf8'))
    scene = load(info['worlds'])
    tables = decode(info,world.record['guid'])
    words = read_words(world,origin,size,tables['fog'],())
    solid = occupied(grid)[INNER]
    sample = (slice(None,None,4),)*3
    misses = sky_view(solid[sample])&~sky_view(solid)[sample]
    roofs = {}
    for slot in (73,76):
        real = grid[INNER]
        cells = np.argwhere(((real&255)==slot+128)&((real&0xf00)>0))
        lo = cells.min(axis=0)
        hi = cells.max(axis=0)+1
        block = grid[tuple(slice(a,b+2*HALO) for a,b in zip(lo,hi))]
        groups = {}
        for state in (False,True):
            selected = cells[(real[tuple(cells.T)]>=32768)==state]
            stats = Counter()
            for points,n,attrs,idx in buildings(block,slots=scene['slots']):
                tri = idx.reshape(-1,3)
                first = tri[:,0]
                chosen = (attrs[first,0]==slot)&((attrs[first,3]>=8)==state)
                tri = tri[chosen]
                if not len(tri):
                    continue
                a,b,c = points[tri].transpose(1,0,2)
                normals = n[tri[:,0]]
                stats.update(triangles=len(tri),sloping=int(((normals[:,1]>.01)&(normals[:,1]<.999)).sum()),
                             bad_faces=int(((np.cross(c-a,b-a)*normals).sum(axis=1)<=0).sum()))
            if stats['bad_faces']:
                raise ValueError('Inverted building geometry')
            groups['broken' if state else 'whole'] = dict(stats,cells=len(selected),
                examples=(selected[:3]+origin).tolist())
        roofs[slot] = groups
    # Recompute raw material-86 inputs for the original level, including page halos.
    totals = Counter()
    records = sha256()
    for page in manifest['levels'][0]['pages']:
        local = np.array(list(map(int,page['path'][:-4].split('-')[1:])))
        extent = np.minimum(size-local,64)
        region = tuple(slice(a,a+b+2*HALO) for a,b in zip(local,extent))
        p,n,f,r = evaluate(grid[region],'terrain',words[region])
        if not len(f):
            continue
        ids,w = bake(n,r,r[:,7]>0,tables['layers'],strict=True)
        rows = r[:,0]==86
        totals.update(material_86=int(rows.sum()),downward=int((rows&(n[:,1]<-.5)).sum()),
                      slopes=int((rows&(abs(n[:,1])>.05)&(abs(n[:,1])<.95)).sum()),
                      mixed=int((rows&(r[:,3:5].sum(axis=1)>0)).sum()))
        for k in range(159,165):
            totals['layer_'+str(k)] += int(np.count_nonzero(ids[rows]==k))
        payload = pack_triangles(ids,w,f)
        records.update(payload.tobytes())
        # Separate byte encoder. Use all triangles from original positions and source layers.
        expected = np.zeros_like(payload)
        expected[:,:12] = 255
        for k in range(224):
            if not np.any(ids==k):
                continue
            freq = np.where(ids==k,w,0).sum(axis=1)[f]
            present = (ids==k).any(axis=1)[f].any(axis=1)
            sel = np.flatnonzero(present)
            j = expected[sel,30].astype(int)
            expected[sel,j] = k
            for corner in range(3):
                nibble = ((freq[sel,corner]*15+127)//255).astype('u1')
                expected[sel,12+6*corner+j//2] |= nibble << (4*(j%2)).astype('u1')
            expected[sel,30]+=1
        if not np.array_equal(payload,expected):
            raise ValueError('Strict 32-byte record mismatch: '+page['path'])
        totals['triangles_checked']+=len(f)
        points = (p+origin+local)*world.spacing+world.record['origin']
        displacement = world.displace(points,n,r)-points
        totals['collision_displaced']+=int((np.linalg.norm(displacement,axis=1)>.00001).sum())
    # A second natural exposure of the same material in the active fog. The main
    # selection cannot exercise the three Underworld layers.
    other = [9552,1568,9312]
    fog_region = world.read(other,[96]*3)
    fog = read_words(world,other,[96]*3,tables['fog'],())
    p,n,f,r = evaluate(fog_region,'terrain',fog)
    ids,w = bake(n,r,r[:,7]>0,tables['layers'],strict=True)
    sample = dict(origin=other,size=[96]*3,raw_sha256=sha256(fog_region.tobytes()).hexdigest(),
                  mask_sha256=sha256(fog.tobytes()).hexdigest(),layers={})
    for k in range(162,165):
        row,col = np.nonzero(ids==k)
        if not len(row) or not np.all(r[row,7]>0):
            raise ValueError('Missing natural Underworld samples')
        i = row[0]
        sample['layers'][k] = dict(count=len(row),sample_position=(p[i]+other).tolist(),
                                   normal=n[i].tolist(),raw=r[i].tolist(),ids=ids[i].tolist(),weights=w[i].tolist())
    return dict(fog_material=sample,grid_sha256=sha256(grid.tobytes()).hexdigest(),fog_sha256=sha256(words.tobytes()).hexdigest(),
                raw_misses=int(misses.sum()),columns=int(misses.any(axis=1).sum()),roofs=roofs,
                material=dict(totals),packed_sha256=records.hexdigest())


if __name__=='__main__':
    data = json.loads((LOCAL/'render-source/manifest.json').read_text('utf8'))
    if not data['source_only'] or data['edits'] or data['fog']['removed']:
        raise ValueError('Expected source-only selection')
    print(json.dumps(samples(data),indent=2))
