"""Blender authoring and projection for the fortress library. Coordinates in metres, +Y up."""
from pathlib import Path
import json
import sys
import struct
import itertools
import hashlib
sys.path.insert(0,str(Path(__file__).parent))
from surface_bake import tangent_space, texels, SIDE

import bpy
import numpy as np
from mathutils import Vector
from mathutils.bvhtree import BVHTree

DIR = Path(sys.argv[sys.argv.index('--')+1])
TILE = 3.2
PI = np.pi
sin, cos, exp = np.sin, np.cos, np.exp
bpy.ops.wm.read_factory_settings(use_empty=True)
bpy.context.scene.unit_settings.system = 'METRIC'
bpy.context.scene.unit_settings.scale_length = 1.


def norm(x):
    return x/np.maximum(1.e-9, np.linalg.norm(x, axis=-1, keepdims=True))


def signed(x, n):
    return np.sign(x)*np.abs(x)**n


def profile(y, values):
    params = np.asarray(values)
    return np.interp(y, params[:, 0], params[:, 1])


# Each sculpt has its own cage. Wrinkle direction follows the warp,
# parametrized on the same ring as the retopologized hem and reverse.
def linen(a, v, fine, kind):
    cross = signed(cos(v), .34)
    x = signed(sin(a), .24)*cross
    z = signed(cos(a), .24)*cross
    y = signed(sin(v), .65)
    rim = exp(-(v/.07)**2)
    if kind == 'bolster':
        y *= 1.-.51*exp(-4.*x*x-3.*z*z)
        y += .105*sin(14.*x+z*4.)*z**6+.08*sin(z*15.)*x**6
        x *= 1.+.076*rim
        z *= 1.+.065*rim
    elif kind in ('cover','binding'):
        # Pulled corners and compression ridges around the turned edge.
        y += .31*sin(9.*x+3.*z)*exp(-2.2*(z+.27)**2)
        y += .23*cos(17.*z-4.*x)*np.abs(x)**4-.94*np.abs(x)**9
        y += .18*exp(-190.*(z+.72)**2)
        x += .023*sin(8.*z)*x**4
    else:
        y -= .29*exp(-x*x*4.-z*z*2.)*np.maximum(y,0.)
        y += .055*cos(14.*x)*sin(7.*z)
    if fine:
        y += (.031*sin(39.*x+12.*z)+.017*sin(71.*z+8.*x))*(x**4+z**4)
    return x,y,z


def mass(a, v, fine, kind):
    t = .5+.5*sin(v)
    c = cos(v)
    x,z = sin(a),cos(a)
    if kind == 'sack':
        r = profile(t,[(0,.66),(.12,.92),(.36,1),(.6,.94),(.82,.63),(.9,.28),(1,.48)])
        r *= (1.+.072*sin(7*a+3*t)+.055*cos(12*a-t*3)*t)
        r *= np.minimum(1.,c*8.)
        return x*r+.082*t*t,2.*t-1.,z*r
    if kind == 'outcrop':
        d = np.stack([x*c,sin(v),z*c],-1)
        planes = np.array([[.83,.19,.61],[.8,-.74,-.13],[-.56,.24,.87],[-.7,.56,-.59],
                           [.27,.93,.21],[-.06,-1.,-.07],[.58,.1,-.99],[-1.,-.34,-.47]])
        h = np.min(np.array([.82,.94,.87,.88,.75,.63,.77,.82])/np.maximum(.08,d@planes.T),axis=-1)
        h = np.minimum(h,1.)
        h += .035*sin(8.*z+3.*sin(v))*c+.024*sin(11.*x+5.*z)*c
        if fine:
            h += .013*sin(27.*x+9.*z)*sin(32.*sin(v))*c
        return x*c*h,sin(v)*h,z*c*h
    if kind == 'root':
        r = (.11+.85*(1.-t)**3)*np.minimum(1.,c*12.)
        r *= 1.+.21*sin(5*a+t*6)+.08*cos(9*a-4*t)
        return t*2.-1.,.77*(1.-t)**5+r*z,.29*sin(t*7.)+x*r
    if kind == 'palm':
        span = signed(c,.48)
        side = signed(x,.65)*span
        thick = signed(z,.68)*span
        thenar = exp(-6*(side+.52)**2-7*(t-.53)**2)
        thick += thenar*.42
        thick += .15*cos(side*12.)*t**5
        if fine:
            thick -= .08*exp(-700.*(t+.14*side-.62)**2)
        return side*(.76+.29*t),2.*t-1.,thick
    if kind == 'drape':
        taper = profile(t,[(0,1),(.28,.86),(.51,.68),(.75,.93),(.87,1.),(1,.37)])
        taper *= np.minimum(1.,c*12.)
        fold = sin(12.*a+t*3.)+.54*sin(7.*a-4.*t)
        taper *= 1.+.064*fold*(1.-t)+.095*exp(-150.*(t-.53)**2)*sin(29.*t+2.*x)
        return x*taper,2.*t-1.+.034*fold*(1.-t),z*taper
    # Eyelids, cheek arches, jaw, philtrum and the bridge of the nose
    # are sculpted on one surface with continuous cheek-to-brow flow.
    if kind == 'face':
        width = profile(t,[(0,.32),(.11,.7),(.32,.94),(.54,1.),(.76,.94),(.94,.63),(1,0)])
        depth = profile(t,[(0,.71),(.18,.88),(.48,.96),(.7,1.),(.9,.76),(1,0.)])
        xx = x*width*np.minimum(1.,c*7.)
        zz = z*depth*np.minimum(1.,c*7.)
        def pad(cx, cy, w, h):
            return exp(-((np.abs(xx)-cx)/w)**2-((t-cy)/h)**2)
        front = np.maximum(z,0.)**2
        zz += front*(.18*pad(0,.407,.13,.145)+.16*pad(0,.337,.16,.041)
                    +.105*pad(.46,.55,.32,.053)-.135*pad(.44,.478,.225,.052)
                    +.09*pad(.60,.36,.32,.105)+.048*pad(.10,.221,.26,.024)
                    -.036*pad(0,.20,.28,.011)+.061*pad(0,.172,.29,.028)
                    +.125*pad(0,.089,.45,.069))
        if fine:
            zz += front*(.032*pad(.41,.51,.23,.014)-.019*pad(.16,.317,.05,.009))
        return xx,2.*t-1.,zz
    raise KeyError(kind)


def sculpt(name, family, center, radii, paint, code, detail):
    fine = detail<0
    m = (128,64,46,40,32,24,16)[detail+1] if family=='face' else (108,32,26,20,16,12,8)[detail+1]
    n = m//2
    if family in ('cover','mattress','bolster','binding'):
        # Superellipsoid shoulders need even arc-length on their long faces.
        a = np.linspace(-PI,PI,m+1)
        a = np.arctan2(signed(sin(a),2.65),signed(cos(a),2.65))
        a = np.unwrap(a)
    else:
        a = np.linspace(-PI,PI,m+1)
    v = np.linspace(-PI/2,PI/2,n+1)
    u,v = np.meshgrid(a,v)
    surface = linen if family in ('mattress','cover','bolster','binding') else mass
    q = np.stack(surface(u,v,fine,family),axis=-1)
    q[0] = q[0].mean(axis=0)
    q[-1] = q[-1].mean(axis=0)
    q[:,-1] = q[:,0]
    points = np.asarray(q*np.array(radii)+np.array(center),dtype='f')
    if name.startswith('resting_bed'):
        # At one metre of modelling length per 31.25 units the centre of
        # the loaded bedding sinks five centimetres. Displace all layers
        # together before building normals, support contacts and the BVH.
        x,y,z = np.moveaxis(points,-1,0)
        hollow = exp(-((x+.045*sin(4*z))/.43)**2-((z+.31)/1.37)**4)
        weight = np.clip((y-.56)/.37,0.,1.)
        y -= .052*hollow*weight
        if family in ('cover','binding'):
            edge = np.abs(x/1.58)**5
            y += .026*sin(9.*z+1.1)*edge-.042*edge*np.clip(x,0,1)
            x += .014*sin(z*9.)*hollow-.024*edge
    i = np.arange((n+1)*(m+1)).reshape(n+1,m+1)[:-1,:-1]
    faces = np.concatenate([np.stack((i,i+m+1,i+1),-1)[1:].reshape(-1,3),
                            np.stack((i+1,i+m+1,i+m+2),-1)[:-1].reshape(-1,3)])
    pts = points.reshape(-1,3)
    # Use Blender's editable mesh to keep the sculpt, loops and seam data.
    mesh = bpy.data.meshes.new(name)
    mesh.from_pydata(pts.tolist(),[],faces.tolist())
    mesh.update()
    normals = np.empty_like(pts)
    mesh.vertices.foreach_get("normal",normals.ravel())
    normals *= -1
    normals = normals.reshape(n+1,m+1,3)
    normals[:,0] = normals[:,-1] = norm(normals[:,0]+normals[:,-1])
    for row in (0,n):
        normals[row] = norm(normals[row].sum(axis=0))
    bpy.data.meshes.remove(mesh)
    uv = np.stack([np.broadcast_to(np.linspace(0.,1.,m+1),u.shape),(v+PI/2)/PI],-1).reshape(-1,2)
    a = np.zeros((len(pts),2),'f')
    col = np.tile(np.array(paint,dtype='u1'),(len(pts),1))
    return pts,normals.reshape(-1,3),uv,a,col,np.full(len(pts),code,'i'),faces


def models():
    with (DIR/'parts').open('rb') as f:
        while size := f.read(4):
            name = f.read(int.from_bytes(size,'little')).decode('utf8')
            level,n,k = struct.unpack('<iii',f.read(12))
            def read(count, columns, dtype='f'):
                return np.fromfile(f,dtype=dtype,count=count*columns).reshape(count,columns)
            geom = read(n,3)*TILE,read(n,3),read(n,2),read(n,2),read(n,4,'u1'),read(n,1,'i').ravel(),read(k//3,3,'i')
            yield name,level,geom


def combine(meshes):
    parts = []
    start = 0
    for mesh in meshes:
        parts.append((*mesh[:-1],mesh[-1]+start))
        start += len(mesh[0])
    return tuple(np.concatenate(items) for items in zip(*parts))


def decorate(name, level, geom):
    base = name.partition('@')[0].removesuffix('_carved')
    pieces = [geom]
    ivory,teal,red = (222,207,166,204),(26,89,94,204),(152,48,28,204)
    def cloth(family, at, size, color):
        pieces.append(sculpt(name,family,np.multiply(at,.032),np.multiply(size,.032),color,-len(pieces),level))
    if base in ('bed','resting_bed'):
        cloth('mattress',(0,24,0),(46,6.4,86),ivory)
        cloth('cover',(0,32.5,25),(49,4,63),teal)
        cloth('binding',(0,36,-32),(48,2.6,7),ivory)
        cloth('bolster',(0,34,-65),(32,8,16),ivory)
    if base == 'bag':
        cloth('sack',(0,23.4,0),(22,23.4,17),ivory)
    if base == 'building_loose_backpack':
        cloth('mattress',(0,20,0),(18,20,10),teal)
        cloth('cover',(0,35,2),(18,5,11),red)
        cloth('binding',(0,26,10),(17,7,2),red)
    if base == 'building_loose_gloves':
        for s in (-1,1):
            cloth('mattress',(10*s,2,-4),(5.8,2,7.2),ivory)
    if base == 'building_loose_pants':
        for s in (-1,1):
            cloth('binding',(8*s,3.9,-3),(7.7,3.3,16.2),teal)
        cloth('cover',(0,4,11),(16,4,6),teal)
    if base == 'building_loose_powder':
        cloth('sack',(0,16,0),(18,16,14),ivory)
    if base == 'building_loose_hide':
        cloth('cover',(0,2,5),(21,1.56,13),ivory)
    if base == 'cloth':
        for i in range(4):
            cloth('binding',(0,2.5+i*4.6,0),(21-i*.3,2.6,15.5),teal if i<2 else red)
    return combine(pieces)


def weld(geom):
    p,n,uv,uv2,col,part,tri = geom
    ids = np.column_stack((p,n,uv,uv2,col,part)).astype('f8')
    ids[ids==0.] = 0.
    keys = ids.view('V'+str(ids.strides[0])).ravel()
    _,keep,rev = np.unique(keys,return_index=True,return_inverse=True)
    tri = rev[tri]
    tri = tri[(tri[:,0]!=tri[:,1])&(tri[:,1]!=tri[:,2])&(tri[:,2]!=tri[:,0])]
    return p[keep],n[keep],uv[keep],uv2[keep],col[keep],part[keep],tri


def bvh(p,tri):
    return BVHTree.FromPolygons(p.tolist(),tri.tolist(),all_triangles=True)


def surface_error(p, tri, other, source, strict):
    # Include interior points so a newly bridged hole cannot register as zero.
    worst = 0.
    centers = p[tri].mean(axis=1)
    face = norm(np.cross(p[tri[:,2]]-p[tri[:,0]],p[tri[:,1]]-p[tri[:,0]]))
    midpoints = [(p[tri[:,i]]+p[tri[:,(i+1)%3]])*.5 for i in range(3)]
    for i,v in enumerate(np.concatenate([centers,p]+midpoints)):
        result = other.find_nearest(Vector(v))
        if result[0] is not None:
            worst = max(worst,result[3])
            if i<len(centers):
                deviation = max(0.,1.-abs(Vector(face[i]).dot(result[1])))
                worst = max(worst,result[3]+deviation*.012)
                # Detect collapsed thin walls and negative spaces at both faces.
                if strict or deviation>.18 or result[3]>.005:
                    a = Vector(v)
                    d = Vector(face[i])
                    hit = other.ray_cast(a+d*.018,-d,.036)
                    if hit[0] is None:
                        worst = max(worst,.05 if strict else .018)
                    elif strict:
                        back = source.ray_cast(a-d*.00025,-d,.048)
                        if back[0] is not None and back[3]>.0006:
                            wall = other.ray_cast(hit[0]-d*.00025,-d,.048)
                            if wall[0] is None or wall[3]<back[3]*.32:
                                worst = max(worst,.05)
                            else:
                                worst = max(worst,abs(wall[3]-back[3]))
    return worst


def anchors(key,p,parts):
    b = key.partition('@')[0].removesuffix('_carved')
    lo,hi = p.min(axis=0),p.max(axis=0)
    center = (lo+hi)*.5
    base = [center[0],lo[1],center[2]]
    pivot = [-.48*TILE,0,0] if b=='door' else [0,0,-.48*TILE] if b=='hatch' else base
    normal = [1,0,0] if b=='hatch' else [0,1,0]
    joints = []
    if b in ('door','hatch'):
        radius = float(np.linalg.norm((p-pivot)*np.subtract(1,normal),axis=1).max())
        joints.append(dict(axis=normal,origin=pivot,sweep=[0,-PI/2,radius]))
    if b in ('building_gear_assembly','building_water_wheel','building_windmill','mill'):
        joints.append(dict(axis=[0,0,1],origin=list(center),sweep=[0,2*PI,float(np.max(hi-lo)/2)]))
    support = hi[1]
    if b=='chair':
        support = 1.44
    result = dict(base=base,support=support,display=[center[0],support,center[2]],axis=normal,
                  mount=pivot,joints=joints,section=[0,1,0,lo[1]],
                  decal=[lo[0],lo[1],hi[0],hi[1],hi[2]],clearance=[list(lo),list(hi)],stretch=[])
    if b=='station_ledge':
        result['stretch'] = [[0,.84,1.42],[1,.245,.245],[2,.24,.52]]
    if b in ('window','building_bridge','building_axle_horizontal','building_floodgate'):
        result['stretch'] = [[0,.5,2.]]
    if b=='door':
        result['stretch'] = [[0,.75,1.35]]
    if b in ('door','hatch','window'):
        result['clearance'] = [[-.42*TILE,0.,-.1*TILE],[.42*TILE,.92*TILE,.1*TILE]]
    if b in ('table','chair','station_ledge','building_display_furniture','building_box','crate','bench','building_bookcase'):
        # Inset bearing polygon excludes bevels, lips and the back of a chair.
        margin = .075 if b=='table' else .045
        l,r = lo[0]+margin,hi[0]-margin
        a,z = lo[2]+margin,hi[2]-margin
        if b=='chair':
            a+=.24
        planes = [support] if b!='building_bookcase' else [.32,.8352,1.3504]
        result['faces'] = [dict(plane=[0,1,0,float(y)],polygon=[[l,a],[r,a],[r,z],[l,z]],
                               front=[0,0,1],weight=1 if b in ('chair','building_bookcase') else 2,
                               slots=8 if b=='building_bookcase' else 16,
                               clearance=(.445 if b=='building_bookcase' and y<1.35 else 2.176-float(y)),sweeps=joints) for y in planes]
    return result


def collision(geom):
    p,_,_,_,_,ids,_ = geom
    # Partition on part identity, not overall AABB. A rail or lintel
    # cannot turn the open space under it into a solid collider.
    out = []
    order = np.argsort(ids)
    for group in np.split(order,np.where(np.diff(ids[order]))[0]+1):
        v = p[group]
        lo,hi = v.min(axis=0),v.max(axis=0)
        if np.linalg.norm(hi-lo)<.055:
            continue
        out.append([*lo,*hi])
    return np.asarray(out,dtype='<f4')


def mantle(level):
    # Open front, bias cut at the shoulder. Join lining, hem and outer
    # fabric along their actual boundary, with no pole at either end.
    m,n = [(240,156),(96,42),(64,30),(48,21),(32,15),(22,10),(14,7)][level+1]
    u,v = np.meshgrid(np.linspace(0,1,m+1),np.linspace(0,1,n+1))
    def cut(row):
        return np.interp(v,[0,.065,.54,.79,.9,.973,1],row)
    gap = cut([1.54,1.49,1.2,.71,.43,.24,.12])
    a = gap+(2*PI-2*gap)*u
    wave = (cos(15*a-.81*v)+.42*sin(9*a+1.8*v)+.3*sin(22*a+.35*v))
    r = 1.+.045*wave*(1.-.72*v)
    x = sin(a)*cut([.392,.385,.35,.313,.261,.151,.076])*r
    z = cut([-.076,-.07,-.061,-.051,-.052,-.039,-.039])+cos(a)*cut([.234,.23,.21,.211,.196,.142,.079])*r
    y = cut([.579,.633,1.133,1.371,1.47,1.535,1.551])+.011*wave*(1.-v)**4
    fabric = np.stack((x,y,z),-1)
    normals = norm(np.cross(np.gradient(fabric,axis=1),np.gradient(fabric,axis=0)))
    edge = np.minimum(np.minimum(u,1-u)*1.7,np.minimum(v,1-v))
    roll = .0018*np.exp(-((edge-.012)/.008)**2)
    if level<0:
        roll += .00075*np.sin(90*a+v*11)*np.exp(-((edge-.024)/.007)**2)
        roll += .0008*np.sin(a*43+v*84)*np.exp(-((v-.89)/.066)**2)
    shell = normals*(.0023+roll)[...,None]
    p = np.stack((fabric+shell,fabric-shell)).reshape(-1,3).astype('f')
    k = u.size
    grid = np.arange(k).reshape(u.shape)
    i = grid[:-1,:-1].ravel()
    outer = np.vstack([np.stack((i,i+m+1,i+1),1),np.stack((i+1,i+m+1,i+m+2),1)])
    rim = np.r_[grid[0,:-1],grid[:-1,-1],grid[-1,:0:-1],grid[:0:-1,0]]
    end = np.roll(rim,-1)
    faces = np.vstack([outer,outer[:,::-1]+k,np.stack((rim,end,end+k),1),np.stack((rim,end+k,rim+k),1)])
    uv = np.tile(np.stack((u,v),-1).reshape(-1,2),(2,1))
    normal = np.stack((normals,-normals)).reshape(-1,3)
    return p,normal,uv,np.zeros_like(uv),np.tile([160,98,53,0],(len(p),1)).astype('u1'),np.full(len(p),-1,'i'),faces


def catalog():
    for level in range(-1,6):
        yield 'mantle_cage',level,mantle(level)
    for name,level,src in models():
        yield name,level,src
    for key,shape,size in [('outcrop','outcrop',(.63,.53,.61)),('tree_root','root',(.91,.17,.22)),
                           ('face_cage','face',(.125,.146,.141)),('hand_cage','palm',(.048,.06,.022)),
                           ('figure_cloak','drape',(.31,.56,.22))]:
        for level in range(-1,6):
            yield key,level,sculpt(key,shape,(0,0,0),size,(160,98,53,0),-1,level)


def build_model(name, levels, stream):
    high = None
    base = name.partition('@')[0].removesuffix('_carved')
    cage = base in ('face_cage','hand_cage','figure_cloak','mantle_cage')
    stone = name.startswith('stone_') or base=='tree_root'
    strict = base in ('window','gem_frame','door','hatch','building_grate_wall','building_grate_floor',
                      'building_bars_vertical','building_bars_floor','stone_embrasure') or cage
    for _,level,mesh in levels:
        if level==-1:
            high = mesh
            continue
        if level and mesh[-1].size>record['levels'][-1]['indices']*.70:
            continue
        geom,tangent,labels = tangent_space(mesh)
        p,n,uv,uv2,col,parts,tri = geom
        chart = np.zeros_like(uv)
        if level==0:
            low = geom
            ref = bvh(p,tri)
            boxes = collision(geom)
            record = dict(levels=[],bounds=[*p.min(axis=0),*p.max(axis=0)],materials=np.unique(col[:,3]).tolist(),
                          anchors=anchors(name,p,parts),collision=stream.tell(),shapes=len(boxes),silhouette=strict,
                          id=int.from_bytes(hashlib.sha256(name.encode()).digest()[:6],'little'))
            stream.write(boxes.tobytes())
            if not stone:
                chart,page = texels(name,geom,tangent,labels,high,bvh(high[0],high[-1]))
                record['detail'] = dict(offset=stream.tell(),length=len(page),side=SIDE,format=['RGBA8','R8'])
                stream.write(page)
            err = 0.
        else:
            coarse = bvh(p,tri)
            delta = max(surface_error(low[0],low[-1],coarse,ref,strict),surface_error(p,tri,ref,coarse,strict))
            if (strict and delta>.042) or delta>err+.36:
                continue
            err = max(err+.0001,delta)
        offset = stream.tell()
        masks = np.zeros((len(p),4),'u1')
        masks[:,:2] = parts.astype('<u2').view('u1').reshape(-1,2)
        masks[:,2] = (abs(p[:,1]-p[:,1].min())<.0015)*255
        masks[:,3] = (not level and not stone)*255
        for x in (p/TILE,n,tangent,uv,uv2):
            stream.write(x.astype('<f4').tobytes())
        for x in (col,chart.astype('<f2'),masks):
            stream.write(x.tobytes())
        stream.write(tri.astype('<i4').tobytes())
        entry = dict(offset=offset,vertices=len(p),indices=tri.size,error=err,stride=68,
                     length=stream.tell()-offset,ray_parts=[])
        # Each static BLAS range references the source index stream or its
        # own compacted local vertex set. No per-vertex packing at load time.
        if not cage:
            for start in range(0,len(tri),8192):
                inds = tri[start:start+8192]
                ids,rev = np.unique(inds,return_inverse=True)
                lookup = np.empty((len(ids),8),'u1')
                lookup[:,:4] = col[ids]
                lookup[:,3] = (lookup[:,3]&254)|uv2[ids,0].astype('u1')
                lookup[:,4:] = uv[ids].astype('<f2').view('u1')
                ray = dict(offset=stream.tell(),vertices=len(ids),indices=rev.size)
                stream.write((p[ids]/TILE).astype('<f4').tobytes())
                stream.write(rev.astype('<i4').tobytes())
                if not stone:
                    stream.write(lookup.tobytes())
                ray['length'] = stream.tell()-ray['offset']
                entry['ray_parts'].append(ray)
        entry['length'] = stream.tell()-offset
        record['levels'].append(entry)
    record['optical'] = [i for i,lod in enumerate(record['levels']) if lod['error']<.045]
    record['ray'] = [i for i,lod in enumerate(record['levels']) if lod['error']<.025]
    return record


cache = DIR.parent/'fortress-dcc'
cache.mkdir(exist_ok=True)
shard,total = map(int,sys.argv[-2:])
entries = {}
code = Path(__file__).read_bytes()+Path(__file__).with_name('surface_bake.py').read_bytes()
for index,(name,group) in enumerate(itertools.groupby(catalog(),key=lambda row:row[0])):
    if index%total!=shard:
        continue
    levels = [(k,level,weld(decorate(k,level,src))) for k,level,src in group]
    fingerprint = hashlib.sha256(code)
    for _,level,mesh in levels:
        fingerprint.update(struct.pack('<i',level))
        for array in mesh:
            fingerprint.update(array.tobytes())
    key = fingerprint.hexdigest()
    file = cache/(name+'.mesh')
    meta = cache/(name+'.json')
    record = json.loads(meta.read_text()) if meta.exists() else {}
    if record.get('input')!=key or not file.exists():
        temporary = DIR/(name+'.mesh')
        with temporary.open('wb') as stream:
            record = build_model(name,levels,stream)
        record['input'] = key
        temporary.replace(file)
        temporary.write_text(json.dumps(record,default=float))
        temporary.replace(meta)
    entries[name] = record
(DIR/('catalog%d.json'%shard)).write_text(json.dumps(entries,default=float))
