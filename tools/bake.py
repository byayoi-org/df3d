"""CPU reference bake. Layer 255 is padding, 254 explicitly marks unmapped input."""
import numpy as np

EMPTY, MISSING = 255, 254


def directions(y, layer):
    angle = np.arccos(np.clip(y, -1, 1)) * (2/np.pi)
    top = np.clip(angle * layer['top'][0] + layer['top'][1], 0, 1)
    bottom = np.clip((2-angle) * layer['bottom'][0] + layer['bottom'][1], 0, 1)
    return top, np.clip(1-top-bottom, 0, 1), bottom


def normalized(values, scale):
    """Cumulative rounding preserves the sum even at 4-bit precision."""
    total = np.cumsum(values, axis=-1)
    total = np.rint(total * scale / np.maximum(total[..., -1:], 1e-9))
    return np.diff(total, axis=-1, prepend=0).astype('u1')


def bake(normals, raw, underground, table, quantized=False, strict=False):
    count = len(raw)
    width = max(2,max(len(group) for group in table))
    ids = np.full((count, width * 3), EMPTY, 'u1')
    values = np.zeros_like(ids, dtype='f4')
    secondary = raw[:, 3:5] & (224 if quantized else 255)
    weights = np.column_stack((256-secondary.sum(axis=1), secondary)).astype('f4')/256
    if strict:
        from strict_bake import pack_inputs, unpack_inputs, strict_layers
        normals, raw, weights, underground = unpack_inputs(pack_inputs(normals,raw,underground))
    for i in range(3):
        for material in np.unique(raw[:, i]):
            group = table[material]
            index = np.flatnonzero((raw[:, i] == material) & (weights[:, i] > 0))
            if not len(index):
                continue
            region = np.where(underground[index], 2, 1)
            remaining = np.ones(len(index), 'f4')
            for j, layer in enumerate(group):
                mask = layer['mask']
                factor = np.ones(len(index), 'f4')
                if mask & 28:
                    parts = directions(normals[index, 1], layer)
                    if strict:
                        y = normals[index,1]
                        top = directions(np.maximum(y,0),layer)[0]
                        bottom = directions(np.minimum(y,0),layer)[2]
                        parts = top,np.clip(1-top-bottom,0,1),bottom
                    parts = [p for p,bit in zip(parts,(4,16,8)) if mask&bit]
                    factor = np.prod(parts,axis=0) if strict else sum(parts)
                if mask & 3:
                    factor *= ((region & mask)==(mask&3)) if strict else (region & mask)!=0
                # Resolve overlapping masks in table order within one raw material.
                portion = factor if strict else np.minimum(factor, remaining)
                remaining -= portion
                ids[index, width*i+j] = layer['index']
                values[index, width*i+j] = portion * weights[index, i]
            if strict:
                continue
            missing = index[remaining > .9999]
            ids[missing, width*i] = MISSING
            values[missing, width*i] = weights[missing, i]
    if strict:
        return strict_layers(ids,values)
    best = np.argsort(-values, kind='stable')[:, :4]
    ids = np.take_along_axis(ids, best, axis=1)
    values = np.take_along_axis(values, best, axis=1)
    ids[values <= 1.e-6] = EMPTY
    order = np.argsort(ids)
    ids = np.take_along_axis(ids, order, axis=1)
    weights = normalized(np.take_along_axis(values, order, axis=1), 255)
    ids[weights == 0] = EMPTY
    return ids, weights


def triangles(ids, weights, faces, quantized=False, strict=False):
    """Merge three sorted lists and split indexed vertices only at palette changes."""
    keys = ids[faces].reshape(-1, 12)
    if strict:
        keys[keys>=224]=EMPTY
    union = np.sort(keys)
    union[:, 1:][union[:, 1:] == union[:, :-1]] = EMPTY
    union.sort()
    records = np.column_stack((faces.reshape(-1).astype('<u4',copy=False), np.repeat(union.view('<u4'), 3, axis=0)))
    records, indices = np.unique(records.view('V16').ravel(), return_inverse=True)
    records = records.view('<u4').reshape(-1, 4)
    sources = records[:, 0]
    palette = records[:, 1:].copy().view('u1')
    mixes = np.zeros_like(palette)
    for i in range(4):
        col = np.argmax(palette == ids[sources, i:i+1], axis=1)
        mixes[np.arange(len(col)), col] += weights[sources, i]
    if strict:
        mixes = np.floor(mixes.astype('f4')/17+.5).astype('u1')*17
    elif quantized:
        mixes = normalized(mixes.astype('f4'), 15) * 17
    return sources, indices.astype('<u4').reshape(-1, 3), palette, mixes


def pack_triangles(ids, weights, faces, strict=True):
    """12 IDs, 36 nibbles, count and reserved byte for a 32-byte comparison record."""
    _, index, palette, mixes = triangles(ids, weights, faces, True, strict)
    result = np.zeros((len(index), 32), 'u1')
    result[:, :12] = palette[index[:, 0]]
    nibbles = mixes[index].reshape(-1, 36) // 17
    result[:, 12:30] = nibbles[:, ::2] | (nibbles[:, 1::2] << 4)
    result[:, 30] = (result[:, :12] < 224).sum(axis=1)
    if strict:
        result[result[:,30]==0,1]=2
    return result


def refine(points, normals, raw, faces, extent=None):
    """Split each undirected edge once. Attribute ties use material ID, not local index."""
    edges = np.sort(faces[:, [[0,1],[1,2],[2,0]]].reshape(-1, 2), axis=1)
    edges, remap = np.unique(edges, axis=0, return_inverse=True)
    if extent is None:
        active = np.ones(len(edges), bool)
    else:
        # Leave a one-cell guard along every page interface, including vertical seams.
        interior = np.all((points>1) & (points<np.asarray(extent)-1), axis=1)
        active = np.all(interior[edges], axis=1)
    selected = active[remap].reshape(-1,3)
    mask = selected @ np.array([1,2,4])
    indices = np.cumsum(active)+len(points)-1
    corners = np.column_stack((faces,indices[remap].reshape(-1,3)))
    # a b c, then ab bc ca. Retain the source winding in transition triangles.
    patterns = [
        [0,1,2], [0,3,2,3,1,2], [1,4,0,4,2,0], [3,1,4,0,3,4,0,4,2],
        [2,5,1,5,0,1], [0,3,5,3,1,2,3,2,5], [4,2,5,1,4,5,1,5,0],
        [0,3,5,3,1,4,5,4,2,3,4,5]]
    new_faces = np.concatenate([corners[mask==m][:,order].reshape(-1,3) for m,order in enumerate(patterns)])
    edges = edges[active]
    mid = points[edges].mean(axis=1)
    n = normals[edges].mean(axis=1)
    n /= np.maximum(np.linalg.norm(n, axis=1, keepdims=True), 1e-8)
    values = raw[edges].astype('i4')
    keys = values[:, :, :3].reshape(-1, 6)
    amounts = np.concatenate((256-values[:,:,3:5].sum(axis=2, keepdims=True),values[:,:,3:5]),axis=2).reshape(-1,6)
    for i in range(1,6):
        for j in range(i):
            same = keys[:,j] == keys[:,i]
            amounts[same,j] += amounts[same,i]
            amounts[same,i] = 0
    indices = np.argsort(-amounts * 256 + keys)[:, :3]
    attrs = np.zeros((len(n),8), 'u1')
    attrs[:,:3] = np.take_along_axis(keys,indices,axis=1)
    attrs[:,3:5] = np.take_along_axis(amounts,indices,axis=1)[:,1:]//2
    # Pick a real endpoint even at a mixed area seam, independent of page-local indices.
    region = values[:,:,6] + 256*values[:,:,7]
    attrs[:,6:8] = values[np.arange(len(edges)),region.argmax(axis=1),6:8]
    return (np.vstack((points,mid)), np.vstack((normals,n)), np.vstack((raw,attrs)), new_faces.astype('<u4'))


def simplify(p,n,r,f,extent):
    """Collapse interior clusters only. Preserve all interface vertices and material seams."""
    movable = np.all((p>2)&(p<np.asarray(extent)-2),axis=1)
    key = np.column_stack((np.floor(p/2),r[:,0],r[:,6:8],np.sign(n),
                           np.where(movable,-1,np.arange(len(p)))))
    _,src,remap = np.unique(key,axis=0,return_index=True,return_inverse=True)
    faces = remap.ravel()[f]
    keep = np.all(faces!=np.roll(faces,1,axis=1),axis=1)
    return p[src],n[src],r[src],faces[keep].astype('<u4')


def merge_runs(points,attrs,axis,extent):
    """Join contiguous coplanar wall strips with identical texture and edge state."""
    quads = points.reshape(-1,4,3)
    u,v = (axis+1)%3,(axis+2)%3
    lo = quads[:,0]
    eligible = np.all((lo>1)&(lo<extent-2),axis=1) & ((attrs[:,1]&5)==0)
    if not eligible.any():
        return points,attrs
    # Preserve every open boundary, material transition, damaged edge and roof.
    ids = np.flatnonzero(eligible)
    order = np.lexsort((lo[ids,u],lo[ids,v],lo[ids,axis]))
    ids = ids[order]
    match = ((np.diff(lo[ids],axis=0)==np.eye(3)[u]).all(axis=1)&
             (attrs[ids[:-1]]==attrs[ids[1:]]).all(axis=1))
    begin = ids[np.r_[True,~match]]
    end = ids[np.r_[~match,True]]
    quads[begin,1:3,u] = quads[end,1:3,u]
    keep = np.r_[np.flatnonzero(~eligible),begin]
    return quads[keep].reshape(-1,3),attrs[keep]


def buildings(samples, halo=3, slots=None, far=False):
    """Emit clockwise quads at occupied/empty transitions, including cross-page neighbours."""
    ids = samples & 255
    occupied = (ids >= 128) & ((samples & 0x0f00) != 0)
    cells = np.argwhere(occupied[halo:-halo,halo:-halo,halo:-halo]) + halo
    for axis in range(3):
        u, v = (axis+1)%3, (axis+2)%3
        axes = np.eye(3,dtype='i4')
        for sign in [-1,1]:
            normal = axes[axis]*sign
            selected = cells[~occupied[tuple((cells+normal).T)]]
            if not len(selected):
                continue
            origin = selected - halo + np.maximum(normal, 0)
            du, dv = axes[u], axes[v]
            corners = np.array([np.zeros(3),du,du+dv,dv])
            points = (origin[:,None,:]+corners).reshape(-1,3)
            shape = (len(selected),4)
            attr = np.zeros(shape,'u1')
            attr[:,0] = ids[tuple(selected.T)] - 128
            # A buried interface stays closed. Mark exposed changes along the face.
            for i,step in enumerate((-du,-dv,du,dv)):
                neighbour = selected + step
                edge = ~occupied[tuple(neighbour.T)] | occupied[tuple((neighbour+normal).T)]
                if slots is not None:
                    edge |= ids[tuple(neighbour.T)] != ids[tuple(selected.T)]
                attr[:,1] |= edge.astype('u1') << i
            attr[:,2] = axis
            attr[:,3] = samples[tuple(selected.T)] >> 12
            winding = [0,3,2,0,2,1] if sign>0 else [0,1,2,0,2,3]
            index = np.arange(len(selected))[:,None]*4 + winding
            if slots is not None:
                from architecture import profile
                shaped = np.array([s['mapping']==2 for s in slots])[attr[:,0]] | (attr[:,3]>=8)
                if shaped.any():
                    yield profile(samples,selected[shaped],points.reshape(-1,4,3)[shaped],normal,
                                  attr[shaped],winding,halo,slots)
                    points = points.reshape(-1,4,3)[~shaped].reshape(-1,3)
                    attr = attr[~shaped]
                    index = np.arange(len(attr))[:,None]*4 + winding
            if far and len(points):
                points,attr = merge_runs(points,attr,axis,np.array(samples.shape)-2*halo)
                index = np.arange(len(attr))[:,None]*4 + winding
            if len(points):
                yield points, np.tile(normal, (len(points),1)), np.repeat(attr,4,axis=0), index.astype('<u4')
