"""Compare GPU interpolants on valid, common depth at the fixed canyon camera."""
import json
from pathlib import Path
from struct import unpack
from v3_geometry_audit import raster_top
import numpy as np

PREVIEW = Path(__file__).resolve().parents[1]/'.local'/'preview'


def buffer(name,view):
    path = PREVIEW/f'{name}-{view}.gbuf'
    w,h = map(int,np.fromfile(path,'<u4',2))
    if path.stat().st_size!=8+w*h*12:
        raise ValueError('Incomplete GPU capture')
    return np.memmap(path,'<f2',mode='r',offset=8+w*h*4,shape=(w*h,4))


def measure():
    names=['v4-test','v4-cliff-strict']
    captures=[{v:buffer(name,v) for v in (14,15,16,17,18,9,4,5,6,1)} for name in names]
    total=valid=changed=0
    views={k:0. for k in (1,4,5,6,9)}
    stats=[dict(weight_sum_error=0,disagree=0,peak=0.) for _ in names]
    slopes = {k:[0,0] for k in ("ceiling","slope","top")}
    for begin in range(0,len(captures[0][14]),200000):
        region=slice(begin,begin+200000)
        depth=captures[0][14][region,3].astype(float)
        mask=depth>0
        total+=int(mask.sum())
        for series in captures:
            for data in series.values():
                mask &= np.abs(data[region,3]-depth)<.001
        if not mask.any():
            continue
        valid+=int(mask.sum())
        layers=[]
        for series,s in zip(captures,stats):
            rgb=np.hstack([series[v][region][mask,:3] for v in range(14,18)]).astype('f4')
            actual=rgb.sum(axis=1)
            expected=series[18][region][mask,0]
            s['weight_sum_error']+=int((abs(actual-1)>.003).sum())
            s['disagree']+=int((abs(actual-expected)>.003).sum())
            s['peak']=max(s['peak'],float(actual.max()))
            layers.append(rgb)
        difference=(abs(layers[0]-layers[1])>.003).any(axis=1)
        changed+=int(difference.sum())
        ny=captures[0][4][region][mask,1].astype(float)*2-1
        for k,selected in zip(slopes, (ny<-.5,(ny>=-.5)&(ny<.7),ny>=.7)):
            slopes[k][0]+=int(selected.sum())
            slopes[k][1]+=int((difference&selected).sum())
        for view in views:
            a,b=[c[view][region][mask,:3].astype(float) for c in captures]
            views[view]+=float(abs(a-b).sum())
    if not valid or valid<total*.95 or any(s['disagree']>valid*.001 for s in stats):
        raise ValueError((total,valid,stats))
    return dict(by_normal=slopes,visible=total,common=valid,changed=changed,paths=dict(zip(names,stats)),
                linear_mae={k:v/(3*valid) for k,v in views.items()})


def height_check():
    root=PREVIEW.parent/'render-v4'
    manifest=json.loads((root/'manifest.json').read_text('utf8'))
    root/=manifest['snapshot']
    size=manifest['selection']['size']
    spacing=manifest['selection']['spacing']
    origin=manifest['start']
    top=np.full((size[0],size[2]),-np.inf)
    for page in manifest['levels'][0]['pages']:
        with (root/page.get('near',page)['path']).open('rb') as stream:
            for kind in (0,1):
                vertices,indices=unpack('<2I',stream.read(8))
                points=np.fromfile(stream,'<f4',3*vertices).reshape(-1,3)
                stream.seek((12+(4 if kind else 36))*vertices,1)
                faces=np.fromfile(stream,'<u4',indices).reshape(-1,3)
                raster_top(top,(points-origin)/spacing,faces)
    top=top*spacing+origin[1]
    stored=np.fromfile(root/'height.f32','<f4').reshape(top.T.shape).T
    valid=np.isfinite(top)
    valid[[0,-1],:]=False
    valid[:,[0,-1]]=False
    err=abs(top-stored)[valid]
    return dict(columns=int(valid.sum()),over_quarter=int((err>.25).sum()),
                over_half=int((err>.5).sum()),p95=float(np.quantile(err,.95)),max_m=float(err.max()))


def compare_depth(a,b):
    x,y=[p[:,3].astype('f4') for p in (a,b)]
    valid=(x>0)&(y>0)
    union=(x>0)|(y>0)
    if not valid.any():
        raise ValueError('Empty comparison')
    return dict(common=int(valid.sum()),silhouette_xor=int((union&~valid).sum()),
                union=int(union.sum()),depth_mae_m=float(np.abs(x[valid]-y[valid]).mean()),
                depth_over_quarter=int((np.abs(x[valid]-y[valid])>.25).sum()),
                rgb_mae=float(np.abs(a[valid,:3].astype('f4')-b[valid,:3]).mean()))


def audit():
    result=measure()
    result['roof']=height_check()
    result['displaced']={int(view):compare_depth(buffer('v4-test-disp',view),buffer('v4-cliff-strict-disp',view))
                         for view in (6,4,13,1)}
    result['far']={view:compare_depth(buffer("v4-far",0),buffer("v4-far",view)) for view in ("auto","2")}
    return result


if __name__=='__main__':
    print(json.dumps(audit(),indent=2))
