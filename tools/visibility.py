"""Rasterize instanced occluders and bound the dependency of cached first-hit probes."""
from hashlib import sha256
import numpy as np
from density import HALO
from worlds import LOCAL


def basis(angles):
    """Godot Basis.from_euler, default YXZ order."""
    sx,sy,sz = np.sin(angles).T
    cx,cy,cz = np.cos(angles).T
    return np.stack([cy*cz+sy*sx*sz, sy*sx*cz-cy*sz, sy*cx,
                     cx*sz, cx*cz, -sx,
                     cy*sx*sz-sy*cz, sy*sz+cy*sx*cz, cy*cx],axis=1).reshape(-1,3,3)


def samples(file,surface,pitch):
    file.seek(surface['offset'])
    n = surface['vertices']
    xyz = np.fromfile(file,'<f4',3*n).reshape(-1,3)
    file.seek(n*28,1)
    uv = np.fromfile(file,'<f4',2*n).reshape(-1,2)
    file.seek(n*4,1)
    tri = np.fromfile(file,'<u4',surface['indices']).reshape(-1,3)
    # Adaptive barycentric subdivision in model space. Thin sheets stay thin.
    vertices = np.column_stack((xyz,uv))
    edges = xyz[tri]-xyz[np.roll(tri,1,axis=1)]
    splits = np.ceil(np.linalg.norm(edges,axis=2).max(axis=1)/pitch).clip(1,64).astype(int)
    chunks = [vertices,vertices[tri].mean(axis=1)]
    for count in np.unique(splits[splits>1]):
        w = np.array([(i,j,count-i-j) for i in range(count+1) for j in range(count+1-i)
                      if max(i,j,count-i-j)<count],dtype='f4')/count
        chunks.append((w@vertices[tri[splits==count]]).reshape(-1,5))
    points = np.vstack(chunks)
    idx = np.unique(np.floor(points[:,:3]/pitch),axis=0,return_index=True)[1]
    return points[idx]


def rasterize(instances,world,start,shape,info,scene,texture_class,with_bits=False,fixtures_path=None):
    origin = np.asarray(world.record['origin'])+(start-HALO)*world.spacing
    bits = np.zeros(shape,'u1')
    colors = np.zeros((*shape,3),'u1')
    for trim,assets,path in [(True,scene,'scene.bin'),(False,info,'assets.bin')]:
        textures = texture_class(assets,path)
        with (LOCAL/path).open('rb') as file:
            for name,poses in instances.items():
                if (len(name)==32)!=trim or not poses or name in ('grass','meadow','pebbles','fern'):
                    continue
                transforms = np.asarray(poses,'f4')
                mats = basis(transforms[:,3:6])
                if transforms.shape[1]==7:
                    mats *= transforms[:,6,None,None]
                offsets = ((transforms[:,:3]-origin)/world.spacing).astype('f4')
                for s in assets['props'][name]['surfaces']:
                    points = samples(file,s,world.spacing*.25)
                    material = assets['surfaces'][s['material']]
                    albedo = textures.sample(material['channels'].get('albedo'),points[:,3:],[.2,.19,.17])
                    colors8 = np.rint(255*albedo).astype('u1')
                    chunk = max(1,500000//len(points))
                    for first in range(0,len(poses),chunk):
                        span = slice(first,first+chunk)
                        cells = (mats[span]@(points[:,:3].T/world.spacing)).transpose(0,2,1)
                        q = np.floor((cells+offsets[span,None])*2).astype('i4').reshape(-1,3)
                        keep = np.flatnonzero(np.all((q>=0)&(q<2*np.array(shape)),axis=1))
                        q = q[keep]
                        src = tuple((q//2).T)
                        sub = ((q&1)@[1,2,4]).astype('u1')
                        np.bitwise_or.at(bits,src,np.left_shift(np.uint8(1),sub))
                        colors[src] = colors8[keep%len(points)]
    if fixtures_path and fixtures_path.is_file():
        import fixtures,json
        fixtures.rasterize(json.loads(fixtures_path.read_text('utf8')),origin,world.spacing,bits,colors)
    # Partial cells attenuate rays without closing a whole window or door.
    coverage = np.array([round(i.bit_count()*255/8) for i in range(256)],'u1')[bits]
    return (coverage,colors,bits) if with_bits else (coverage,colors)


def clearance(blocked):
    """Hierarchical conservative step radius. Never use the meshing scalar as a distance."""
    dims = np.array(blocked.shape)
    result = np.zeros_like(blocked,'u1')
    current = blocked
    for width in (2,4,8,16,32):
        current = np.pad(current,[(0,n%2) for n in current.shape],constant_values=True)
        x,y,z = np.array(current.shape)//2
        current = current.reshape(x,2,y,2,z,2).any(axis=(1,3,5))
        padded = np.pad(current,1,constant_values=True)
        safe = ~np.lib.stride_tricks.sliding_window_view(padded,(3,3,3)).any(axis=(-3,-2,-1))
        if not safe.any():
            break
        region = np.repeat(np.repeat(np.repeat(safe,width,axis=0),width,axis=1),width,axis=2)
        result[region[tuple(slice(n) for n in dims)]] = width
    return result


BLOCK = 16


def changes(dest,prior,old,source_digest,lights,arrays):
    """Compare geometry, effective media, reflected color and the entire vertical sky path."""
    shape = (np.array(arrays[0].shape[:3])+BLOCK-1)//BLOCK
    checks = np.zeros(tuple(shape),'V16')
    for cell in np.ndindex(*shape):
        region = tuple(slice(i*BLOCK,(i+1)*BLOCK) for i in cell)
        digest = sha256()
        for array in arrays:
            digest.update(array[region].tobytes())
        checks[cell] = digest.digest()[:16]
    checks.tofile(dest/'lighting.blocks')
    if prior is None or old.get('probes',{}).get('digest')!=source_digest or not (prior/'lighting.blocks').exists():
        return None
    source = np.fromfile(prior/'lighting.blocks','V16')
    if checks.size!=source.size:
        return None
    dirty = np.argwhere(source.reshape(checks.shape)!=checks)
    return dirty


def affected(shape,blocks,stride,reach,lights,origin,spacing):
    """Expand by ray length, lamp radius and three Jacobi steps plus a solve apron."""
    if blocks is None:
        return np.ones(shape,bool),np.ones(shape,bool)
    marked = np.zeros(shape,bool)
    solve = np.zeros(shape,bool)
    boxes = [(q*BLOCK-HALO,(q+1)*BLOCK-HALO) for q in blocks]
    for lamp in lights:
        xyz = (np.asarray(lamp)-origin)/spacing
        boxes.append((xyz,xyz))
    for low,high in boxes:
        for mask,margin in [(marked,3),(solve,6)]:
            r = reach+int(np.ceil(8/spacing))+2+margin*stride
            lo = np.floor((low-r)/stride).astype(int).clip(0,shape)
            hi = (np.ceil((high+r)/stride).astype(int)+1).clip(0,shape)
            mask[tuple(slice(i,j) for i,j in zip(lo,hi))] = True
    return marked,solve
