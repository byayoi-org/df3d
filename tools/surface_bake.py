"""Component-local projection cages. UV0 follows grain, UV1 is the unique bake chart."""
import numpy as np
from mathutils import Vector

SIDE = 512


def unit(x):
    return x/np.maximum(1.e-10, np.linalg.norm(x, axis=-1, keepdims=True))


def tangent_space(geom):
    p, n, uv, cut, col, parts, faces = geom
    edge = p[faces[:, 1:]]-p[faces[:, :1]]
    face = unit(np.cross(edge[:, 1], edge[:, 0]))
    d = uv[faces[:, 1:]]-uv[faces[:, :1]]
    det = d[:, 0, 0]*d[:, 1, 1]-d[:, 0, 1]*d[:, 1, 0]
    u = unit((edge[:, 0]*d[:, 1, 1:]-edge[:, 1]*d[:, 0, 1:])*np.sign(det[:, None]))
    v = unit((edge[:, 1]*d[:, 0, :1]-edge[:, 0]*d[:, 1, :1])*np.sign(det[:, None]))
    # Split mirror seams and projections even on continuous sculpted surfaces.
    axis = abs(face).argmax(1)
    side = (face[np.arange(len(face)),axis]<0).astype(int)
    charts = (2*axis+side)*2+(det<0)
    key = faces.ravel()*16+charts.repeat(3)
    unique, reverse = np.unique(key,return_inverse=True)
    ids = unique//16
    faces = reverse.reshape(-1,3)
    p,n,uv,cut,col,parts = (x[ids] for x in geom[:-1])
    t = np.zeros_like(p)
    b = np.zeros_like(p)
    for i in range(3):
        np.add.at(t,faces[:,i],u)
        np.add.at(b,faces[:,i],v)
    t -= n*(n*t).sum(1,keepdims=True)
    missing = (t*t).sum(1)<1.e-9
    t[missing] = np.cross(n[missing],np.eye(3)[abs(n[missing]).argmin(1)])
    t = unit(t)
    w = np.where((np.cross(n,t)*b).sum(1)<0,-1.,1.)
    return (p,n,uv,cut,col,parts,faces), np.column_stack([t,w]), unique%16


def unwrap(p, parts, labels, faces):
    # Pack planar islands by physical area. Disconnected surfaces in a part
    # cannot project on one another (e.g. the two sides of a turned lip).
    parent = list(range(len(p)))
    def root(i):
        while parent[i]!=i:
            parent[i] = parent[parent[i]]
            i = parent[i]
        return i
    for a,b,c in faces.tolist():
        a = root(a)
        parent[root(b)] = a
        parent[root(c)] = a
    _,island = np.unique([root(i) for i in range(len(p))],return_inverse=True)
    axis = labels//4
    j = np.arange(len(p))
    plane = np.column_stack((p[j,(axis+1)%3],p[j,(axis+2)%3]))
    lo = np.full((island.max()+1,2),np.inf)
    hi = -lo.copy()
    np.minimum.at(lo,island,plane)
    np.maximum.at(hi,island,plane)
    plane -= lo[island]
    extent = hi-lo
    # Give a long narrow fitting the long side of its shelf.
    flip = extent[:,1]>extent[:,0]
    plane[flip[island]] = plane[flip[island],::-1]
    extent[flip] = extent[flip,::-1]
    order = (-extent[:,1]).argsort()
    def pack(scale):
        dims = np.maximum(2,np.ceil(extent*scale).astype(int)+1)+4
        x=y=row=0
        origin = np.empty_like(dims)
        for i in order:
            w,h = dims[i]
            if x+w>SIDE:
                y+=row
                x=row=0
            if y+h>SIDE or w>SIDE:
                return None
            origin[i] = x+2,y+2
            x+=w
            row=max(h,row)
        return origin
    low,high = 0.,1024.
    for _ in range(15):
        mid = (low+high)*.5
        if pack(mid) is None:
            high = mid
        else:
            low = mid
    origin = pack(low)
    if origin is None:
        raise ValueError('too many disconnected islands for a bake page')
    return (plane*low+origin[island]+.5)/SIDE


def machining(name, uv, colors, part, footprint):
    # Author the high-frequency relief in physical coordinates on the
    # workpiece. The cage then projects it to the unique chart at texel centres.
    u,v = uv.T*3.2
    phase = np.remainder(part*1.6180339887,1.)*.23
    finish = colors[:,3]
    metal = finish==153
    stone = (finish==102) | ((finish==0) & ('_carved' in name or 'masonry' in name))
    wood = ((finish==0)|(finish==51)) & ~stone
    cloth = finish==204
    if name in ('hand_cage','face_cage','figure_cloak','mantle_cage'):
        wood[:] = False
        cloth[:] = name in ('figure_cloak','mantle_cage')
    # Profiles are signed heights in metres, with a widened integration
    # footprint on small islands. Material IDs never bleed between components.
    def relief(x,y):
        def cut(distance,radius,depth):
            w = np.maximum(radius,footprint*.57)
            return depth*radius/w*np.exp(-np.square(distance/w))
        def period(a, pitch):
            return np.remainder(a+pitch*.5,pitch)-pitch*.5
        groove = period(y+phase+.00135*np.sin(23*x+phase*71),.038)
        chip = cut(groove,.0017,.00089)*np.clip(np.sin(17*x+phase*51)*2,0,1)
        split = period(y+.012*np.sin(x*11)+.004*np.sin(35*x+phase*16)+.0011*np.sin(x*177)+phase,.391)
        fissure = cut(split,.0028,.0023)*np.clip(np.sin(8*x+phase*35)+.5,0,1)
        # Raised rosettes and their recessed perimeter are stamped on metal.
        a,b = period(x+phase,.048),period(y,.048)
        radius = np.hypot(a,b)
        line = radius-.011-.0014*np.cos(6*np.arctan2(b,a))
        stamp = cut(radius,.006,.0013)-cut(line,.0015,.00078)
        stitch = cut(period(y+phase,.114),.002,.00066)*np.clip(np.cos(x*396)+.56,0,1)
        return wood*(-chip)+stone*(-fissure-.23*chip)+metal*stamp+cloth*stitch
    e = np.maximum(.00043,footprint*.32)
    base = relief(u,v)
    l,r = relief(u-e,v),relief(u+e,v)
    b,t = relief(u,v-e),relief(u,v+e)
    slopes = np.column_stack(((l-r)/(2*e),(b-t)/(2*e)))
    return slopes,np.minimum(1.,abs(l+r+b+t-4*base)/e),np.maximum(0.,-base*58.)


def texels(name,geom, tangent, labels, high, tree):
    p,n,uv,_,colors,parts,tri = geom
    chart = unwrap(p,parts,labels,tri)
    hp,hn,_,_,_,hparts,ht = high
    normals = unit(hn[ht].sum(1))
    owners = hparts[ht[:,0]]
    masks = np.zeros((SIDE,SIDE,5),'u1')
    masks[:] = 128,128,0,255,255
    assigned = np.zeros((SIDE,SIDE),bool)
    # Rasterize texel centres including the interior of large triangles.
    coord = chart[tri]*SIDE-.5
    a,b,c = coord.transpose(1,0,2)
    low = np.ceil(coord.min(1)-.0001).astype(int)
    hi = np.floor(coord.max(1)+.0001).astype(int)
    dims = np.maximum(hi-low+1,0)
    size = dims.prod(1)
    ids = np.repeat(np.arange(len(tri)),size)
    linear = np.arange(len(ids))-(size.cumsum()-size)[ids]
    xy = low[ids]+np.column_stack([linear%dims[ids,0],linear//dims[ids,0]])
    def cross(u,v):
        return u[:,0]*v[:,1]-u[:,1]*v[:,0]
    det = cross(b-a,c-a)[ids]
    valid = abs(det)>1.e-8
    det[~valid] = 1.
    frac = xy-a[ids]
    u = cross(frac,(c-a)[ids])/det
    v = cross((b-a)[ids],frac)/det
    inside = valid & (u>=-.00001) & (v>=-.00001) & (u+v<=1.00001)
    f = tri[ids[inside]]
    weights = np.stack([1-u-v,u,v],axis=1)[inside]
    def mix(src):
        return np.einsum('ij,ijk->ik',weights,src[f])
    positions, ns, ts = mix(p),unit(mix(n)),unit(mix(tangent[:,:3]))
    bs = np.cross(ns,ts)*tangent[f[:,0],3:4]
    corners = p[f]
    physical = np.linalg.norm(np.cross(corners[:,1]-corners[:,0],corners[:,2]-corners[:,0]),axis=1)
    footprint = np.sqrt(physical/np.maximum(1.e-8,np.abs(det[inside])))
    slope,edge,stain = machining(name,mix(uv),colors[f[:,0]],parts[f[:,0]],footprint)
    dirs = ((.485,.57,.663),(-.61,.42,.67),(.26,-.68,.686),(-.46,-.62,.636))
    for k,((x,y),at,normal,tx,ty,i) in enumerate(zip(xy[inside],positions,ns,ts,bs,f[:,0])):
        pos,axis,t,b = map(Vector,(at,normal,tx,ty))
        hit = tree.find_nearest(pos,.035)
        def same(h):
            return h[0] is not None and owners[h[2]]==parts[i] and axis.dot(Vector(normals[h[2]]))>.4
        if not same(hit):
            hit = tree.ray_cast(pos+axis*.014,-axis,.028)
        d = Vector(normals[hit[2]]) if same(hit) else axis
        start = pos+axis*.00065
        ao = 0.
        curve = 1.-max(0.,axis.dot(d))
        for r,s,z in dirs:
            h = tree.ray_cast(start,axis*z+t*r+b*s,.055)
            if h[0] is not None:
                ao+=.25*(1.-h[3]/.055)
                if h[3]<.008:
                    curve+=.15*(1.-abs(axis.dot(Vector(normals[h[2]]))))
        h = tree.ray_cast(pos-axis*.0006,-axis,.24)
        thick = h[3]/.24 if h[0] is not None and owners[h[2]]==parts[i] else 1.
        d = (d+t*float(slope[k,0])+b*float(slope[k,1])).normalized()
        masks[y,x] = round(127.5+127.49*d.dot(t)),round(127.5+127.49*d.dot(b)),round(255*min(1.,curve+edge[k])),round(255*thick),round(255*max(0.,1.-ao-stain[k]))
        assigned[y,x] = True
    # Dilation stays within the two-texel gutter at the finest level.
    for _ in range(2):
        old = assigned.copy()
        for axis in (0,1):
            for sign in (-1,1):
                fill = ~assigned & np.roll(old,sign,axis)
                masks[fill] = np.roll(masks,sign,axis)[fill]
                assigned |= fill
    result = []
    level = masks.astype('f')
    while True:
        result.append(np.rint(level).astype('u1'))
        if len(level)==1:
            break
        xy = level[:,:,:2]/127.5-1.
        normals = np.dstack((xy,np.sqrt(np.maximum(.00001,1.-np.square(xy).sum(2)))))
        def half(a):
            return (a[::2,::2]+a[1::2,::2]+a[::2,1::2]+a[1::2,1::2])*.25
        level = half(level)
        filtered = half(normals)
        level[:,:,:2] = (unit(filtered)[:,:,:2]+1.)*127.5
        level[:,:,2] = np.minimum(255.,level[:,:,2]+255.*np.maximum(0.,1.-np.linalg.norm(filtered,axis=2)))
    return chart, b''.join(x[:,:,:4].tobytes() for x in result)+b''.join(x[:,:,4].tobytes() for x in result)
