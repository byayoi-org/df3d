"""Read-only scene placement metadata. Render using the viewer's existing model library."""
from collections import defaultdict, Counter
from functools import lru_cache
from hashlib import sha256
import json
import os
from struct import iter_unpack, unpack_from
import numpy as np
import fixtures
from worlds import LOCAL
from visibility import basis


def rotation(code):
    # Largest component is omitted, remaining components use sign-magnitude.
    q = [((code >> shift) & 511) * (-1 if code & (512 << shift) else 1)
         / (511 * np.sqrt(2)) for shift in (20,10,0)]
    q.insert(code >> 30, np.sqrt(max(0,1-np.dot(q,q))))
    return np.asarray(q)


def euler(q):
    x,y,z,w = q
    pitch = np.arcsin(np.clip(2*(x*w-y*z),-1,1))
    if abs(np.cos(pitch))<1e-5:
        return [pitch,2*np.arctan2(y,w),0.]
    return [pitch,np.arctan2(2*(x*z+w*y),1-2*(x*x+y*y)),
            np.arctan2(2*(x*y+z*w),1-2*(x*x+z*z))]


def span(data,offset,width):
    rel,n = unpack_from('<II',data,offset)
    start = rel+offset
    if start+width*n>len(data):
        raise ValueError('Bad scene span')
    return start,n


@lru_cache(1)
def source_index(source):
    from prepare import Archive
    archive = Archive()
    if sha256(archive.index).hexdigest()!=source:
        raise ValueError('Scene metadata does not match selection')
    kinds = {archive.pe.info(n)[0]:n for n in
             ('SceneResource','SceneEntityChunkResource','RenderModelChunkModelResource','ecs::TemplateResource')}
    index = {(kinds[k],g.hex(),p):(o,l) for (g,k,p),(o,l) in
             zip(archive.records(10,'16sII8x'),archive.records(11,'II'),strict=True) if k in kinds}
    def read(name,g,part=0):
        offset,length = index[name,g,part]
        data = b''.join(archive.chunk(i)[max(0,offset-start):offset+length-start]
                        for i,(*_,start,n) in enumerate(archive.chunks)
                        if start<offset+length and offset<start+n)
        if len(data)!=length:
            raise ValueError('Truncated scene chunk')
        return data
    return archive,read,index


def extract(source,guid,lo,extent):
    archive,read,index = source_index(source)
    if ('SceneResource',guid,0) not in index:
        return [],{}
    dims = unpack_from('<II',read('SceneResource',guid),108)
    result = []
    templates = {}
    ids = {n:archive.pe.info('ecs::'+n)[0] for n in
           ['ModelResource','VfxComponent','VfxComponentResource','Extinguish']}
    for z in range(max(0,int(lo[2]//256)),min(dims[1],int(np.ceil((lo+extent)[2]/256)))):
        for x in range(max(0,int(lo[0]//256)),min(dims[0],int(np.ceil((lo+extent)[0]/256)))):
            part = x+z*dims[0]
            if ('SceneEntityChunkResource',guid,part) not in index:
                continue
            b = read('SceneEntityChunkResource',guid,part)
            ref,count = span(b,0,16)
            pos,n = span(b,24,20)
            models = read('RenderModelChunkModelResource',guid,part)
            origin = np.frombuffer(models,'<i8',3)/2**32
            start,m = span(models,36,36)
            links,length = span(models,44,2)
            if length!=n:
                raise ValueError('Scene entity count mismatch')
            for j,(t,px,py,pz,r,s) in enumerate(iter_unpack('<H3iIH',b[pos:pos+n*20])):
                point = np.array([px,py,pz])/65536
                if np.any(point<lo) or np.any(point>=lo+extent):
                    continue
                if t>=count:
                    raise ValueError('Bad scene template')
                key = b[ref+16*t:ref+16*t+16].hex()
                if key not in templates:
                    raw = read('ecs::TemplateResource',key)
                    a,k = span(raw,0,1)
                    data = {'name':raw[a:a+k].decode()}
                    a,k = span(raw,16,12)
                    for at in range(a,a+k*12,12):
                        kind, = unpack_from('<I',raw,at)
                        v,size = span(raw,at+4,1)
                        if kind==ids['ModelResource'] and size==16:
                            data['model'] = raw[v:v+size].hex()
                        if kind==ids['VfxComponentResource'] and size==16:
                            data['effect'] = raw[v:v+size].hex()
                        if kind==ids['Extinguish']:
                            data['extinguishable'] = True
                    templates[key] = data
                idx, = unpack_from('<H',models,links+j*2)
                quat,scale = rotation(r),s/8192
                if idx:
                    if idx>m:
                        raise ValueError('Bad model index')
                    full = np.frombuffer(models,'<f4',8,start+36*(idx-1))
                    if np.linalg.norm(origin+full[:3]-point)>.002:
                        raise ValueError('Scene transform disagrees with model position')
                    quat,scale = full[4:].astype(float),float(full[3])
                result.append([key,[*point,*euler(quat),scale],part,j,bool(idx),r])
    return result,templates


def substitute(name):
    name = name.lower()
    for words,model in [('mangrove tree_ coconutpalm','broadleaf'),('licualapalm bananaplant bush','shrub'),
                        ('shiitake taro flower daylily jump_plant plant_ skillpointplant algae','herbs'),
                        ('papyrus rushes grass_','grass'),('ginger_','herbs'),('waterdispenser','well'),('door','door'),
                        ('container crate box_','crate'),('bundle','bag'),('debris','pebbles'),
                        ('bottle bowl_ jar_','goblet'),('woodtotem','timber'),('banner','cloth'),('barrel','barrel'),('basket','bag'),('pottery _pot_','goblet'),('fern','fern'),('stone_ rock_','boulder'),
                        ('bench','bench'),('shelf rack','rack'),('chest','crate'),('vase','goblet')]:
        if any(word in name for word in words.split()):
            return model


def logic(name):
    return 'spawn' in name or '_marker_' in name or name.startswith(('marker_','zone_'))


def load(world,start,size,info,scene,dest):
    lo,extent = np.asarray(start),np.asarray(size)
    guid = world.record['guid']
    source = info['worlds']
    key = sha256(json.dumps([source,guid,start,size,3]).encode()).hexdigest()
    directory = LOCAL/'placements'
    directory.mkdir(exist_ok=True)
    cache = directory/(key+'.json')
    if cache.exists():
        records,templates = json.loads(cache.read_text('utf8'))
    else:
        from prepare import GAME
        if not (GAME/'enshrouded.kfc').exists():
            return {},[],dict(available=False)
        records,templates = extract(source,guid,lo,extent)
        tmp = cache.with_suffix('.'+str(os.getpid())+'.tmp')
        tmp.write_text(json.dumps([records,templates]),'utf8')
        tmp.replace(cache)
    shapes,represented = fixtures.collect(records,templates)
    (dest/'fixtures.json').write_text(json.dumps(shapes),'utf8')
    by_model = {v['guid']:k for k,v in info['props'].items()}
    by_model.update({k:k for k in scene['props']})
    poses,lights = defaultdict(list),[]
    stats = Counter()
    for template,pose,part,j,checked,r in records:
        t = templates[template]
        name = t['name'].lower()
        model = by_model.get(t.get('model'))
        if model:
            stats['matched']+=1
        elif t.get('model') and not logic(name) and not fixtures.shapes(name):
            model = substitute(name)
            stats['proxy' if model else 'unmapped']+=1
        if model:
            poses[model].append(pose)
        elif not t.get('model') or logic(name):
            stats['nonvisual']+=1
        if (t.get('effect') and 'on' in name.split('_')
                and (t.get('extinguishable') or '_lighting_' in name)):
            # Light color, radius and the flame center relative to the wall mount
            # are viewer parameters. Position, rotation and on-state are authored.
            mount = basis(np.asarray([pose[3:6]]))[0]
            offset = [0,.42,.78] if 'wall' in name else [0,.84,0.]
            if '_lantern_' in name:
                offset = [0,.17,.39] if 'wall' in name else [0,.58,0.]
            lights.append((np.asarray(pose[:3])+mount@offset*pose[6]).tolist())
        stats['checked']+=int(checked)
    (dest/'entities.json').write_text(json.dumps(dict(templates=templates,records=records)),'utf8')
    return poses,lights,dict(available=True,count=len(records),templates=len(templates),lamps=len(lights),fixtures=represented,**stats)

