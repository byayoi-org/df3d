"""Regenerate the v4 validation measurements from local caches and 4K readbacks."""
import argparse
import json
from pathlib import Path
import subprocess
import sys
import time

import numpy as np
from PIL import Image

ROOT=Path(__file__).resolve().parents[1]
sys.path.insert(0,str(ROOT/'tools'))
from v4_compare import audit, PREVIEW
from frame_comparison import measure, screen_buffers

LOCAL=PREVIEW.parent
CANYON=['--center=4968.7,803,4722.1','--distance=18','--yaw=1.45','--pitch=.16','--hour=8']
RENDERERS=('forward_plus','gl_compatibility')


def execute(godot):
    def run(name,script,flags,renderer='forward_plus'):
        path=LOCAL/(name+'.log')
        args=[godot,'--path',str(ROOT),'--rendering-method',renderer,'--script',script,
              '--quit-after','18000','--',*flags]
        start=time.time()
        with path.open('wb') as output:
            process=subprocess.run(args,cwd=ROOT,stdout=output,stderr=subprocess.STDOUT,timeout=240)
        log=path.read_text('utf8',errors='replace')
        if process.returncode or 'ERROR:' in log or 'WARNING:' in log:
            raise RuntimeError(str(path))
        if '--capture' in flags:
            label=next(v.split('=',1)[1] for v in flags if v.startswith('--name='))
            views=(6,4,13,1) if '--displaced' in flags else (14,15,16,17,18,9,4,5,6,1)
            outputs=[PREVIEW/f'{label}-{view}.gbuf' for view in views] if script.startswith('analysis/') else [PREVIEW/(label+'.png')]
            for f in outputs:
                if not f.is_file() or f.stat().st_mtime<start-1:
                    raise ValueError('Missing current readback '+str(f))
        print(name,file=sys.stderr,flush=True)

    def shot(name,cache,flags,renderer='forward_plus'):
        run(name,'scripts/world.gd',['--cache='+cache,'--name='+name,'--materials','--capture',
                                  '--buffers',*flags],renderer)

    for cache in ('v4-test','v4-cliff-strict'):
        for displaced in (False,True):
            name=cache+('-disp' if displaced else '')
            run('v4-gpu-'+name,'analysis/v4_materials.gd',['--capture','--buffers','--name='+name,
                '--cache='+cache,'--static-probes','--no-fog','--no-reflections',
                '--displaced' if displaced else '--no-displacement',*CANYON])
    for lod in ('0','2','auto'):
        shot('v4-far-'+lod,'render-v4',['--distance=720','--no-fog','--static-probes',
                                       '--auto-lod' if lod=='auto' else '--lod='+lod])
    for x in ('5183.9','5184.1'):
        shot('v4-seam-'+x,'render-v4',['--neighbours','--no-fog','--no-scatter','--distance=110',
            '--pitch=1.57','--yaw=0','--center='+x+',824,5120'])
    for method in RENDERERS:
        run('v4-final-lighting-'+method,'tests/lighting.gd',[],method)
        run('v4-optics4-'+method,'tests/optics.gd',[],method)
        for state in ('fog','clear'):
            shot('v4-canyon-'+state+'-'+method,'v4-test',CANYON+(['--no-fog'] if state=='clear' else []),method)
        for label,y in (('deep','792.80'),('surface','793.75')):
            shot('v4-diving-'+method+'-'+label,'render-v4',['--yaw=0','--pitch=0','--distance=3',
                 '--weather=rain',f'--center=5119.75,{y},5116.25'],method)
    for i in ('1','2'):
        run('v4-end-flight'+i,'tests/flight.gd',['--cache=render-v4','--materials','--selection-only'])
    for label,method in [('boundary','forward_plus'),('boundaryGL','gl_compatibility'),('boundary2','forward_plus')]:
        run('v4-end-'+label,'tests/boundary.gd',['--cache=render-v4','--materials','--neighbours'],method)


def read(file):
    return json.loads(file.read_text('utf8'))


def log_json(name):
    log=(LOCAL/(name+'.log')).read_text('utf8')
    if 'ERROR:' in log or 'WARNING:' in log:
        raise ValueError(name)
    return json.loads(log.strip().splitlines()[-1])


def collect():
    result=audit()
    if result['roof']['over_quarter'] or result['paths']['v4-test']['weight_sum_error']:
        raise ValueError('Surface or interpolation regression')
    result.update(seams={},fog={},water={},runs={},regions={})
    for cache in ('render-v4','v4-test','v4-cliff-strict'):
        m=read(LOCAL/cache/'manifest.json')
        result['regions'][cache]={k:m[k] for k in ('version','selection','entities','net_edits','digest')}
        result['regions'][cache].update(fog=m['fog'].get('nonzero',0),water=m['water'].get('quads',0),
                    pages=[len(level['pages']) for level in m['levels']])
    for x in ('5183.9','5184.1'):
        f=PREVIEW/f'v4-seam-{x}.png'
        meta=read(f.with_suffix('.json'))
        _,z=screen_buffers(f)
        if meta['neighbours']!=8 or not np.isfinite(z).all() or (z<=0).any():
            raise ValueError('Uncovered pixel on boundary '+x)
        result['seams'][x]=dict(pixels=z.size,empty=int((z<=0).sum()),depth_at_1913_253=float(z[253,1913]))
    for renderer in RENDERERS:
        files=[PREVIEW/f'v4-canyon-{state}-{renderer}.png' for state in ('fog','clear')]
        views=[read(f.with_suffix('.json')) for f in files]
        for key in ('eye','sun','weather','scale','exposure','snapshot','fov'):
            if views[0][key]!=views[1][key]:
                raise ValueError('Inconsistent captures '+key)
        a,b=[np.asarray(Image.open(f),dtype=np.int16)[:,:,:3] for f in files]
        delta=abs(a-b)
        result['fog'][renderer]=dict(mae=float(delta.mean()),changed_fraction=float((delta.max(axis=2)>=8).mean()))
        if renderer=='forward_plus':
            result['fog'][renderer]['buffers']=measure(files[0])
        for label in ('surface','deep'):
            f=PREVIEW/f'v4-diving-{renderer}-{label}.png'
            underwater=read(f.with_suffix('.json'))['underwater']
            if underwater!=(label=='deep'):
                raise ValueError('Water volume '+label)
            result['water'][renderer+'-'+label]=dict(submerged=underwater,
                     mean_rgb=np.asarray(Image.open(f))[:,:,:3].mean((0,1)).round(3).tolist())
    for label in ('flight1','flight2','boundary','boundaryGL','boundary2'):
        record=log_json('v4-end-'+label)
        if 'series' in record and record['series'][0]['pages']!=record['series'][-1]['pages']:
            raise ValueError(label+' residency')
        result['runs'][label]=record
    return result


if __name__=='__main__':
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--godot',help='Run fresh 4K captures and flights first')
    args=parser.parse_args()
    if args.godot:
        execute(args.godot)
    print(json.dumps(collect(),indent=2,ensure_ascii=False))

