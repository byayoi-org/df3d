"""Building contours and deterministic neighbourhood rules, in sample coordinates."""
from collections import Counter, defaultdict
import numpy as np
from density import HALO

UP = np.array([0,1,0])
SIDES = np.array([[1,0,0],[0,0,-1],[-1,0,0],[0,0,1]])


def solids(samples):
    ids = samples & 255
    return np.where((ids>=128)&((samples&0xf00)!=0),ids,0)


def profile(samples, cells, corners, normal, attrs, winding, halo, slots):
    """Interpolate eaves against adjacent courses. Use the same corner rule on gables."""
    grid = solids(samples)
    roofs = np.zeros(256,bool)
    roofs[128:128+len(slots)] = [s['mapping']==2 for s in slots]
    cap = roofs[grid]
    cap[:, :-1] &= grid[:,1:]==0
    # The highest point of a straight ridge follows the vertical anchor of
    # its matching trim. Clamp below half a cell to avoid the next course.
    heights_by_slot = {}
    for k,slot in enumerate(slots):
        if slot['mapping']!=2:
            continue
        anchors = {r['type']:r['offset'][1] for r in slot['rules'] if r['parts']}
        rise = float(np.clip(anchors.get('RoofTop',.5),.05,.5))
        damage = abs(anchors.get('RoofBrokenTop',-.5))
        heights_by_slot[k+128] = (rise,max(0.,rise-damage))

    def ridge_axis(cell):
        if not cap[tuple(cell)]:
            return None
        near = cell+SIDES
        if cap[tuple((near+UP).T)].any():
            return None
        lower = cap[tuple((near-UP).T)]
        flat = cap[tuple(near.T)]
        for i,axis in enumerate((0,2)):
            if (lower[i] and lower[i+2]) or not (flat[i] or flat[i+2] or lower.any()):
                return axis
        return None

    def ridge_height(point,cell,axis):
        along = 2-axis
        adjacent = cell.copy()
        adjacent[along] += 1 if point[along]+halo>cell[along] else -1
        if grid[tuple(adjacent)] and ridge_axis(adjacent)!=axis:
            return point[1]
        ends = [cell,adjacent] if grid[tuple(adjacent)] else [cell]
        # Both owners evaluate the same height, even across a damaged/whole seam.
        h = np.mean([heights_by_slot[grid[tuple(p)]][int(samples[tuple(p)]>>15)] for p in ends])
        return cell[1]-halo+1+h

    faces = []
    channels = []
    for cell,quad,attr in zip(cells,corners.astype(float),attrs):
        broken = attr[3]>=8
        ridge = False
        if cap[tuple(cell)] and normal[1]>=0:
            axis = ridge_axis(cell)
            ridge = axis is not None
            for point in quad:
                if point[1]+halo!=cell[1]+1:
                    continue
                x,y,z = (point+halo).astype(int)
                heights = np.flatnonzero(cap[x-1:x+1,y-2:y+1,z-1:z+1].any(axis=(0,2)))-1
                if len(heights):
                    point[1] += heights.mean()
        if ridge and normal[1]>0:
            # Split the cap into two slopes sharing a raised ridge line.
            mid = cell[axis]-halo+.5
            patches = []
            for sign in (-1,1):
                half = quad.copy()
                inside = sign*(half[:,axis]-mid)<0
                opposite = np.array([np.argmin(np.sum((quad[:,[0,2]]-q[[0,2]])**2,axis=1)+
                                    10*(quad[:,axis]==q[axis])) for q in quad[inside]])
                half[inside] = (quad[inside]+quad[opposite])*.5
                half[inside,axis] = mid
                half[inside,1] = [ridge_height(v,cell,axis) for v in half[inside]]
                patches.append(half)
        else:
            patches = [quad]
        for patch in patches:
            ring = patch[[0,3,2,1] if winding[1]==3 else [0,1,2,3]]
            if broken:
                # Keep perimeter vertices welded to the intact course.
                # Scale damage to the actual split face; never invert a
                # narrow half-cap or move the perimeter of an intact neighbour.
                scale = np.linalg.norm(ring-np.roll(ring,1,axis=0),axis=1).min()
                center = ring.mean(axis=0)-normal*min(.25,.25*scale)
                tris = [[ring[i],ring[(i+1)%4],center] for i in range(4)]
            else:
                tris = [ring[[0,1,2]],ring[[0,2,3]]]
            if ridge and normal[1]==0 and normal[axis]==0:
                top = ring[ring[:,1]>cell[1]-halo+.01]
                if len(top)==2:
                    peak = top.mean(axis=0)
                    peak[1] = ridge_height(peak,cell,axis)
                    tris.append([top[0],top[1],peak])
            faces.extend(tris)
            channels.extend([attr]*len(tris))
    xyz = np.array(faces)
    n = np.cross(xyz[:,2]-xyz[:,0],xyz[:,1]-xyz[:,0])
    flip = n@normal<0
    xyz[flip] = xyz[flip,::-1]
    n[flip] *= -1
    norm = np.linalg.norm(n,axis=1)
    keep = norm>1.e-7
    p = xyz[keep].reshape(-1,3)
    return (p, np.repeat(n[keep]/norm[keep,None],3,axis=0),np.repeat(np.array(channels)[keep],3,axis=0),
            np.arange(len(p),dtype='<u4').reshape(-1,3))


def hashes(p, salt=0):
    x,y,z = p.astype('i8').T
    v = (x*73856093 ^ y*19349663 ^ z*83492791 ^ salt*2654435761) & 0xffffffff
    v = (v ^ (v>>16))*0x45d9f3b
    return (v ^ (v>>16)) & 0xffffffff


def decorations(samples, start, slots, spacing, origin):
    """A candidate belongs to the page containing its solid cell, never its halo."""
    grid = solids(samples)
    roof = np.zeros(256,bool)
    roof[128:128+len(slots)] = [s['mapping']==2 for s in slots]
    result,counts = defaultdict(list),Counter()
    inner = grid[HALO:-HALO,HALO:-HALO,HALO:-HALO]
    for kind in np.unique(inner):
        if not kind:
            continue
        slot = slots[int(kind)-128]
        cells = np.argwhere(inner==kind)+HALO
        used = np.zeros((len(slot['rules']),len(cells)),bool)
        for turn,forward in enumerate(SIDES):
            right = SIDES[(turn+1)%4]
            outside = cells+forward
            exposed = (grid[tuple(outside.T)]==0)&(samples[tuple(outside.T)]<32768)
            if roof[kind]:
                exposed |= grid[tuple((cells+UP).T)]==0
            owner = np.flatnonzero(exposed)
            if not len(owner):
                continue
            p = cells[owner]
            world = p+start-HALO
            def at(d):
                return grid[tuple((p+d).T)]
            up,down,left,r = at(UP),at(-UP),at(-right),at(right)
            over,foot = at(forward+UP),at(forward-UP)
            outer = (r==0)&(at(forward+right)==0)
            top,bot = up!=kind,down!=kind
            edge = (left!=kind)|(r!=kind)
            damage = samples[tuple(p.T)]>=32768
            rise_r,rise_l = at(right+UP)==kind,at(-right+UP)==kind
            drop_r,drop_l = at(right-UP)==kind,at(-right-UP)==kind
            gable = (at(forward)==0)&(at(forward+UP)==0)&(at(forward-UP)!=kind)
            ridge = (up==0)&~rise_r&~rise_l&(drop_l|drop_r|(left==0)|(r==0))
            if roof[kind]:
                ridge &= (at(forward+UP)!=kind)&(at(UP-forward)!=kind)
            tests = {
                'RoofTop':ridge,'RoofTopSmall':ridge&edge,
                'RoofSideLeft':top&gable&(rise_r|drop_l),'RoofSideRight':top&gable&(rise_l|drop_r),
                'RoofBottomSideLeft':bot&(left==0),'RoofBottomSideRight':bot&(r==0),
                'RoofBottom':bot,'RoofBrokenSideLeft':gable&(left==0),'RoofBrokenSideRight':gable&(r==0),
                'RoofBrokenTop':top,'SupportBeams':bot&(at(forward)==0)&((at(-forward)==kind)|edge),
                'MaterialEdgeTop':top,'MaterialEdgeTopCornerOuter':top&outer,
                'MaterialEdgeBottom':bot,'MaterialEdgeBottomCornerOuter':bot&outer,
                'MaterialEdgeLeft':left!=kind,'MaterialEdgeRight':r!=kind,'MaterialEdgeSideBoth':edge,
                'WallCornerOuter':outer,'WallCornerOuterSmall':outer&top,
                'WallCeilingCorner':over!=0,'WallCeilingCornerSmall':(over!=0)&edge,
                'WallCeilingCornerOuter':(over!=0)&outer,'WallCeilingCornerOuterSmall':(over!=0)&outer&top,
                'WallFloorCorner':foot!=0,'WallFloorCornerOuter':(foot!=0)&outer,
                'WallEndSide':(left==0)&(r==0),'VoxelEdgeSide':outer,
                'VoxelEdgeTop':up==0,'VoxelEdgeBottom':down==0,
                'Stairs':(foot==kind)&(at(UP-forward)==kind),
                'HangingCeilingEdge':bot&(over==0),'MaterialChangeTop':top&(up!=0),
                'MaterialChangeTopIn':top&(up!=0)&(over!=0),'MaterialChangeTopOut':top&(up!=0)&outer}
            for k,rule in enumerate(slot['rules']):
                name = rule['type']
                if rule['symmetric'] and turn>=2:
                    continue
                valid = tests[name] & (damage==rule['damage'])
                if name.startswith('Roof') and (not name.endswith(('Right','Left'))):
                    valid &= turn<2
                if rule['hide']:
                    valid &= ~(roof[up]|roof[over]|roof[at(UP*2)])
                unique = rule['limit'] or name in ('RoofTop','RoofTopSmall','RoofBrokenTop','RoofBottom')
                if unique:
                    valid &= ~used[k,owner]
                seed = hashes(world,4*k+turn)
                valid &= seed < rule['density']*2**32
                used[k,owner[valid]]=True
                vertical = name.endswith('Side') or name.startswith('WallCorner')
                begin,end = (bot,top) if vertical else (left!=kind,r!=kind)
                first,middle,last = rule['parts']
                for part,models,mask in [(0,first,begin),(1,middle,valid),(2,last,end)]:
                    if not models or (part!=1 and not rule['mode']):
                        continue
                    active = valid & mask
                    if part==1 and rule['mode']==2:
                        active &= ~((begin&bool(first))|(end&bool(last)))
                    pick = np.flatnonzero(active)
                    if not len(pick):
                        continue
                    order = world[pick,1] if vertical else world[pick]@right
                    choices = (order if rule['fixed'] else seed[pick])%len(models)
                    pos = (world[pick]+.5)*spacing+origin
                    dx,dy,dz = rule['offset']
                    pos += (forward*dx+UP*dy-right*dz)*spacing
                    # Euler limits are per axis in degrees. The quarter turn is around world Y.
                    jitter = np.stack([hashes(world[pick],16*k+turn*3+j+1) for j in range(3)],axis=1)
                    angles = np.deg2rad((jitter/2**31-1)*rule['rotation'])
                    angles[:,1] += turn*np.pi*.5
                    for j,model in enumerate(models):
                        take = choices==j
                        if take.any():
                            result[model].extend(np.column_stack((pos[take],angles[take])).round(5).tolist())
                    counts[name] += len(pick)
    return result,counts
