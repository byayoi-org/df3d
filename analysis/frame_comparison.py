"""Calibrated same-camera and G-buffer controls for the local viewer."""
import json
from hashlib import sha256

import numpy as np
from PIL import Image


def check(ok,msg):
    if not ok:
        raise ValueError(msg)


def difference(first,second):
    a,b = [np.asarray(Image.open(path).convert('RGB'),dtype='i2') for path in (first,second)]
    check(a.shape==b.shape,'reference resolution differs')
    delta = np.abs(a-b)
    return dict(size=list(a.shape[1::-1]),changed_at_8=float(np.mean((delta>=8).any(axis=2))),
                mean_absolute=float(delta.mean()))


def screen_buffers(frame):
    path = frame.with_suffix('.gbuf')
    w,h = np.fromfile(path,'<u4',2).astype(int)
    check((w,h)==(3840,2160) and path.stat().st_size==8+12*w*h,'malformed G-buffer')
    normals = np.memmap(path,'i1',mode='r',offset=8,shape=(h,w,4))
    depth = np.memmap(path,'<f2',mode='r',offset=8+w*h*4,shape=(h,w,4))[...,3]
    return normals,depth


def measure(frame):
    normals,z = screen_buffers(frame)
    valid = z>0
    check(np.isfinite(z).all() and valid.any(),'Empty or invalid metric depth')
    return dict(surface_pixels=int(valid.sum()),nearest=float(z[valid].min()),farthest=float(z.max()),
                history_accepted=int(np.count_nonzero(normals[...,3][valid])),
                normal_range=[int(normals[...,:3].min()),int(normals[...,:3].max())])


def weather(frame):
    # Same raw world and camera. Disable geometric displacement on all four passes
    # so the RGB change cannot be caused by a snow-displaced silhouette.
    _,depth = screen_buffers(frame('weather_sky'))
    sky = np.asarray(Image.open(frame('weather_sky')).convert('L'))
    masks = {'open':(depth>0)&(sky>150),'sheltered':(depth>0)&(sky<15)}
    clear = np.asarray(Image.open(frame('weather_clear')).convert('RGB'),dtype='i2')
    report = {}
    for key in ('rain','snow'):
        test = np.asarray(Image.open(frame('weather_'+key)).convert('RGB'),dtype='i2')
        delta = np.max(np.abs(clear-test),axis=2)
        report[key] = {k:dict(samples=int(mask.sum()),changed_at_8=float((delta[mask]>=8).mean()))
                       for k,mask in masks.items()}
        check(all(v['samples']>0 for v in report[key].values()),'missing weather mask')
        check(report[key]['open']['changed_at_8']>report[key]['sheltered']['changed_at_8'],'shelter failure')
    return report


def compare_reference(frame,reference,records):
    result = {}
    for key in ('near','under','fog','far'):
        sidecar = reference/(key+'.json')
        locked = sidecar.exists()
        if locked:
            record = json.loads(sidecar.read_text('utf-8-sig'))
            for field in ('build','eye','yaw','pitch','fov','scale','weather','hour','exposure','width','height','automatic','fog'):
                expected = records[key][field]
                observed = record.get(field)
                matches = observed==expected if isinstance(expected,(str,bool)) else (
                    observed is not None and np.shape(observed)==np.shape(expected) and
                    np.allclose(observed,expected,atol=.001,rtol=0))
                check(matches,key+' camera setting differs: '+field)
        target = reference/(key+'.png')
        report = difference(frame(key),target)
        report.update(camera_checked=locked,sha256=sha256(target.read_bytes()).hexdigest())
        first,second = [np.asarray(Image.open(p).convert('L'),dtype='f4') for p in (frame(key),target)]
        gradients = [np.hypot(*np.gradient(a)) for a in (first,second)]
        edges = [g>=18 for g in gradients]
        report['edge_iou'] = int((edges[0]&edges[1]).sum())/max(1,int((edges[0]|edges[1]).sum()))
        report['mean_luminance'] = [float(first.mean()),float(second.mean())]
        result[key]=report
    return result
