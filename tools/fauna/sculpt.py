"""Offline animal sculpting. Coordinates are (forward, up, lateral) until export."""
import numpy as np
from scipy.interpolate import CubicSpline
from scipy.ndimage import map_coordinates, gaussian_filter
from skimage.measure import marching_cubes
from fast_simplification import simplify


def rgb(c):
    return np.frombuffer(bytes.fromhex(c), np.uint8).astype(float) if isinstance(c, str) else np.asarray(c)


def mix(a, b, t):
    return rgb(a) + (rgb(b) - rgb(a)) * np.clip(t, 0, 1)[..., None]


def unit(v):
    return v / np.maximum(1e-10, np.linalg.norm(v, axis=-1, keepdims=True))


class Sculpture:
    def __init__(self):
        self.parts = []
        self.forms = []
        self.rng = np.random.default_rng(1297)

    def mass(self, center, size, slope=0, blend=.045):
        """Blend an ellipsoid into the skin. Slope in degrees, in the sagittal plane."""
        self.forms.append((np.array(center), np.broadcast_to(size, (3,)), np.radians(slope), blend))

    def limb(self, path, blend=.025):
        """A smooth chain of tapered segments, each node is x,y,z,radius."""
        for a, b in zip(path, path[1:]):
            self.forms.append((np.array(a[:3]), np.array(a[3]), np.array(b), blend))

    def skin(self, paint, step=.012, triangles=7000, finish=.84, relief=None):
        # Evaluate only local bounding boxes to keep the authoring pass small.
        boxes = []
        for p, r, a, k in self.forms:
            if r.ndim == 0:
                d = max(r, a[3]) + k + step*3
                boxes.append((np.minimum(p, a[:3])-d, np.maximum(p, a[:3])+d))
            else:
                x, y, z = r
                c, s = abs(np.cos(a)), abs(np.sin(a))
                d = np.array([x*c+y*s, x*s+y*c, z]) + k*1.7 + step*3
                boxes.append((p-d, p+d))
        origin, end = np.min(boxes, axis=(0, 1)), np.max(boxes, axis=(0, 1))
        field = np.full(np.ceil((end-origin)/step).astype(int)+1, 2, np.float32)
        for (p, r, a, k), (lo, hi) in zip(self.forms, boxes):
            sl = tuple(slice(int(l), int(h)+1) for l, h in zip((lo-origin)/step, (hi-origin)/step))
            x, y, z = [(v.astype(np.float32)*step+float(o)) for v, o in zip(np.ogrid[sl], origin-p)]
            if r.ndim == 0:
                u, v, w = a[:3]-p
                t = np.clip((x*u+y*v+z*w)/(u*u+v*v+w*w), 0, 1)
                d = np.sqrt((x-t*u)**2+(y-t*v)**2+(z-t*w)**2) - (r+(a[3]-r)*t)
            else:
                c, s = np.cos(a), np.sin(a)
                local = [(x*c+y*s)/r[0], (y*c-x*s)/r[1], z/r[2]]
                length = np.sqrt(sum(i*i for i in local))
                gradient = np.sqrt(sum((i/axis)**2 for i, axis in zip(local, r)))
                d = (length-1)*length/np.maximum(.0001, gradient)
                d = np.where(length < .5, -.5*min(r), d)
            old = field[sl]
            old[:] = np.minimum(old, d) - np.maximum(0, k-np.abs(old-d))**2/(4*k)
        self.forms.clear()
        if relief:
            i = np.where(np.abs(field) < .035)
            field[i] += relief(*(origin[:, None]+np.asarray(i)*step))
        # Keep feet in contact with the floor.
        np.maximum(field, -origin[1]-np.arange(field.shape[1])[None, :, None]*step, out=field)
        verts, faces, _, _ = marching_cubes(field, 0, allow_degenerate=False)
        verts, faces = simplify(verts, faces, target_count=min(len(faces), triangles))
        # Sample normals and cavity shading before throwing away the high resolution surface.
        normals = unit(np.stack([map_coordinates(np.gradient(field, axis=i), verts.T,
                                                 order=1, mode="nearest") for i in range(3)], axis=1))
        smoothed = gaussian_filter(np.clip(field, -.09, .09), .032/step)
        cavity = map_coordinates(smoothed, verts.T, order=1, mode="nearest")
        verts = verts*step+origin
        albedo = paint(*verts.T) if callable(paint) else rgb(paint)
        albedo = albedo * (np.clip(.96+cavity*5, .58, 1.07) * (.94+.06*normals[:, 1]))[:, None]
        self.add(verts, faces, albedo, finish, normals)

    def add(self, verts, faces, color, finish=.78, normals=None):
        verts, faces = np.asarray(verts), np.asarray(faces)
        a, b, c = verts[faces].transpose(1, 0, 2)
        cross = np.cross(b-a, c-a)
        if normals is None:
            normals = np.zeros_like(verts)
            for i in range(3):
                np.add.at(normals, faces[:, i], cross)
            normals = unit(normals)
        elif (normals[faces[:, 0]]*cross).sum() < 0:
            faces = faces[:, ::-1]
        rgba = np.empty((len(verts), 4))
        rgba[:, :3] = rgb(color)
        rgba[:, 3] = finish*255
        self.parts.append((verts, normals, rgba, faces))

    def stroke(self, path, color, finish=.78, sides=9, segments=3, axis=None):
        """Sweep round or elliptical sections along a cubic curve, with a transported frame."""
        path = np.array(path, dtype=float)
        count = (len(path)-1)*segments+1
        curve = CubicSpline(np.arange(len(path)), path, bc_type='natural')
        t = np.linspace(0, len(path)-1, count)
        centers = curve(t)[:, :3]
        radii = np.maximum(curve(t)[:, 3:], .0001)
        tangents = unit(curve(t, 1)[:, :3])
        if axis is None:
            axis = np.eye(3)[np.argmin(abs(tangents[0]))]
        rings = []
        angle = np.arange(sides)*2*np.pi/sides
        for p, normal, r in zip(centers, tangents, radii):
            v = unit(np.cross(normal, axis))
            axis = np.cross(v, normal)
            rings.append(p + np.outer(np.cos(angle)*r[0], axis) + np.outer(np.sin(angle)*r[-1], v))
        i = np.arange(sides*(count-1))
        j = i + 1 - (i % sides == sides-1)*sides
        f = np.vstack([np.stack([i, j, i+sides], 1), np.stack([j, j+sides, i+sides], 1)])
        edge = np.arange(1, sides-1)
        cap = np.stack([edge*0, edge+1, edge], 1)
        f = np.vstack([f, cap, cap[:, ::-1]+sides*(count-1)])
        col = color
        if isinstance(color, tuple):
            col = mix(*color, np.repeat(t/t[-1], sides))
        self.add(np.concatenate(rings), f, col, finish)

    def oval(self, p, r, color, slope=0, finish=.74, sides=12, rings=8):
        a = np.radians(slope)
        along = np.array([np.cos(a), np.sin(a), 0])
        up = np.array([-along[1], along[0], 0])
        x, y, z = np.broadcast_to(r, (3,))
        path = [(*((along*(x*np.sin(t)))+p), y*np.cos(t), z*np.cos(t))
                for t in np.linspace(-np.pi/2, np.pi/2, rings+1)]
        self.stroke(path, color, finish, sides, 1, up)

    def eye(self, p, size, iris="9f642d", facing=.58, pupil=.59):
        x, y, z = p
        side = np.sign(z)
        def dot(shift, h, r, col, rough):
            self.oval((x+size*shift*facing, y+h*size, z+side*shift*size*np.sqrt(1-facing**2)),
                      r*size, col, finish=rough)
        dot(-.35, 0, 1.19, "2e1e1a", .62)
        dot(-.06, 0, 1, "171419", .17)
        dot(.25, 0, .77, iris, .20)
        dot(.47, .02, pupil, "0d0d12", .12)
        dot(.92, .32, .141, "fffbec", .18)

    def ear(self, base, tip, width, outer, inner, rounded=False):
        # Cup-shaped ears with a rolled rim and a recessed, pigmented center.
        forward = unit(np.subtract(tip, base))
        normal = unit(np.array([1., .12, np.sign(tip[2])*.37]))
        side = unit(np.cross(forward, normal))
        normal = np.cross(side, forward)
        vertices, colors, faces = [], [], []
        steps = 12
        for i in range(steps+1):
            t = i / steps
            w = width * (.05 + np.sin(np.pi*(.12+.88*t))**(.56 if rounded else 1.13)) * (1 if rounded else 1.2-.65*t)
            for j in range(20):
                s, c = np.sin(j*np.pi/10), np.cos(j*np.pi/10)
                depth = .38*c - .52*max(0, c)**3
                vertices.append((1-t)*np.array(base)+t*np.array(tip)+w*(s*side+depth*normal))
                colors.append(mix(outer, inner, (c-.2)*2*np.sin(t*np.pi)**.45))
                if i:
                    q, f = i*20+j, i*20+(j+1)%20
                    faces.extend([(q-20, f-20, q), (f-20, f, q)])
        self.add(vertices, faces, colors)

    def export(self, dest, length):
        p, n, c, f = zip(*self.parts)
        offsets = np.cumsum([0]+[len(v) for v in p[:-1]])
        faces = np.concatenate([a+i for a, i in zip(f, offsets)])
        verts = np.concatenate(p)
        normals = unit(np.concatenate(n))
        verts[:, 0] -= (verts[:, 0].min()+verts[:, 0].max())*.5
        verts[:, 1] -= verts[:, 1].min()
        verts *= length / np.ptp(verts[:, 0])
        assert np.isfinite(verts).all() and np.isfinite(normals).all()
        # Swapping X and Z also changes outward CCW triangles to Godot clockwise.
        with dest.open('wb') as f:
            np.array([len(verts), faces.size], '<u4').tofile(f)
            verts[:, ::-1].astype('<f4').tofile(f)
            normals[:, ::-1].astype('<f4').tofile(f)
            np.clip(np.concatenate(c), 0, 255).astype('u1').tofile(f)
            faces.astype('<i4').tofile(f)
