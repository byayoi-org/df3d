"""Compatible parent draws made from children with locked boundary rings."""
from collections import defaultdict
from struct import pack,unpack
import numpy as np


def merge(files,out):
    for layout in ((12,12,4,4,4,4,4,8,8),(12,12,4)):
        buffers = [[] for _ in layout]
        indices = []
        count = 0
        for f in files:
            n,length = unpack('<II',f.read(8))
            for size,buf in zip(layout,buffers):
                data = f.read(size*n)
                if len(data)!=size*n:
                    raise ValueError('Truncated draw')
                buf.append(data)
            idx = np.fromfile(f,'<u4',length)
            if len(idx)!=length or (idx>=n).any():
                raise ValueError('Invalid index')
            indices.append(idx+count)
            count += n
        index = np.concatenate(indices)
        out.write(pack('<II',count,len(index)))
        for buf in buffers:
            out.writelines(buf)
        index.tofile(out)


def parents(pages,directory):
    from contextlib import ExitStack
    groups = defaultdict(list)
    for page in pages:
        groups[page['parent']].append(page)
    result = []
    for key,children in groups.items():
        path = directory/(key+'.bin')
        with ExitStack() as stack, path.open('wb') as output:
            files = [stack.enter_context((directory/p['far']['path']).open('rb')) for p in children]
            merge(files,output)
        centers = np.array([p['center'] for p in children])
        center = centers.mean(axis=0)
        r = np.linalg.norm(centers-center,axis=1)+[p['radius'] for p in children]
        result.append(dict(path=path.name,center=center.tolist(),radius=float(r.max()),
                           bytes=path.stat().st_size,children=[p['path'] for p in children]))
    return result
