"""Static water columns. Keep disconnected pools at different elevations separate."""
import numpy as np
from render_assets import span
from worlds import LOCAL


def columns(block):
    power = int(block[0])
    if power>4:
        raise ValueError('Invalid water resolution')
    side = 1<<power
    step = 16//side
    cursor = 1
    if power>=3:
        n = side*side//16
        mask = np.unpackbits(block[1:1+n].view('u1'),bitorder='little')
        cursor += n
    else:
        mask = np.ones(side*side,bool)
    for cell in np.flatnonzero(mask):
        n = int(block[cursor])
        cursor += 1
        for bottom,amount in block[cursor:cursor+2*n].reshape(-1,2):
            yield int(cell%side)*step,int(cell//side)*step,step,int(bottom),int(amount)/256.
        cursor += 2*n
    if cursor!=len(block):
        raise ValueError(f'Bad water payload {power}: {cursor}/{len(block)}')


def water_tiles(file, chunk):
    offset,length,size = chunk
    file.seek(offset)
    tiles = np.flatnonzero(np.unpackbits(np.fromfile(file,'u1',8*length),bitorder='little'))
    raw = file.read(size)
    start,n = span(raw,0,4)
    data,m = span(raw,16,2)
    offsets = np.append(np.frombuffer(raw,'<u4',n,start),m)
    field = np.frombuffer(raw,'<u2',m,data)
    if n!=len(tiles) or np.any(np.diff(offsets)<=0):
        raise ValueError('Bad water tile index')
    for idx,tile in enumerate(tiles):
        yield int(tile%32)*16,int(tile//32)*16,field[offsets[idx]:offsets[idx+1]]


def local_patch(cells,solid,touched,base,low,high,origin):
    # Only activate a connected local neighbourhood of water at an edited cell.
    # Original columns may start below the selection. Preserve their lower mass.
    domain = set()
    for point in touched:
        x,y,z = np.asarray(point)-base+low
        if not any(bottom-1<=y<=level+1 for i in range(x-1,x+2) for j in range(z-1,z+2)
                   for level,height in cells.get((i,j),()) for bottom in [level-height]):
            continue
        domain.update((i,j) for i in range(max(x-5,low[0]),min(x+6,high[0]))
                       for j in range(max(z-5,low[2]),min(z+6,high[2])))
    if not domain:
        return None
    columns=[]
    total=0.
    for i,j in sorted(domain):
        liquid = {}
        for level,height in cells.pop((i,j),[]):
            bottom = round(level-height)
            for y in range(bottom,int(np.ceil(level))):
                amount=min(1.,level-y)
                liquid[y] = liquid.get(y,0.)+amount
                total+=amount
        free = ~solid[i-low[0],:,j-low[2]]
        edges = np.flatnonzero(np.diff(np.r_[False,free,False])).reshape(-1,2)
        runs = (edges+low[1]).tolist()
        columns.append([int(i),int(j),runs,list(liquid.items())])
    if not total:
        return None
    return dict(columns=columns,volume=total*.125,pitch=.5,origin=origin.tolist())


def build(scene,guid,lo,extent,dest,changes=None):
    if guid not in scene['water']:
        return {}
    table = scene['water'][guid]
    origin = np.array(table['origin'])
    low = np.floor((lo-origin)*2).astype(int)
    high = np.ceil((lo+extent-origin)*2).astype(int)
    cells = {}
    with (LOCAL/'scene.bin').open('rb') as file:
        for key,chunk in table['chunks'].items():
            x = int(key)%table['size'][0]*512
            z = int(key)//table['size'][0]*512
            if x>=high[0] or z>=high[2] or x+512<=low[0] or z+512<=low[2]:
                continue
            for dx,dz,block in water_tiles(file,chunk):
                for u,v,step,y,h in columns(block):
                    if h<=0 or not low[1]<=y+h<high[1]:
                        continue
                    for i in range(max(low[0],x+dx+u),min(high[0],x+dx+u+step)):
                        for j in range(max(low[2],z+dz+v),min(high[2],z+dz+v+step)):
                            cells.setdefault((i,j),[]).append((y+h,h))
    if not cells:
        return {}
    patch = local_patch(cells,*changes,low,high,origin) if changes else None
    def adjacent(i,j,y):
        return next((a for a,_ in cells.get((i,j),()) if abs(a-y)<1),None)
    shore = {}
    for (i,j),stack in cells.items():
        for y,_ in stack:
            shore[i,j,y] = min((r for r in range(1,5)
                              if any(adjacent(i+u*r,j+v*r,y) is None for u,v in ((1,0),(-1,0),(0,1),(0,-1)))),default=5)
    vertices = []
    for (i,j),stack in cells.items():
        for level,depth in stack:
            for a,b in ((0,0),(1,0),(1,1),(0,1)):
                x,z = i+a,j+b
                neighbours = [adjacent(x+u,z+v,level) for u,v in ((-1,-1),(0,-1),(0,0),(-1,0))]
                wet = [h for h in neighbours if h is not None]
                h = sum(wet)/len(wet)
                q,r,s,t = (h if n is None else n for n in neighbours)
                vertices.append([*(origin+np.array([x,h,z])*.5),depth*.5,min(1.,(shore[i,j,level]-1+len(wet)/4)*.4),
                                 (q+t-r-s)*.5,(q+r-s-t)*.5])
    np.asarray(vertices,'<f4').tofile(dest/'water.bin')
    result = dict(quads=len(vertices)//4,path='water.bin',flow='surface-gradient')
    if patch:
        result['patch']=patch
    return result
