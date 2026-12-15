"""Verify v3 exports and renderer controls for Build 27234833. Writes JSON to stdout."""
import argparse
import os
from hashlib import sha256
import json
from pathlib import Path
import subprocess
import sys

import numpy as np
from PIL import Image

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0,str(ROOT/'tools'))
from worlds import LOCAL
from frame_comparison import compare_reference,measure,difference

VIEWS = {
    'near':'--center=5122,850,5065 --distance=24 --pitch=.47',
    'under':'--center=5158,797.6,5076.5 --distance=4.5 --pitch=.34 --yaw=0',
    'sky':'--distance=160 --view=10',
    'skygi':'--distance=160 --view=10 --gi',
    'fog':'--cache=render-source-fog --distance=48',
    'foglit':'--cache=render-source-fog --distance=48 --hour=8',
    'foglit_free':'--cache=render-source-fog --distance=48 --hour=8 --no-shadows',
    'gl':'--cache=render-source-fog --distance=48',
    'far':'--distance=720 --no-fog',
    'reflect':'--center=5158,797.6,5076.5 --distance=4.5 --pitch=.34 --yaw=0 --no-ssr',
    'reflect_repeat':'--center=5158,797.6,5076.5 --distance=4.5 --pitch=.34 --yaw=0 --no-ssr',
    'reflect_off':'--center=5158,797.6,5076.5 --distance=4.5 --pitch=.34 --yaw=0 --no-ssr --no-reflections',
    'roof':'--cache=render-source --center=5124.5,855.5,5064 --distance=10 --pitch=.43 --yaw=.8 --buffers',
    'weather_sky':'--cache=render-source --distance=160 --no-displacement --no-scatter --view=10 --buffers',
    'weather_clear':'--cache=render-source --distance=160 --no-displacement --no-scatter --view=9',
    'weather_rain':'--cache=render-source --distance=160 --no-displacement --no-scatter --view=9 --weather=rain',
    'weather_snow':'--cache=render-source --distance=160 --no-displacement --no-scatter --view=9 --weather=snow',
    'cliff':'--cache=render-source-cliff --center=4968.7,803,4722.1 --yaw=1.45 --pitch=.16 --hour=8 --distance=18',
    'cliff_gl':'--cache=render-source-cliff --center=4968.7,803,4722.1 --yaw=1.45 --pitch=.16 --hour=8 --distance=18',
    'cliff_gl_free':'--cache=render-source-cliff --center=4968.7,803,4722.1 --yaw=1.45 --pitch=.16 --hour=8 --distance=18 --no-volume-shadows',
    'shadow':'--center=5124.5,855.5,5064 --distance=10 --pitch=.43 --yaw=.8 --view=13 --buffers',
    'normals':'--center=5124.5,855.5,5064 --distance=10 --pitch=.43 --yaw=.8 --view=4',
    'depth':'--center=5124.5,855.5,5064 --distance=10 --pitch=.43 --yaw=.8 --view=8',
}


def check(ok,msg):
    if not ok:
        raise ValueError(msg)


def render(exe,name,script,options='',gl=False):
    cmd = [exe,'--path',str(ROOT),'--rendering-method','gl_compatibility' if gl else 'forward_plus',
           '--script',script,'--',*options.split()]
    startup = None
    if os.name=='nt':
        startup = subprocess.STARTUPINFO()
        startup.dwFlags |= subprocess.STARTF_USESHOWWINDOW
        startup.wShowWindow = subprocess.SW_HIDE
    run = subprocess.run(cmd,capture_output=True,timeout=180,cwd=ROOT,startupinfo=startup)
    (LOCAL/f'review-{name}.log').write_bytes(run.stdout)
    (LOCAL/f'review-{name}.log.err').write_bytes(run.stderr)
    check(not run.returncode and b'ERROR' not in run.stderr,str(cmd)+' '+run.stderr.decode(errors='replace'))


def read_log(name):
    lines = (LOCAL/f'review-{name}.log').read_text('utf8').splitlines()
    check('ERROR' not in (LOCAL/f'review-{name}.log.err').read_text('utf8'),name+' renderer errors')
    return lines


def cache(name):
    directory = LOCAL/name
    data = json.loads((directory/'manifest.json').read_text('utf8'))
    check(data['version']==3,'expected v3')
    directory /= data.get('snapshot','')
    probes = data['probes']
    for prefix,level in [('',probes),('near-',probes['near'])]:
        for field in ('bounce','direction','glow'):
            path = directory/(prefix+field+'.rgba16')
            samples = np.memmap(path,'<f2',mode='r')
            check(samples.size==np.prod(level['size'])*4 and np.isfinite(samples).all(),str(path))
        check((directory/(prefix+'hits.bin')).stat().st_size==np.prod(level['size'])*12,'bad hit cache')
        check(probes.get('packed_visibility'),'expected directional probe cache')
        hits = np.memmap(directory/(prefix+'hits.bin'),'u1',mode='r').reshape(-1,12)
        for k,name in enumerate(['glow','direction']):
            encoded = np.memmap(directory/(prefix+name+'.rgba16'),'<f2',mode='r').reshape(-1,4)[:,3]
            expected = np.minimum(hits[:,k:6:2],7).astype('u2')@np.array([1,8,64],'u2')
            check(np.array_equal(encoded,expected),'GPU first-hit packing error')
    for level in data['levels']:
        if 'parents' in level:
            check(sorted(p['path'] for p in level['pages'])==sorted(c for p in level['parents'] for c in p['children']),'incomplete parent coverage')
            for p in level['parents']:
                check((directory/p['path']).stat().st_size==p['bytes'],'parent length')
        for page in level['pages']:
            for variant in [page]+[page[k] for k in ('near','far') if k in page]:
                check((directory/variant['path']).stat().st_size==variant['bytes'],variant['path'])
    return data,directory


def audit(godot,reference):
    if godot:
        for name,script in [('flight','flight'),('stream','streaming')]:
            render(godot,name,'tests/'+script+'.gd','--materials --cache=render-source')
        for key in ('fort','fort-gl'):
            render(godot,key,'analysis/fort_stream.gd','--immersive',key.endswith('-gl'))
        for name,options in VIEWS.items():
            if '--cache=' not in options:
                options += ' --cache=render-source'
            render(godot,name,'scripts/world.gd','--capture --materials --name=review-'+name+' '+options,name=='gl' or name.startswith('cliff_gl'))
    main,path = cache('render-source')
    fog,_ = cache('render-source-fog')
    cliff,_ = cache('render-source-cliff')
    for obj in (main,fog,cliff):
        check(obj.get('source_only') and not obj['edits'] and not obj['lights'] and not obj['fog']['removed'],'must use original cells')
    check(main['fog']['samples']==17984728 and main['fog']['with_halo']==0,'wrong main selection')
    check(all(level['stats'].get('underground',0)==level['region_samples']==0 for level in main['levels']),'area flag regression')
    check(fog['fog']['active']==530487,'fog coverage regression')
    check(fog['fog']['media']['8']['medium']==fog['fog']['media']['69']['medium']==1,'mapping enum')
    visibility = np.memmap(path/'visibility.rgba','u1',mode='r',shape=(256,256,256,4))
    solid = visibility[...,0]!=0
    sky = lambda mask: np.logical_and.accumulate(~mask[:,::-1],axis=1)[:,::-1]
    step = (slice(None,None,4),)*3
    before = sky(solid[step])&~sky(solid)[step]
    after = (visibility[step][...,1]>0)&~sky(solid)[step]
    check(before.sum()==44 and not after.any(),'thin ceiling regression')
    flight,stages = [json.loads(read_log(key)[-1]) for key in ('flight','stream')]
    check(flight['initial']==flight['return'] and flight['mixed_frames'] and len(flight['native'])==3,'LOD flight')
    check(flight['history_disabled']==0,'ordinary streaming reset the viewport')
    check(flight['parent_frames'] and flight['filter_frames'],'missing regional draws or history')
    checks = {}
    for key in ('fort','fort-gl'):
        data = json.loads(read_log(key)[-1])
        snapshot = data['snapshot']
        check(sha256((LOCAL/'audit'/snapshot['path']).read_bytes()).hexdigest()==snapshot['sha256'],'snapshot hash')
        check(data['upper_floors']>0 and data['doors']['open'] and data['doors']['closed'],'missing actual doors or slabs')
        foundry = data['views'][0]
        check(foundry['eligible_buildings']==9 and foundry['shadow']==(8 if key=='fort' else 4),'actual foundry light budget')
        check(data['wind']['moved']>data['wind']['repeat'] and data['water']['wet']>0,'outdoor scene checks')
        check(data['views'][2]['open_lit_tiles']>0,'no open-air response')
        single = data['single']
        before_red,on,off = single['nearest']['red']
        check(single['restored'] and before_red==off<on and single['nearest']['sky']==[255]*3,'real single-lamp control')
        for view in data['views']:
            check(view['shadow']==view['immediate']==len(view['direct'])==len(view['seeds']),'visible lights and energy differ')
        checks[key]=data
    check(checks['fort']['snapshot']==checks['fort-gl']['snapshot'],'different fort recordings')
    frame = lambda k: LOCAL/'preview'/('review-'+k+'.png')
    for key in VIEWS:
        with Image.open(frame(key)) as image:
            check(image.size==(3840,2160),'Expected 4K capture for '+key)
            image.verify()
    sky_diff = difference(frame('sky'),frame('skygi'))
    check(sky_diff['changed_at_8']<.001,'switching GI changed sky')
    metadata = {key:json.loads(frame(key).with_suffix('.json').read_text('utf8')) for key in VIEWS}
    for key in VIEWS:
        check(metadata[key]['source']==main['selection']['source'] and metadata[key]['build']==27234833,'camera source')
        read_log(key)
    from source_samples import samples
    original = samples(main)
    check(original['material']['triangles_checked']==main['levels'][0]['stats']['terrain'],'strict sample count')
    result = dict(source=main['selection']['source'],version=main['version'],selection=main['selection'],
                  records=main['levels'][0]['stats'],pages=[len(x['pages']) for x in main['levels']],
                  parents=len(main['levels'][0]['parents']),
                  distant_wall_triangles=sum(p['far']['stats'].get('buildings',0) for p in main['levels'][0]['pages']),
                  instances=sum(main['instances'].values()),rules=main['decorations'],water=main['water'],
                  probes=main['probes'],visibility_sha256=sha256(visibility).hexdigest(),
                  false_open=[int(before.sum()),int(after.sum())],sky_pass=sky_diff,
                  fog=fog['fog'],fort=checks,flight=flight,stages=stages,cameras=metadata,raw=original,
                  buffers=measure(frame('shadow')),fog_shadow_control=difference(frame('foglit'),frame('foglit_free')),
                  reflection_repeat=difference(frame('reflect'),frame('reflect_repeat')),
                  reflection_off=difference(frame('reflect'),frame('reflect_off')))
    result['cliff'] = dict(selection=cliff['selection'],active=cliff['fog']['active'],
                           control=difference(frame('cliff_gl'),frame('cliff_gl_free')))
    result['history'] = measure(frame('roof'))
    check(result['history']['history_accepted']>0,'no history survived at rest')
    from frame_comparison import weather
    result['weather'] = weather(frame)
    check(result['reflection_off']['changed_at_8']>result['reflection_repeat']['changed_at_8'],'missing reflection response')
    check(result['cliff']['control']['changed_at_8']>0,'no shadowed fog')
    result['original_frames_verified'] = False
    if reference:
        result['reference'] = compare_reference(frame,reference,metadata)
        result['original_frames_verified'] = all(entry['camera_checked'] for entry in result['reference'].values())
    return result


if __name__=='__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--godot',help='Render and rerun GPU checks before inspection')
    parser.add_argument('--reference',type=Path,help='Optional same-camera near, under, fog and far PNGs')
    args = parser.parse_args()
    print(json.dumps(audit(args.godot,args.reference),ensure_ascii=False,indent=2))
