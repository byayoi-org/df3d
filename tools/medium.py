"""Keep material selection, static player state, and participating media independent."""
import numpy as np
from density import HALO
from region import World
import json
from worlds import INDEX
from worlds import LOCAL

GAMEPLAY, DECORATIVE = 0, 1
CLEAR, DANGEROUS, DEADLY = 0, 1, 2
INNER = (slice(HALO,-HALO),)*3


def area_words(raw, mapping, removed=()):
    rows = (raw & 255).astype('u1')
    lookup = np.zeros(256,'<u2')
    known = np.zeros(256,bool)
    known[0] = True
    for key,row in mapping.items():
        known[key] = True
        if row['kind']==GAMEPLAY and row['removal'] not in removed:
            lookup[key] = (row['level']+1) & 255
    if not known[rows].all():
        raise ValueError('Undefined fog mapping row')
    return (lookup[rows]<<8) | rows


def read_words(world, start, size, mapping, removed):
    if not mapping:
        return np.zeros(np.asarray(size)+2*HALO,'<u2')
    key = world.record['guid']+':fog'
    records = json.loads(INDEX.read_text('utf-8'))['records']
    if key not in records or world.level>=len(records[key]['levels']):
        return np.zeros(np.asarray(size)+2*HALO,'<u2')
    fog = World(key,world.level)
    if fog.spacing!=world.spacing or fog.record['origin']!=world.record['origin']:
        raise ValueError('Fog and terrain transforms differ')
    return area_words(fog.read(start,size),mapping,removed)


def medium_type(row, resistance):
    if row['kind']==DECORATIVE:
        return CLEAR
    if row['kind']!=GAMEPLAY:
        raise ValueError('Unknown fog type')
    return DANGEROUS if row['level']<=resistance else DEADLY


def shift_y(mask, delta):
    if not delta:
        return mask
    shifted = np.zeros_like(mask)
    if abs(delta)<mask.shape[1]:
        if delta>0:
            shifted[:,delta:] = mask[:,:-delta]
        else:
            shifted[:,:delta] = mask[:,-delta:]
    return shifted


def sample_model(file, model, points):
    """BC5 tiles are z slices, x fastest, with shared samples at 15-voxel intervals."""
    from PIL import Image
    xyz = points/16.0 - model['origin']
    size = np.array(model['size'])
    file.seek(model['index'])
    tiles = np.fromfile(file,'<u2',int(size.prod())).reshape(size,order='F')
    file.seek(model['ranges'])
    ranges = np.fromfile(file,'<u4',model['count'])
    loc = np.floor(xyz/15).astype(int)
    valid = np.all((loc>=0)&(loc<size)&(xyz>=model['bounds'][:3])&(xyz<model['bounds'][3:]),axis=1)
    result = np.zeros((len(points),2),'f4')
    result[:,1] = 1
    rows = np.flatnonzero(valid)
    codes = tiles[tuple(loc[valid].T)]
    hits = 0
    for code in np.unique(codes):
        if not code & 0x8000:
            continue
        tile = int(code & 0x7fff)
        if tile>=len(ranges):
            raise ValueError('Bad fog indirection')
        bounds = (int(ranges[tile])>>np.arange(0,30,5)) & 31
        if np.any(bounds[:3]>=bounds[3:]) or np.any(bounds[3:]>16):
            raise ValueError('Bad tile bounds')
        file.seek(model['data']+4096*tile)
        tex = Image.frombytes('RGB',(16,256),file.read(4096),'bcn',(5,'BC5'))
        tex = np.asarray(tex).reshape(16,16,16,3).transpose(2,1,0,3)[...,:2]/255.
        at = rows[codes==code]
        coord = xyz[at]-15*loc[at]
        base = np.floor(coord).astype(int)
        frac = coord-base
        result[at] = 0
        for corner in np.ndindex(2,2,2):
            tap = base+corner
            weight = np.where(corner,frac,1-frac).prod(axis=1)
            result[at] += tex[tuple(tap.T)] * weight[:,None]
        outside = np.any((coord<bounds[:3]-1)|(coord>=bounds[3:]),axis=1)
        result[at[outside],0] = 0
        hits += 1
    return result,hits


def volume(world, start, size, words, mapping, atmosphere, scene, dest, removed, resistance):
    raw = words[INNER] & 255
    ids,counts = np.unique(raw,return_counts=True)
    stats = dict(histogram=dict(zip(map(str,ids),map(int,counts))), media={},
                 active=int(np.count_nonzero(words[INNER]>>8)), with_halo=int(np.count_nonzero(words>>8)),
                 samples=words.size, resistance=resistance, removed=sorted(removed), tiles=0)
    stride = max(1,(max(size)+127)//128)
    samples = raw[::stride,::stride,::stride]
    field = np.zeros((*samples.shape,4),'f4')
    distance = np.full(samples.shape,255,'u1')
    for value in ids:
        if not value:
            continue
        row = mapping[int(value)]
        if row['removal'] in removed:
            continue
        kind = medium_type(row,resistance)
        medium = atmosphere['media'][kind]
        stats['media'][str(value)] = {**row,**medium,'medium':kind}
        dy = round(row['offset']/(world.spacing*stride))
        mask = shift_y(samples==value,dy)
        points = np.argwhere(mask)
        if not len(points):
            continue
        key = f"{row.get('resource')}:{row.get('part')}"
        model = scene['volumes'].get(key)
        opacity = np.ones(len(points),'f4')
        if not model:
            distance[mask] = 0
        if model:
            xyz = (start+(points-[0,dy,0])*stride+.5)*world.spacing+world.record['origin']
            with (LOCAL/'scene.bin').open('rb') as file:
                data,hits = sample_model(file,model,xyz)
            stats['tiles'] += hits
            # The fine mapping clips coarse model lobes. Keep a mapping fallback for missing tiles.
            if not hits:
                distance[mask] = 0
            if hits:
                opacity = data[:,0]
                distance[mask] = np.minimum(distance[mask],np.rint(data[:,1]*255))
        extinction = np.maximum(0.,opacity*medium['extinction']*medium['scale'])
        field[mask,3] += extinction
        field[mask,:3] += extinction[:,None]*np.clip(medium['color'],0,1)
    field[...,:3] /= np.maximum(.00001,field[...,3:])
    stats['distance_field'] = True
    stats['extinction_scale'] = float(max(1.,field[...,3].max()))
    field[...,3] /= stats['extinction_scale']
    field = np.rint(255*np.clip(field,0,1)).astype('u1')
    if field[...,3].any():
        stats.update(size=field.shape[:3], noise=max(r['noise'] for r in stats['media'].values()),
                     nonzero=int(np.count_nonzero(field[...,3])))
        (dest/'fog.rgba').write_bytes(field.transpose(2,1,0,3).tobytes())
        (dest/'fog-distance.r8').write_bytes(distance.transpose(2,1,0).tobytes())
    return stats
