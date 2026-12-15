"""Append or undo a batch of local selection edits without changing the source archive."""
import argparse
import json
from pathlib import Path
import sys

sys.path.insert(0,str(Path(__file__).resolve().parents[1]/'.local'/'python'))
from render_region import generate
from worlds import LOCAL


def update(cache,snapshot,cell,word,radius,undo):
    path = (LOCAL/cache).resolve()
    if path.parent!=LOCAL.resolve():
        raise ValueError('Expected a viewer cache name')
    manifest = json.loads((path/'manifest.json').read_text('utf8'))
    if not snapshot or manifest.get('snapshot')!=snapshot or not manifest['selection']['collision']:
        raise ValueError('Expected current published collision snapshot')
    selection = manifest['selection']
    changes = manifest['edits']
    if undo:
        if not changes:
            raise ValueError('No local edit to undo')
        last = changes[-1].get('batch')
        if not last:
            changes.pop()
        else:
            changes = [c for c in changes if c.get('batch')!=last]
    else:
        if cell is None or not 0<=radius<=4:
            raise ValueError('Invalid brush')
        if type(word)!=int or not 0<=word<=65535:
            raise ValueError('Invalid brush word')
        from region import World
        from density import HALO
        voxel = World(selection['world'],selection['level'])
        # Read only the brush footprint and skip unchanged cells in the undo log.
        start = [v-radius for v in cell]
        raw = voxel.read(start,[radius*2+1]*3)
        active = {tuple(e['at']):e['word'] for e in changes}
        inside = False
        from itertools import product
        for d in product(range(-radius,radius+1),repeat=3):
            if sum(x*x for x in d)>radius*radius:
                continue
            at = [x+y for x,y in zip(cell,d)]
            if all(o<=v<o+s for v,o,s in zip(at,selection['origin'],selection['size'])):
                inside = True
                index = tuple(x+radius+HALO for x in d)
                if active.get(tuple(at),raw[index])==word:
                    continue
                changes.append(dict(at=at,word=word,batch=snapshot))
        if not inside:
            raise ValueError('Brush outside selection')
        if not changes or changes[-1].get('batch')!=snapshot:
            return manifest
    return generate(selection,path,manifest['quantized'],manifest['area'],manifest['detail'],
                    manifest.get('requested_levels',len(manifest['levels'])),manifest['wide'],manifest['strict'],
                    manifest['fog']['removed'],manifest['fog']['resistance'],changes,True,expected=snapshot,source_only=manifest.get('source_only',False))


if __name__=='__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('cache')
    parser.add_argument('snapshot')
    parser.add_argument('--at',nargs=3,type=int)
    parser.add_argument('--word',type=int,default=0)
    parser.add_argument('--radius',type=int,default=1)
    parser.add_argument('--undo',action='store_true')
    args = parser.parse_args()
    result = update(args.cache,args.snapshot,args.at,args.word,args.radius,args.undo)
    if result['snapshot']==args.snapshot:
        print('UNCHANGED')
