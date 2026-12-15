"""Regression checks for the v3 gap report. Uses the viewer's local read-only inputs."""
import json
from pathlib import Path
import sys
import tempfile
import unittest
from hashlib import sha256

import numpy as np

sys.path.insert(0,str(Path(__file__).resolve().parents[1]/'tools'))
from worlds import LOCAL
from region import World
from edits import overlay,propagate,filter_octet
from surface_field import crossings
from placements import rotation,euler,load
from visibility import basis
from render_region import generate
from update_world import update
from water import local_patch
from architecture import decorations
from bake import buildings


class Regression(unittest.TestCase):
    def test_parent(self):
        top = World()
        origin = np.array([10112,1520,10112])
        size = np.array([256]*3)
        grid = top.read(origin,size)
        pos = [10250,1620,10238]
        self.assertEqual(grid[tuple(pos-origin+3)],0)
        for words in ([0],[0x779d,0,0],[0,0xff56,0]):
            child,touched = overlay(grid,origin,size,[dict(at=pos,word=w) for w in words],86)
            self.assertIs(child,grid)
            self.assertFalse(touched)
            for lod in (1,2,3):
                start = origin//(1<<lod)
                parent = World(top.name,6-lod).read(start,size//(1<<lod))
                child,touched = propagate(parent,start,child,origin//(1<<(lod-1)),touched)
                self.assertIs(parent,child)
                if lod==1:
                    self.assertEqual(child[tuple(np.array(pos)//2-start+3)],29853)

    def test_filter(self):
        a = np.zeros((2,2,2),'<u2')
        a[0,0,:]=0x779d
        self.assertEqual(filter_octet(a),0x779d)
        a[0,0,1]=0xf79d
        self.assertEqual(filter_octet(a),0x779d)
        a[0,0,0]=0xf79d
        self.assertEqual(filter_octet(a),0xf79d)
        a[:]=0
        a[0,0,0]=0xff56
        parent=np.zeros((8,)*3,'<u2')
        parent[3,3,3]=0x2056
        out,delta=propagate(parent,np.zeros(3,int),np.pad(a,3),np.zeros(3,int),{(0,0,0)})
        self.assertIs(out,parent)
        self.assertFalse(delta)

    def test_faces(self):
        a=np.array([[[0.,0.,0.],[0.,0.,1.],[1.,1.,0.]],
                    [[1.,1.,0.],[0.,0.,1.],[1.,1.,1.]]])
        for axis in (0,1):
            ids,w,p=crossings(a,axis)
            np.testing.assert_allclose(p[:,0],p[:,1])
            np.testing.assert_allclose(w.sum(1),1.)
            self.assertEqual(len(np.unique(p,axis=0)),4)

    def test_scene(self):
        info=json.loads((LOCAL/'library.json').read_text('utf8'))
        scene=json.loads((LOCAL/'scene.json').read_text('utf8'))
        with tempfile.TemporaryDirectory() as d:
            instances,lights,stats=load(World(),[5056.,760.,5056.],[128.]*3,info,scene,Path(d))
            self.assertEqual(stats['count'],829)
            self.assertEqual(stats['checked'],97)
            self.assertEqual(stats.get('unmapped',0),0)
            self.assertEqual(stats['fixtures']+stats['proxy']+stats['nonvisual'],829)
            self.assertEqual(len(lights),41)
            self.assertEqual(len(instances['broadleaf']),96)
            self.assertTrue(np.all(np.isfinite(lights)))
            from fixtures import shapes
            self.assertFalse(shapes('prop_fogger_lightplant_01_ground_b'))
            self.assertNotIn('ember',[p[0] for p in shapes('lantern_wall_off')])
            self.assertIn('ember',[p[0] for p in shapes('prop_lantern_wall_on_craftable')])
        # Cross-check against an independently stored float quaternion.
        np.testing.assert_allclose(rotation(0xc529ba32),[.1129,-.1524,-.0685,.9795],atol=.002)
        for packed in [0xc0000000,0x400001ff,0x40000200,0xc00ffc00]:
            m=basis(np.array([euler(rotation(packed))]))[0]
            np.testing.assert_allclose(m@m.T,np.eye(3),atol=1.e-6)

    def test_junctions(self):
        slots=json.loads((LOCAL/'scene.json').read_text('utf8'))['slots']
        grid=np.zeros((22,16,18),'<u2')
        grid[4:18,6,9]=0x77c9
        grid[11,6,5:10]=0x77c9
        grid[4:18,8,10]=0x77cc
        grid[11,8,10]=0xf7cc
        for k in range(5):
            grid[8+k,4+k,7]=0x77cc
        def geometry(box,x):
            result=[]
            for p,n,attrs,faces in buildings(box,slots=slots):
                for tri in faces.reshape(-1,3):
                    result.append(tuple((p[tri]+[x,0,0]).round(5).ravel()))
            return result
        self.assertCountEqual(geometry(grid,0),geometry(grid[:14],0)+geometry(grid[8:],8))
        def props(box,x):
            rows,_=decorations(box,np.array([x,0,0]),slots,.5,[0,0,0])
            return [(name,*pos) for name,poses in rows.items() for pos in poses]
        self.assertCountEqual(props(grid,0),props(grid[:14],0)+props(grid[8:],8))

    def test_patch_mass(self):
        cells={(4,4):[(5.5,2.5),(8.,1.)]}
        mask=np.zeros((10,10,10),bool)
        mask[:,2,:]=True
        mask[:,6,:]=True
        patch=local_patch(cells,mask,{(4,4,4)},np.zeros(3,int),np.zeros(3,int),np.array(mask.shape),np.zeros(3))
        self.assertEqual(patch['volume'],3.5*.125)
        self.assertEqual(sum(v for _,_,_,row in patch['columns'] for _,v in row),3.5)
        self.assertFalse(cells)

    def test_published_roundtrip(self):
        selection=json.loads((LOCAL/'region.json').read_text('utf8'))
        selection.update(origin=[10112,1520,10112],size=[96,88,80],collision=True)
        with tempfile.TemporaryDirectory(dir=LOCAL) as d:
            dest=Path(d)
            first=generate(selection,dest,detail=False,publish=True)
            def signature(m):
                folder=dest/m['snapshot']
                names=[p['path'] for layer in m['levels'] for p in layer['pages']]
                names+=['visibility.rgba','surface.rgba','surface-normal.rgba','height.f32','shelter.f32','water.bin','instances.bin',
                        'lighting.blocks','bounce.rgba16','glow.rgba16','direction.rgba16','near-bounce.rgba16','hits.bin']
                return (m['digest'],{n:sha256((folder/n).read_bytes()).hexdigest() for n in names})
            baseline=signature(first)
            def apply(prev,at=None,word=0,radius=0):
                return update(dest.name,prev['snapshot'],at,word,radius,at is None)
            point=[10176,1558,10122]
            original=int(World().read(point,(1,1,1))[3,3,3])
            no_op=apply(first,point,original)
            self.assertEqual(no_op['snapshot'],first['snapshot'])
            self.assertEqual(len(list(dest.glob('revision-*'))),1)
            dig=apply(no_op,point)
            self.assertGreater(dig['net_edits'],0)
            self.assertNotEqual(signature(dig),baseline)
            restored=apply(dig,point,original)
            self.assertEqual(restored['net_edits'],0)
            self.assertEqual(signature(restored),baseline)
            brush=apply(restored,point,0,2)
            self.assertGreater(brush['net_edits'],1)
            undone=apply(brush)
            self.assertEqual(signature(undone),baseline)
            second=apply(undone)
            self.assertEqual(signature(second),signature(dig))
            self.assertEqual(signature(apply(second)),baseline)


if __name__=='__main__':
    unittest.main()

