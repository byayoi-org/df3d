"""Simple original render proxies in the viewer's coordinate convention."""
from collections import defaultdict
import numpy as np
from visibility import basis


def shapes(name):
    active = 'on' in name.split('_')
    if '_lantern_' in name:
        y,z = (.17,.39) if 'wall' in name else (.58,0.)
        return [('metal',[0.,y-.24,z],[.35,.09,.35]),
                ('metal',[0.,y+.24,z],[.38,.1,.38]),
                ('ember' if active else 'stone',[0.,y,z],[.27,.4,.27])]
    if 'brazier' in name:
        if 'wall' not in name:
            return [('stone',[0.,.3,0.],[.48,.6,.48]),
                    ('bowl',[0.,.61,0.],[.88,.33,.88]),
                    ('ember' if active else 'metal',[0.,.83,0.],[.55,.4,.55])]
        return [('metal',[0.,-.2,.08],[.24,1.38,.15]),
                ('metal',[0.,-.52,.46],[.18,.18,.8]),
                ('bowl',[0.,-.27,.78],[.94,.43,.94]),
                ('rim',[0.,-.06,.78],[1.,.1,1.]),
                ('ember' if active else 'metal',[0.,.085,.78],[.61,.48,.61])]
    if 'rail_' in name:
        length = 4. if '_4m' in name else 1.
        return [('metal',[x,.04,0.],[.09,.1,length]) for x in (-.26,.26)]
    if 'climbingwall' in name:
        width=4 if '4x2' in name else 2
        return [('wood',[-.09,y,0.],[.15,.09,width]) for y in np.arange(.12,2,.26)]
    if '_window_' in name:
        w,h=(2,6) if '02' in name else (1,3)
        return [('stone',[x,h/2,0.],[.1,h,.25]) for x in (-w/2,0,w/2)]+[
                ('stone',[0.,y,0.],[w,.13,.25]) for y in (0,h*.65,h)]
    if 'groundlattice' in name:
        return [('wood',[x,0.,0.],[.14,.1,2.]) for x in np.arange(-.84,1.,.28)]
    if 'support_' in name or '_pole_' in name or 'stonetotem' in name:
        height=6. if '6m' in name else (4. if '4m' in name else 1.8)
        return [('stone' if 'totem' in name else 'wood',[0.,height*.5,0.],[.25,height,.25])]
    if 'banister' in name:
        return [('wood',[0.,y,0.],[.1,.1,4.]) for y in (.34,.84)]
    if 'bamboo' in name or 'boardwalk' in name:
        if 'boardwalk' in name:
            return [('wood',[0.,0.,0.],[4.,.15,4.])]
        return [('wood',[0.,2.,0.],[.22,4.,.22])]
    # Represent otherwise unavailable wall and floor attachments with plain panels.
    if '_wall_' in name or name.endswith('_front'):
        return [('stone',[0.,0.,.04],[.86,.86,.08])]
    if '_ground_' in name and 'plant' not in name:
        return [('stone',[0.,.035,0.],[.86,.07,.86])]
    if name.startswith('loretext_') or 'relief_' in name or '_button' in name:
        return [('stone',[0.,.22,0.],[.42,.44,.05])]
    if 'altar_base' in name or 'prayerbeacon' in name:
        return [('stone',[0.,.29,0.],[1.,.58,1.])]
    if 'platform' in name:
        return [('stone',[0.,-.16,0.],[7.9,.34,7.9])]
    return []


def collect(records,templates):
    result=defaultdict(list)
    count=0
    for key,pose,*_ in records:
        parts=shapes(templates[key]['name'].lower())
        if not parts:
            continue
        count+=1
        matrix=basis(np.array([pose[3:6]]))[0]*pose[6]
        for kind,center,scale in parts:
            p=np.asarray(pose[:3])+matrix@center
            result[kind].append([*p,*pose[3:6],*(np.asarray(scale)*pose[6])])
    return result,count


def rasterize(fixtures,origin,pitch,bits,colors):
    for kind,items in fixtures.items():
        if kind=='ember':
            continue
        for row in items:
            center,angles,scale=np.asarray(row).reshape(3,3)
            rotation=basis(angles[None])[0]
            steps=np.maximum(1,np.ceil(scale/(pitch*.4)).astype(int))
            points=np.indices(steps).reshape(3,-1).T
            points=((points+.5)/steps-.5)*scale
            if kind in ('bowl','rim'):
                points=points[np.linalg.norm(points[:,[0,2]]/scale[[0,2]],axis=1)<=.5]
            cells=np.floor((points@rotation.T+center-origin)*2/pitch).astype(int)
            cells=cells[np.all((cells>=0)&(cells<np.array(bits.shape)*2),axis=1)]
            at=tuple((cells//2).T)
            sub=((cells&1)@[1,2,4]).astype('u1')
            np.bitwise_or.at(bits,at,np.left_shift(np.uint8(1),sub))
            colors[at]=[67,40,22] if kind=='wood' else [43,42,39]

