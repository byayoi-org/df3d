"""Fine visibility and a sparse, directional first-hit reference for world lighting."""
from functools import lru_cache
import numpy as np
from PIL import Image
from density import HALO
from worlds import LOCAL
from bake import bake
from medium import INNER
from hashlib import sha256
from pathlib import Path
import visibility
import surface_field


def occupied(grid):
    mat = grid&255
    return np.where(mat>=128,(grid&0xf00)!=0,(mat!=0)&(grid>=32768))


def sky_view(mask):
    return np.logical_and.accumulate(~mask[:,::-1],axis=1)[:,::-1]


class Textures:
    def __init__(self,info,path='assets.bin'):
        self.path = path
        self.info = info['textures']

    @lru_cache(256)
    def mip(self,ref):
        meta = self.info[ref]
        level,mode = {146:(7,'RGBA'),141:(5,'RGB'),139:(4,'L'),132:(1,'RGBA'),131:(1,'RGBA')}[meta['format']]
        block = 16 if level in (5,7) else 8
        w,h,offset = meta['width'],meta['height'],meta['offset']
        while max(w,h)>64:
            offset += ((w+3)//4)*((h+3)//4)*block
            w,h = max(1,w//2),max(1,h//2)
        with (LOCAL/self.path).open('rb') as f:
            f.seek(offset)
            image = Image.frombytes(mode,(w,h),f.read(((w+3)//4)*((h+3)//4)*block),'bcn',level)
        colors = np.asarray(image,dtype='f4')/255
        if level in (1,7):
            colors = colors[...,:3]**2.2
        return colors

    def sample(self,ref,uv,default):
        if not ref:
            return np.broadcast_to(default,(len(uv),*np.shape(default)))
        tex = self.mip(ref)
        x,y = np.floor((uv%1)*tex.shape[1::-1]).astype(int).T
        return tex[y,x]


def hit_material(textures,table,ids,p,normal,under,props=None):
    face = 0 if normal[1]>.5 else 2 if normal[1]<-.5 else 1
    axis = abs(normal).argmax()
    axes = [[2,1],[0,2],[0,1]][axis]
    diffuse = np.zeros((len(p),3),'f4')
    emission = np.zeros_like(diffuse)
    normals = np.tile(normal,(len(p),1)).astype('f4')
    rows = table['rows']
    for kind in np.unique(ids):
        group = np.flatnonzero(ids==kind)
        if kind==255 and props is not None:
            diffuse[group] = props[group]/255.
            continue
        if kind>=128:
            building = table['buildings'][int(kind)-128]
            gi = building['gi'][face]
            parts = [(group,building['rows'][[1,0,2][face]],gi)]
        else:
            raw = np.zeros((len(group),8),'u1')
            raw[:,0] = kind
            layers,w = bake(normals[group],raw,under[group],table['layers'])
            best = layers[np.arange(len(group)),w.argmax(axis=1)]
            parts = [(group[best==layer['index']],rows[layer['rows'][0]],{}) for layer in table['layers'][kind]]
        for at,row,gi in parts:
            if not len(at):
                continue
            channels = row['channels']
            uv = p[at][:,axes]*gi.get('frequency',row['frequency'])
            if axis!=1:
                uv[:,1]*=-1
            color = textures.sample(gi.get('albedo') or channels.get('albedo'),uv,gi.get('color',[.18]*3))
            metal = textures.sample(channels.get('metallic'),uv,gi.get('metallic',0))
            glow = textures.sample(gi.get('emissive') or channels.get('emissive'),uv,gi.get('emission',[0]*3))
            xy = textures.sample(channels.get('normal'),uv,[.5,.5])[:,:2]*2-1
            normals[at] *= np.sqrt(np.maximum(.001,1-(xy**2).sum(axis=1)))[:,None]
            normals[np.ix_(at,axes)] += xy*[1,-1]
            diffuse[at] = color*(1-metal[:,None])
            emission[at] = glow*gi.get('gain',max(row['intensity'],row['gi']))
    return diffuse,emission,normals


def trace(mask, points, direction, limit, faces=False):
    """Supercover DDA for axial and diagonal unit rays, including every tied face."""
    indices = np.arange(len(points))
    distance = np.zeros(len(points),'u1')
    hit = points.copy()
    axis_hit = np.zeros(len(points),'u1')
    delta = np.asarray(direction)
    axes = np.flatnonzero(delta)
    # For ties visit each face before advancing into the diagonal cell.
    moves = [(np.eye(3,dtype=int)[a]*delta[a],a) for a in axes]
    if len(axes)>1:
        moves.append((delta,axes[0]))
    size = np.array(mask.shape)
    for step in range(1,limit+1):
        if not len(indices):
            break
        for shift,axis in moves:
            q = points[indices]+delta*(step-1)+shift
            ok = np.all((q>=0)&(q<size),axis=1)
            block = np.zeros(len(q),bool)
            block[ok] = mask[tuple(q[ok].T)]
            target = indices[block]
            distance[target] = step
            hit[target] = q[block]
            axis_hit[target] = axis
            indices = indices[~block & (ok if len(axes)==1 or np.array_equal(shift,delta) else True)]
    return (distance,hit,axis_hit) if faces else (distance,hit)


def write_volume(dest,name,array,fmt):
    with np.errstate(over='raise',invalid='raise'):
        array.swapaxes(0,2).astype(fmt).tofile(dest/name)


def build(world,grid,words,start,stride,table,info,dest,instances,lights,scene,prior=None,old=None,pages=()):
    old = old or {}
    solid = occupied(grid)
    sample = (slice(None,None,stride),)*3
    fine = solid[INNER]
    coarse = fine[sample]
    check = sky_view(fine)[sample]
    misses = sky_view(coarse)&~check
    cover,colors,props = visibility.rasterize(instances,world,start,solid.shape,info,scene,Textures,True,dest/"fixtures.json")
    textures = Textures(info)
    field = surface_field.raster(pages,dest,start*world.spacing+world.record['origin'],
                                 world.spacing,solid,table,textures)
    bits,normals,paint,emission,kinds = field
    # Keep geometric column measurements separate from rain shelter by props.
    rain = np.fromfile(dest/'height.f32','<f4').reshape(fine.shape[2],fine.shape[0])
    x,y,z = np.nonzero(props[INNER])
    top = np.where((props[INNER][x,y,z]&0xcc)!=0,1.,.5)
    np.maximum.at(rain,(z,x),world.record['origin'][1]+(start[1]+y+top)*world.spacing)
    rain.astype('<f4').tofile(dest/'shelter.f32')
    boundary = bits!=0
    paint[(props!=0)&~boundary] = colors[(props!=0)&~boundary]
    bits[solid&~boundary]=255
    bits |= props
    packed = np.empty((*fine.shape,4),'u1')
    packed[...,:3] = paint[INNER]
    packed[...,3] = bits[INNER]
    write_volume(dest,'surface.rgba',packed,'u1')
    packed[...,:3] = normals[INNER].astype(int)+128
    packed[...,3] = kinds[INNER]
    write_volume(dest,'surface-normal.rgba',packed,'u1')
    del packed
    cache = np.empty((*fine.shape,4),'u1')
    cache[...,0] = fine*255
    mat = (grid&255).astype('u1')
    mat[~solid & (cover>0)] = 255
    solid |= cover>=128
    # A hit in the fine field only closes the occupied octant. Retain source
    # material IDs separately from the draw layer so foliage stays identifiable.
    solid |= boundary
    mat[(mat==0)&boundary]=1
    mat[(mat==0)&(props!=0)]=255
    visible = sky_view(solid)
    cache[...,1] = visible[INNER]*255
    cache[...,2] = cover[INNER]
    medium = (words>>8)!=0
    # High bit is active medium. Low bits bound the empty segment before the next sample.
    clearance = visibility.clearance(solid|(cover>0)|medium)
    cache[...,3] = (medium[INNER].astype('u1')<<7)|clearance[INNER]
    write_volume(dest,'visibility.rgba',cache,'u1')
    version = sha256(b''.join(Path(__file__).with_name(f).read_bytes() for f in
                    ('radiance.py','surface_field.py','visibility.py','bake.py','render_tables.py'))).hexdigest()
    dirty = visibility.changes(dest,prior,old,version,lights,(grid,medium,visible,cover,colors,bits,normals,paint,emission,kinds))
    changed_lights = set(map(tuple,lights))^set(map(tuple,old.get('lights',[])))
    def solve(pitch,near):
        open_cells = ~solid[INNER][(slice(None,None,pitch),)*3]
        active = open_cells.copy()
        if near:
            # Populate only near wall/air boundaries. Each probe has a finer visibility ray.
            mixed = np.zeros_like(active)
            for axis in range(3):
                for delta in (-pitch,-1,1,pitch):
                    slices = list(INNER)
                    slices[axis] = slice(HALO+delta,solid.shape[axis]-HALO+delta)
                    if abs(delta)<=HALO:
                        mixed |= solid[tuple(slices)][::pitch,::pitch,::pitch]
            active &= mixed
        return solve_grid(world,start,solid,cover,visible,mat,words,textures,table,lights,
                          dest,pitch,active,'near-' if near else '',colors,prior,dirty,changed_lights,field)
    result = solve(stride,False)
    result.update(version=version,packed_visibility=True,surface=True,subcells=int(boundary.sum()),prop_cells=int((cover>0).sum()),
                  accelerated=int((clearance>0).sum()),changed_blocks=None if dirty is None else len(dirty),
                  fine=dict(size=fine.shape,stride=world.spacing),corrected=int(misses.sum()),
                  columns=int(misses.any(axis=1).sum()),open=int(check.sum()),near=solve(stride//2,True))
    return result


def solve_grid(world,start,solid,cover,visible,mat,words,textures,table,lights,dest,stride,active,prefix,colors,prior,dirty,changed_lights,field):
    reach = min(64,max(6,stride*4))
    marked,solve = visibility.affected(active.shape,dirty,stride,reach,changed_lights,
                                        start*world.spacing+world.record['origin'],world.spacing)
    positions = np.argwhere(active & solve)
    points = positions*stride+HALO
    shape = (*active.shape,4)
    ambient = np.zeros(shape,'f4')
    glow = np.zeros_like(ambient)
    directional = np.zeros_like(ambient)
    ambient[...,3] = active
    rays = np.array([[1,0,0],[0,1,0],[0,0,1],[1,1,0],[0,1,1],[1,0,1],[1,-1,0],[0,-1,1],[1,0,-1]])
    rays = np.vstack((rays,-rays))
    distances = np.zeros((*active.shape,6),'u1')
    kinds = np.zeros_like(distances)
    connected = []
    detail = None
    if prefix:
        # x is the low bit of each subcell address, y the next, z the high bit.
        shape3 = np.array(solid.shape)
        octants = np.unpackbits(field[0][...,None],axis=-1,bitorder='little')
        detail = octants.reshape(*shape3,2,2,2).transpose(0,5,1,4,2,3).reshape(tuple(shape3*2))
        del octants
    for d,ray in enumerate(rays):
        if detail is None:
            steps,hits,axes = trace(solid,points,ray,reach,True)
            distance_cells = steps.astype(float)-.5
        else:
            # Probe centres sit on the boundary of two subcells.
            sub = points*2+(ray<=0)
            ticks,hits,axes = trace(detail,sub,ray,reach*2,True)
            hits //= 2
            steps = (ticks+1)//2
            distance_cells = (ticks.astype(float)-1)*.5
        if np.count_nonzero(ray)==1:
            axis = abs(ray).argmax()
            channel = axis*2+int(ray[axis]<0)
            distances[tuple(positions.T)+(channel,)] = np.where(steps,steps,255)
            kinds[tuple(positions.T)+(channel,)] = np.where(steps,mat[tuple(hits.T)],0)
            path = ((steps==0)|(steps>stride))
            connected.append((axis,ray[axis],positions[path]))
        where = steps>0
        if not where.any():
            continue
        at = tuple(positions[where].T)
        ix = hits[where]
        open_side = points[where]+np.maximum(0,np.floor(distance_cells[where,None]-.001)).astype(int)*ray
        p = (points[where]+distance_cells[where,None]*ray-HALO+start+.5)*world.spacing+world.record['origin']
        diffuse,emissive,n = (np.empty((len(p),3),'f4') for _ in range(3))
        for axis in np.flatnonzero(ray):
            group = axes[where]==axis
            if not group.any():
                continue
            index = tuple(ix[group].T)
            normal = -np.eye(3)[axis]*ray[axis]
            diffuse[group],emissive[group],n[group] = hit_material(textures,table,mat[index],p[group],normal,
                                                                   words[index]>255,colors[index])
        q = tuple(ix.T)
        _,normals,paint,emission,surface_ids = field
        on_face = surface_ids[q]!=0
        diffuse[on_face] = paint[q][on_face]/255.
        emissive[on_face] = emission[q][on_face]/63.
        n[on_face] = normals[q][on_face]/127.
        sky = visible[tuple(open_side.T)].astype('f4')
        fog = (words[tuple(open_side.T)]>>8)>0
        falloff = np.exp(-distance_cells[where]*np.linalg.norm(ray)*world.spacing*(.14+.18*fog))/len(rays)
        falloff *= 1-.5*(cover[tuple(open_side.T)]/255.)
        bounce = diffuse*falloff[:,None]
        ambient[at+(slice(3),)] += bounce*sky[:,None]
        glow[at+(slice(3),)] += emissive*falloff[:,None]
        for lamp in lights:
            vector = np.asarray(lamp)-p
            distance = np.linalg.norm(vector,axis=1)
            local = np.flatnonzero(distance<8.)
            if not len(local):
                continue
            xyz = open_side[local]
            end = (np.asarray(lamp)-world.record['origin'])/world.spacing-start+HALO
            clear = np.ones(len(local),bool)
            for t in np.arange(.5,8/world.spacing*2,1.):
                ratio = np.minimum(1.,t*world.spacing*.5/np.maximum(.001,distance[local]))
                q = ((xyz+.5)*(1-ratio[:,None])+end*ratio[:,None])
                subs = np.floor(q*2).astype(int)
                bit = ((subs&1)@[1,2,4]).astype('u1')
                mask = field[0][tuple(np.clip(subs//2,0,np.array(solid.shape)-1).T)]
                clear &= ((mask>>bit)&1)==0
                if not clear.any() or np.all(ratio==1):
                    break
            weight = np.maximum(0,(vector[local]*n[local]).sum(axis=1))/(distance[local]+.01)
            glow[tuple(positions[where][local].T)+(slice(3),)] += (bounce[local]*[1,.42,.13]*
                (3.2*clear*weight*np.square(1-distance[local]/8))[:,None])
        directional[at+(slice(3),)] += n*(bounce.mean(axis=1)*sky)[:,None]
        directional[at+(3,)] += falloff
    # Diffuse exchange requires an unobstructed fine path between both endpoints.
    sources = (ambient,glow)
    for _ in range(3):
        out = [x.copy() for x in sources]
        for axis,sign,pos in connected:
            pos = pos[(pos[:,axis]+sign>=0)&(pos[:,axis]+sign<active.shape[axis])]
            other = pos.copy()
            other[:,axis]+=sign
            for rgb,buf in zip((ambient,glow),out):
                a = tuple(pos.T)+(slice(3),)
                buf[a] += rgb[tuple(other.T)+(slice(3),)]*(.62/6.)
        ambient,glow = out
    hits = np.concatenate([distances,kinds],axis=3)
    # Pack the six directional distances into two exactly representable half floats.
    # A zero component denotes a solid/inactive sample. Seven means at least seven cells.
    for buf,offset in ((glow,0),(directional,1)):
        buf[...,3] = np.minimum(distances[...,offset::2],7).astype('u2') @ np.array([1,8,64],'u2')
    for name,data,fmt in [('bounce.rgba16',ambient,'<f2'),('glow.rgba16',glow,'<f2'),
                          ('direction.rgba16',directional,'<f2'),('hits.bin',hits,'u1')]:
        if dirty is not None and not marked.all():
            prev = np.memmap(prior/(prefix+name),fmt,mode='r',
                             shape=(*active.shape[::-1],data.shape[3])).swapaxes(0,2)
            data[~marked] = prev[~marked]
        write_volume(dest,prefix+name,data,fmt)
    kinds = hits[...,6:]
    return dict(size=active.shape,stride=stride*world.spacing,samples=int(active.sum()),rays=len(rays),reach=reach,
                traced=len(positions),invalidated=int(marked.sum()),reused=int((active&~marked).sum()),
                prop_hits=int((kinds==255).sum()),hits=int(np.count_nonzero(kinds)))
