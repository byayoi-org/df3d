"""Non-destructive selection-local voxel overlays and immutable page reuse."""
from hashlib import sha256
from pathlib import Path
import os
import shutil
import numpy as np
from density import HALO


def overlay(grid,start,size,edits,slots):
    if not edits:
        return grid,set()
    start, size = np.asarray(start), np.asarray(size)
    final = {}
    for entry in edits:
        p, value = np.asarray(entry['at']), entry['word']
        if p.shape!=(3,) or p.dtype.kind not in 'iu' or np.any(p<start) or np.any(p>=start+size):
            raise ValueError('Edit outside the selected sample range')
        if type(value)!=int or not 0<=value<=65535 or (value&255)>=128+slots:
            raise ValueError('Invalid edit word')
        final[tuple(map(int,p))] = value
    # Always compare against the immutable native layer, never the last revision.
    result = grid
    touched = set()
    for cell,value in final.items():
        at = tuple(np.asarray(cell)-start+HALO)
        if grid[at]!=value:
            if result is grid:
                result = grid.copy()
            result[at] = value
            touched.add(cell)
    return result,touched


def filter_octet(area,slots=()):
    ids = area & 255
    structural = (ids>=128) & ((area&0xf00)!=0)
    ordinary = (ids>0) & (ids<128)
    density = np.where(ordinary,area>>8,0)
    # Keep continuous courses, including a single-cell beam crossing the octet.
    # Do not average the damage bit or orientation into a fictitious building.
    if structural.any():
        spans = sum(np.any(np.all(structural,axis=a)) for a in range(3))
        def rank(m):
            slot = int(m)-128
            roof = slot<len(slots) and slots[slot]['mapping']==2
            return (int(np.sum(structural & (ids==m))),roof,-int(m))
        material = max(np.unique(ids[structural]),key=rank)
        count,roof,_ = rank(material)
        if spans or structural.sum()>=4 or (roof and count>=2):
            group = area[structural & (ids==material)]
            damaged = np.count_nonzero(group&0x8000)*2>len(group)
            words,freq = np.unique(group[((group&0x8000)!=0)==damaged],return_counts=True)
            return int(words[freq.argmax()])
    if not density.any():
        return 0
    material = int(np.bincount(ids.ravel(),weights=density.ravel()).argmax())
    return material | (int(np.rint(density.mean()))<<8)


def propagate(parent,origin,child,child_origin,touched,slots=()):
    result = parent
    changed = set()
    for cell in {tuple(v//2 for v in p) for p in touched}:
        lo = np.asarray(cell)*2-child_origin+HALO
        area = child[tuple(slice(i,i+2) for i in lo)]
        if area.size!=8:
            raise ValueError('Missing child halo')
        word = filter_octet(area,slots)
        index = tuple(np.asarray(cell)-origin+HALO)
        if word!=parent[index]:
            if result is parent:
                result = parent.copy()
            result[index] = word
            changed.add(cell)
    return result,changed


def signature(grid,words,settings):
    digest = sha256(settings)
    digest.update(grid.tobytes())
    digest.update(words.tobytes())
    return digest.hexdigest()


def reuse(entry,old,dest,strict):
    paths = [entry['path']]+[entry[k]['path'] for k in ('far','near') if k in entry]
    for name in paths:
        paths_to_link = [name]
        if strict and entry['stats'].get('terrain'):
            paths_to_link.append(name+'.tri32')
        for path in paths_to_link:
            if Path(path).name!=path:
                raise ValueError('Unexpected page path')
            try:
                os.link(old/path,dest/path)
            except OSError:
                shutil.copyfile(old/path,dest/path)
