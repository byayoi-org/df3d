"""Static, reproducible habitat sampling. Positions are in world space."""
from collections import defaultdict
import numpy as np
from architecture import hashes
from medium import INNER
from density import HALO
from radiance import occupied


def populate(grid,words,world,start,table,water,dest):
    solid = occupied(grid)[INNER]
    mat = grid[INNER]&255
    height = np.max(np.where(solid,np.arange(solid.shape[1])[None,:,None],-1),axis=1)
    shore = np.full(height.shape,-np.inf)
    origin = np.array(world.record['origin'])
    if water:
        points = np.fromfile(dest/water['path'],'<f4').reshape(-1,4,7).mean(axis=1)[:,:3]
        coords = np.floor((points-origin)/world.spacing-start).astype(int)
        x,z = np.clip(coords[:,[0,2]],0,np.array(height.shape)-1).T
        np.maximum.at(shore,(x,z),coords[:,1])
    result = defaultdict(list)
    lights = []
    for m in np.unique(mat):
        if not m or m>=128 or len(lights)>=16:
            continue
        layer = next((s for s in table['layers'][m] if s['mask']&4 or not s['mask']&28),None)
        if not layer:
            continue
        row = table['rows'][layer['rows'][0]]
        if row['channels'].get('emissive') and (row['intensity'] or row['gi']):
            exposed = np.argwhere((mat==m)&solid&~occupied(grid[HALO:-HALO,HALO+1:-HALO+1,HALO:-HALO]))
            for loc in exposed:
                point = (loc+start+[.5,1.6,.5])*world.spacing+origin
                if all(np.linalg.norm(point-v)>5 for v in lights):
                    lights.append(point)
                if len(lights)>=16:
                    break
    if min(height.shape)<2:
        return result,[p.tolist() for p in lights]
    # Include ledges under overhangs. Require headroom and support on three sides.
    exposed = solid[:,:-3] & ~solid[:,1:-2] & ~solid[:,2:-1] & ~solid[:,3:]
    support = sum(np.roll(solid[:,:-3],d,axis).astype('u1') for axis in (0,2) for d in (-1,1))
    x,y,z = np.where(exposed & (support>=3))
    keep = y>shore[x,z]
    x,y,z = x[keep],y[keep],z[keep]
    pos = np.column_stack([x,y,z])
    seed = hashes(pos+start)
    for i,kind in enumerate(mat[x,y,z]):
        if kind>=128 or not kind or words[INNER][x[i],y[i],z[i]]>>8:
            continue
        layer = next((s for s in table['layers'][kind] if s['mask']&4 or not s['mask']&28),None)
        if not layer or not layer['flags']&32:
            continue
        name = table['rows'][layer['rows'][0]]['name'].lower()
        wet = 'wetland' in name or np.isfinite(shore[x[i],z[i]])
        bucket = seed[i]%10000
        if 'grass' in name or 'soil' in name or 'moss' in name:
            if bucket<14:
                model = ('broadleaf' if wet else 'pine') if height[x[i],z[i]]==y[i] else 'fern'
            elif bucket<90:
                model = 'fern' if wet else 'shrub'
            elif bucket<(820 if wet else 500):
                model = 'grass' if seed[i]&1 else 'meadow'
            else:
                continue
        elif bucket<22 and ('stone' in name or 'debris' in name):
            model = 'boulder' if bucket<3 else 'pebbles'
        else:
            continue
        point = (pos[i]+start+[.5,.92,.5])*world.spacing+origin
        result[model].append([*point,0.0,float((seed[i]>>12)%628)*.01,0.0])
    return result,[p.tolist() for p in lights]
