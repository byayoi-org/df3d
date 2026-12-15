"""Project submitted triangles into subcells. Keep apertures and a rain depth map."""
from struct import unpack
import numpy as np
from density import HALO
from medium import INNER


def crossings(tri,axis,pitch=2):
    """Ray/triangle intersections through the centres of the projected pixels."""
    u,v = (axis+1)%3,(axis+2)%3
    lo = np.ceil(tri.min(axis=1)[:,[u,v]]*pitch-.50001).astype(int)
    hi = np.floor(tri.max(axis=1)[:,[u,v]]*pitch-.49999).astype(int)
    origin,b,c = tri.transpose(1,0,2)
    b,c = b-origin,c-origin
    det = b[:,u]*c[:,v]-b[:,v]*c[:,u]
    size = np.maximum(0,hi-lo+1)
    counts = size.prod(axis=1)*(np.abs(det)>1e-8)
    ix = np.repeat(np.arange(len(tri)),counts)
    local = np.arange(len(ix))-np.repeat(counts.cumsum()-counts,counts)
    x = lo[ix,0]+local%size[ix,0]
    z = lo[ix,1]+local//size[ix,0]
    du,dv = (x+.5)/pitch-origin[ix,u],(z+.5)/pitch-origin[ix,v]
    s = (du*c[ix,v]-dv*c[ix,u])/det[ix]
    t = (dv*b[ix,u]-du*b[ix,v])/det[ix]
    valid = (s>=-1e-5)&(t>=-1e-5)&(s+t<=1.00001)
    i = ix[valid]
    w = np.stack([1-s-t,s,t],axis=1)[valid]
    return i,w,np.einsum('ij,ijk->ik',w,tri[i])


def appearance(p,n,ids,weights,table,tex):
    # Same expanded palette as the draw, including strict four-bit corner weights.
    rows = {layer['index']:layer for group in table['layers'] for layer in group}
    rgb = np.zeros_like(p)
    glow = np.zeros_like(p)
    total = np.zeros(len(p))
    for key in np.unique(ids[weights>0]):
        if key>=254:
            continue
        entry = rows[int(key)]
        i,k = np.nonzero((ids==key)&(weights>0))
        row = table['rows'][entry['rows'][0]]
        ch = row['channels']
        up = np.clip((np.abs(n[i,1])-.38)/.55,0,1)
        up = up*up*(3-2*up)
        if not entry['flags']&1:
            up[:] = 1
        elif not entry['flags']&6:
            up[:] = 0
        side = np.clip(abs(n[i,2])/np.maximum(.001,abs(n[i,0])+abs(n[i,2]))*
                       entry['front'][0]+entry['front'][1],0,1)
        for axes,frac in [([0,2],up),([2,1],(1-up)*(1-side)),([0,1],(1-up)*side)]:
            use = frac>.001
            if not use.any():
                continue
            a = i[use]
            uv = p[a][:,axes]*row['frequency']
            if axes[1]==1:
                uv[:,1]*=-1
            h = tex.sample(ch.get('height'),uv,.5)
            w = weights[a,k[use]]*frac[use]*np.maximum(.05,1+(h-.5)*entry['height'])
            metal = tex.sample(ch.get('metallic'),uv,0.)
            rgb[a] += tex.sample(ch.get('albedo'),uv,[.18]*3)*(w*(1-metal))[:,None]
            if ch.get('emissive'):
                glow[a] += tex.sample(ch['emissive'],uv,[0.]*3)*(w*row['intensity'])[:,None]
            total[a]+=w
    norm = np.maximum(1.e-5,total[:,None])
    return rgb/norm,glow/norm


def raster(pages,dest,origin,spacing,solid,table,tex):
    bits = np.zeros(solid.shape,'u1')
    normal = np.zeros((*solid.shape,3),'i1')
    color = np.zeros((*solid.shape,3),'u1')
    emission = np.zeros((*solid.shape,3),'u1')
    material = np.zeros(solid.shape,'u1')
    roof = np.full((solid.shape[0],solid.shape[2]),-1.,'f4')
    for page in pages:
        with (dest/page.get('near',page)['path']).open('rb') as f:
            for kind in (0,1):
                count,length = unpack('<II',f.read(8))
                if not count:
                    continue
                p,n = np.fromfile(f,'<f4',count*6).reshape(2,count,3)
                if kind:
                    ids = np.fromfile(f,'u1',count*4).reshape(count,4)[:,0]
                    rgb,glow = np.zeros_like(p),np.zeros_like(p)
                    for slot in np.unique(ids):
                        b = table['buildings'][slot]
                        face = np.where(n[:,1]>.5,0,np.where(n[:,1]<-.5,2,1))
                        for j,g in enumerate(b['gi']):
                            sel = (face==j)&(ids==slot)
                            rgb[sel] = np.array(g['color'])*(1-g['metallic'])
                            glow[sel] = np.array(g['emission'])*g['gain']
                    ids = ids+128
                else:
                    pal = np.fromfile(f,'u1',count*20).reshape(5,count,4)
                    uv = np.fromfile(f,'<f4',count*4).reshape(2,count,2)
                    ids = np.concatenate(pal[:3],axis=1)
                    weights = np.concatenate([*pal[3:],*(uv*255)],axis=1)
                    rgb,glow = appearance(p,n,ids,weights,table,tex)
                    ids = ids[np.arange(count),weights.argmax(axis=1)]
                faces = np.fromfile(f,'<u4',length).reshape(-1,3)
                local = (p.astype(float)-origin)/spacing+HALO
                for start in range(0,len(faces),32000):
                    f3 = faces[start:start+32000]
                    tri = local[f3]
                    for axis in (1,0,2):
                        ix,w,hits = crossings(tri,axis)
                        if not len(ix):
                            continue
                        verts = f3[ix]
                        def mix(channel):
                            return np.einsum('ij,ijk->ik',w,channel[verts])
                        ns = mix(n)
                        # Assign a face exactly on the grid to its solid side.
                        cells = np.floor((hits-ns*.015)*2).astype(int)
                        q = tuple((cells//2).T)
                        sub = ((cells&1)@[1,2,4]).astype('u1')
                        np.bitwise_or.at(bits,q,np.left_shift(np.uint8(1),sub))
                        normal[q] = np.rint(np.clip(ns,-1,1)*127)
                        color[q] = np.rint(np.clip(mix(rgb),0,1)*255)
                        emission[q] = np.rint(np.clip(mix(glow),0,4)*63)
                        material[q] = ids[verts[np.arange(len(w)),w.argmax(axis=1)]]
                        if axis==1:
                            _,_,top = crossings(tri,1,1)
                            np.maximum.at(roof,(top[:,0].astype(int),top[:,2].astype(int)),top[:,1]-HALO)
    roof = roof[HALO:-HALO,HALO:-HALO]
    (roof.T*spacing+origin[1]).astype('<f4').tofile(dest/'height.f32')
    return bits,normal,color,emission,material

