import json
from pathlib import Path
from struct import unpack_from
import subprocess
import sys
import unittest

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'tools'))
from bake import bake, buildings, directions, pack_triangles, refine, triangles
from region import World
from render_tables import decode
from worlds import LOCAL, WORKER


class RenderingTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.info = json.loads((LOCAL/'library.json').read_text('utf-8'))
        cls.tables = decode(cls.info, World().record['guid'])
        cls.brushes = bytearray()
        with (LOCAL/'assets.bin').open('rb') as stream:
            for key in ('soil','rock','ramp'):
                item = cls.info['models'][cls.info['brushes'][key]]
                stream.seek(item['offset'])
                cls.brushes.extend(stream.read(int(np.prod(item['size']))))

    def stack(self, tiles):
        raw = subprocess.check_output([WORKER,'stack'], input=self.brushes+tiles.tobytes())
        n, length = unpack_from('<II', raw)
        values = np.frombuffer(raw, '<f4', n*10, 8)
        return (values[:3*n].reshape(-1,3),values[3*n:6*n].reshape(-1,3),values[6*n:].reshape(-1,4),
                np.frombuffer(raw, '<u4', length, 8+40*n).reshape(-1,3))

    def test_near_wall_style_independence(self):
        tiles = np.zeros((3,18,18,4),'u1')
        tiles[1,2,2] = [2,9,0,6]
        tiles[1,14,14] = [2,9,0,0]
        p,n,a,_ = self.stack(tiles)
        mask = p[:,0]<4
        self.assertEqual(mask.sum(),450)
        tiles[1,14,14,2] = 9
        q,m,b,_ = self.stack(tiles)
        np.testing.assert_array_equal(p,q)
        np.testing.assert_array_equal(n,m)
        np.testing.assert_array_equal(a[mask],b[mask])
        self.assertTrue((b[mask,0] == 9+(6<<10)).all())
        self.assertTrue((b[~mask,0] == 297).all())
        tiles[1,2,2,3] = 0
        self.assertTrue((self.stack(tiles)[2][mask,0] == 9).all())

    def test_column_has_one_owner_and_cut_caps(self):
        tiles = np.zeros((3,18,18,4),'u1')
        tiles[1:,2,2] = [2,9,0,6]
        low = self.stack(tiles)
        high = self.stack(np.roll(tiles,-1,axis=0))
        faces = np.concatenate([low[0][low[3]],high[0][high[3]]+[0,1,0]])
        centroid = faces.mean(axis=1)
        interior = np.max(abs(centroid[:,[0,2]]-1.5),axis=1)<.25
        self.assertFalse(np.any(interior & (centroid[:,1]>.5) & (centroid[:,1]<1.5)))
        self.assertEqual(len(np.unique(np.round(centroid,6),axis=0)),len(centroid))
        tiles[2] = 0
        p,n,_,_ = self.stack(tiles)
        self.assertTrue(np.any((p[:,1]>.98)&(n[:,1]>.95)))

    def test_86_and_underground(self):
        table = self.tables['layers']
        np.testing.assert_allclose(directions(np.sqrt(.5), table[86][0]), [.5,.5,0], atol=1e-6)
        ns = np.array([[0,1,0],[.70710678,.70710678,0],[1,0,0],[0,-1,0]]*2)
        raw = np.zeros((8,8),'u1')
        raw[:,0] = 86
        ids,w = bake(ns,raw,np.arange(8)>=4,table)
        self.assertEqual(ids[:,0].tolist(),[159,159,161,160,162,164,164,163])
        self.assertEqual(ids[1,1],161)
        self.assertTrue(np.all(abs(w[1,:2].astype(int)-128)<=1))
        self.assertTrue((w.sum(axis=1)==255).all())
        raw[:,1]=90
        raw[:,3]=31
        ids,_=bake(ns,raw,np.zeros(8,bool),table,True)
        self.assertNotIn(171,ids)

    def test_full_triangle_palette(self):
        ids = np.arange(12,dtype='u1').reshape(3,4)
        w = np.tile([60,65,65,65],(3,1)).astype('u1')
        f = np.array([[0,1,2],[2,1,0]],'<u4')
        packed = pack_triangles(ids,w,f)
        self.assertEqual(packed.shape,(2,32))
        np.testing.assert_array_equal(packed[0,:12],np.arange(12))
        self.assertEqual(packed[0,30],12)
        src, index, palette, mixes = triangles(ids,w,f)
        self.assertEqual(len(src),3)
        np.testing.assert_array_equal(src[index],f)
        self.assertTrue((mixes.sum(axis=1)==255).all())
        np.testing.assert_array_equal(palette[0],np.arange(12))

    def test_special_occupancy_and_winding(self):
        samples = np.zeros((9,9,9),'<u2')
        samples[4,4,4]=0x779d
        samples[5,4,4]=0x77cc
        from density import evaluate
        self.assertEqual(len(evaluate(samples, "terrain")[2]),0)
        parts = list(buildings(samples))
        self.assertEqual(sum(len(i) for *_,i in parts),10)
        self.assertEqual(set(np.concatenate([a[:,0] for _,_,a,_ in parts])), {29,76})
        self.assertEqual(len(self.tables['buildings']),86)
        self.assertTrue(self.tables['buildings'][76]['roof'])
        for p,n,_,f in parts:
            a,b,c = p[f.reshape(-1,3)].transpose(1,0,2)
            self.assertTrue((np.cross(c-a,b-a)*n[f[:,0]][0]).sum(axis=1).min()>0)
        samples[6,4,4]=0x779d
        self.assertEqual(sum(len(i) for *_,i in buildings(samples)),9)

    def test_shared_refinement(self):
        p = np.array([[0,0,0],[0,0,1],[1,0,0],[1,0,1]],'f4')
        raw = np.zeros((4,8),'u1')
        raw[:,0] = [1,3,4,6]
        q,n,r,f = refine(p,np.tile([0.,1,0],(4,1)),raw,np.array([[0,1,2],[2,1,3]],'<u4'))
        self.assertEqual((len(q),len(f)),(9,8))
        self.assertEqual(sum((q==[.5,0,.5]).all(axis=1)),1)
        self.assertEqual(r[(q==[.5,0,.5]).all(axis=1)][0,:4].tolist(),[3,4,0,128])

    def test_transition_boundary(self):
        # A coplanar strip touches two guarded page borders, with interior midpoints.
        from density import evaluate
        samples = np.zeros((14,14,14),'<u2')
        samples[:,:7]=0xff56
        p,n,f,r=evaluate(samples)
        q,m,raw,index=refine(p,n,r,f,(8,8,8))
        self.assertGreater(len(q),len(p))
        self.assertTrue(((q[len(p):] > 1) & (q[len(p):] < 7)).all())
        np.testing.assert_array_equal(m[:len(n)],n)
        np.testing.assert_array_equal(raw[:len(n)],r)
        a,b,c=q[index].transpose(1,0,2)
        areas=np.cross(c-a,b-a)[:,1]/2
        self.assertTrue((areas>0).all())
        self.assertAlmostEqual(areas.sum(),64)
        edges=np.sort(index[:,[[0,1],[1,2],[2,0]]].reshape(-1,2),axis=1)
        pairs,counts=np.unique(edges,axis=0,return_counts=True)
        self.assertEqual(int((counts==1).sum()),32)
        self.assertEqual(counts.max(),2)

    def test_world_bounce_and_wide_neighbourhood(self):
        from render_region import irradiance
        from density import evaluate
        grid=np.zeros((6,4,4),'u1')
        grid[0]=199
        grid[2]=1
        light=irradiance(grid,self.tables['buildings'])
        self.assertTrue(np.any(light[1,:,:,:3]))
        grid[0]=0
        baseline=irradiance(grid,self.tables['buildings'])
        np.testing.assert_array_equal(light[3:],baseline[3:])
        self.assertTrue(np.any(light[1]!=baseline[1]))
        samples=np.zeros((10,10,10),'<u2')
        samples[:,:5]=0xff01
        samples[3,:5]=0xff02
        p,n,f,r=evaluate(samples)
        q,m,i,b=evaluate(samples,"mesh-wide")
        for a,c in zip((p,n,f),(q,m,i)):
            np.testing.assert_array_equal(a,c)
        self.assertTrue(np.any(r!=b))

    def test_fog_partition(self):
        guid = World().record['guid']
        s = World(guid+':fog').read((9744,1568,9408),(96,)*3)[3:-3,3:-3,3:-3]
        ids, counts = np.unique(s,return_counts=True)
        self.assertEqual(dict(zip(ids,counts)),{0:354249,8:396690,69:133797})
        self.assertEqual(self.tables['fog'][69]['level'],7)
        self.assertNotEqual(self.tables['fog'][69]['removal'],0)


if __name__ == '__main__':
    unittest.main()
