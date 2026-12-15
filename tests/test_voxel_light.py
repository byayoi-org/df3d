import json
from pathlib import Path
import sys
import tempfile
import unittest

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parents[1]/'tools'))
sys.path.insert(0, str(Path(__file__).resolve().parents[1]/'analysis'))
from architecture import decorations
from bake import bake, buildings, pack_triangles, refine, simplify
from density import evaluate
from edits import overlay,propagate,signature
import medium
from radiance import trace, occupied, sky_view, Textures, hit_material
from region import World
from render_tables import decode, load_atmosphere
from scene_assets import load, RULES
from strict_bake import pack_inputs, unpack_inputs, secondary_bytes, strict_layers
from water import columns, water_tiles
from worlds import LOCAL


class Review(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.world = World()
        cls.info = json.loads((LOCAL/'library.json').read_text('utf8'))
        cls.tables = decode(cls.info,cls.world.record['guid'])
        cls.mapping = cls.tables['fog']
        cls.scene = load(cls.info['worlds'])

    def test_area_before_interpolation(self):
        grid = np.zeros((14,14,14),'<u2')
        grid[:,:7] = 0xff56
        grid[:,10] = 0x779d
        words = np.zeros_like(grid)
        words[:,6,:] = 8 | (8<<8)
        for operation in ['terrain','terrain-wide']:
            p,n,t,r = evaluate(grid,operation,words)
            ground = p[:,1]<6
            self.assertTrue(ground.any())
            self.assertTrue((r[ground,6:]==8).all())
            self.assertTrue((r[~ground,6:]==0).all())
            q,m,f,s = evaluate(grid,operation,np.zeros_like(words))
            for a,b in ((p,q),(n,m),(t,f),(r[:,:6],s[:,:6])):
                np.testing.assert_array_equal(a,b)
            points,_,data,_ = refine(p,n,r,t,(8,8,8))
            self.assertTrue((data[points[:,1]<6,7]==8).all())

    def test_medium_and_removal(self):
        raw = np.array([0,0xab08,0x8045],'<u2')
        self.assertEqual((medium.area_words(raw,self.mapping)>>8).tolist(),[0,8,8])
        self.assertEqual((medium.area_words(raw,self.mapping,[2534497180])>>8).tolist(),[0,8,0])
        self.assertEqual(medium.medium_type(dict(kind=1),1),0)
        self.assertEqual(medium.medium_type(self.mapping[8],6),2)
        self.assertEqual(medium.medium_type(self.mapping[69],7),1)
        m = np.ones((1,3,1),bool)
        for delta in [-4,-1,1,4]:
            self.assertEqual(medium.shift_y(m,delta).sum(),max(0,3-abs(delta)))
        p = np.array([9744,1568,9408])
        size = np.full(3,96)
        for removed,n in [((),530487),((2534497180,),396690)]:
            words = medium.read_words(self.world,p,size,self.mapping,removed)
            with tempfile.TemporaryDirectory() as folder:
                stats = medium.volume(self.world,p,size,words,self.mapping,load_atmosphere(self.info),
                                      self.scene,Path(folder),removed,7)
                self.assertEqual(stats['active'],n)
                self.assertGreater(stats['tiles'],0)
                alpha = np.fromfile(Path(folder)/'fog.rgba','u1').reshape(96,96,96,4)[...,3].T
                self.assertTrue(np.all(alpha[(words[medium.INNER]>>8)==0]==0))
                self.assertGreater(stats['nonzero'],n*.9)

    def test_static_visibility(self):
        grid = self.world.read((10112,1520,10112),(256,)*3)
        fine = occupied(grid)[medium.INNER]
        coarse = fine[::4,::4,::4]
        truth = sky_view(fine)[::4,::4,::4]
        self.assertEqual(int((sky_view(coarse)&~truth).sum()),44)
        self.assertEqual(int(truth.sum()),116761)
        mask = np.zeros((12,8,7),bool)
        mask[3,:,:] = True
        pos = np.array([[1,4,2],[1,4,3]])
        mask[3,4,3] = False
        d,_ = trace(mask,pos,[1,0,0],8)
        self.assertEqual(d.tolist(),[2,0])
        diagonal,_ = trace(mask,pos,[1,1,0],4)
        self.assertEqual(diagonal[0],2)

    def test_hit_changes(self):
        tex = Textures(self.info)
        table = self.tables['buildings'][29]
        def hit(color,metal,gain):
            row = dict(channels={},frequency=1,gi=0,intensity=0)
            data = dict(table,gi=[dict(color=color,metallic=metal,gain=gain,emission=[1,1,1])]*3,rows=[row]*6)
            tables = dict(self.tables,buildings=[data])
            return hit_material(tex,tables,np.array([128]),np.zeros((1,3)),np.array([0,1,0]),np.array([False]))
        red,on,_ = hit([1,0,0],0,2)
        white,off,_ = hit([1,1,1],0,0)
        metallic,_,_ = hit([1,1,1],1,0)
        self.assertGreater(white[0,1],red[0,1])
        self.assertTrue(on.any() and not off.any() and not metallic.any())

    def test_strict_layout(self):
        np.testing.assert_array_equal(secondary_bytes([0,1,4,7]),[0,36,145,255])
        raw = np.zeros((4,8),'u1')
        raw[:,0] = 86
        raw[3,:5] = [86,10,59,96,32]
        n = np.array([[0,1,0],[0,-1,0],[1,1,0],[0,0,-1]],'f4')
        area = np.array([False,True,False,True])
        words = pack_inputs(n,raw,area)
        normal,materials,w,mask = unpack_inputs(words)
        np.testing.assert_array_equal(area,mask)
        np.testing.assert_array_equal(materials,raw[:,:3])
        np.testing.assert_allclose(w[3],[110/255,109/255,36/255],atol=1e-6)
        ids,weights = bake(n,raw,area,self.tables['layers'],strict=True)
        self.assertEqual(ids[:3,0].tolist(),[159,163,159])
        self.assertEqual(ids[2,1],161)
        self.assertLess(abs(int(weights[2,0])-128),10)
        self.assertTrue(np.all(np.diff(ids.astype(int),axis=1)>=0))
        keys,_ = strict_layers(np.arange(6,dtype='u1')[None,:],np.full((1,6),.2))
        self.assertEqual(keys.tolist(),[[2,3,4,5]])
        pal = np.array([[1,2,255,255],[2,3,255,255],[1,3,255,255]],'u1')
        weights = np.full((3,4),[128,128,0,0],'u1')
        record = pack_triangles(pal,weights,np.array([[0,1,2]]))[0]
        expected = bytearray([1,2,3]+[255]*9+[0]*18+[3,0])
        expected[12],expected[18],expected[19],expected[24],expected[25]=0x88,0x80,8,8,8
        self.assertEqual(record.tobytes(),bytes(expected))

    def test_building_contours(self):
        slots = self.scene['slots']
        self.assertEqual(sum(len(v['rules']) for v in slots),594)
        self.assertEqual(len(RULES),35)
        self.assertEqual(len(self.scene['props']),2019)
        for material in (76,73):
            grid = np.zeros((9,9,9),'<u2')
            grid[4,4,4] = 0x7700 | (128+material)
            a = list(buildings(grid,slots=slots))
            if material==76:
                self.assertGreater(max(p[:,1].max() for p,*_ in a),2)
                normals = np.vstack([n for _,n,*_ in a])
                self.assertTrue(np.any((normals[:,1]>.1)&(normals[:,1]<.98)))
            grid[4,4,4] |= 0x8000
            b = list(buildings(grid,slots=slots))
            self.assertGreater(sum(i.size for *_,i in b),sum(i.size for *_,i in a))
            for p,n,attrs,f in b:
                self.assertTrue(np.all(attrs[:,3]&8))
                tri = f.reshape(-1,3)
                u,v,w = p[tri].transpose(1,0,2)
                self.assertGreater(np.min((np.cross(w-u,v-u)*n[tri[:,0]]).sum(axis=1)),0)

    def test_single_page_owner(self):
        grid = np.zeros((14,12,12),'<u2')
        grid[3:-3,5,6]=0x779d
        grid[7,5,6]=0xf7c9
        def events(box,x):
            placed,_ = decorations(box,np.array([x,5,9]),self.scene['slots'],.5,[0,0,0])
            return [(k,*pos) for k,v in placed.items() for pos in v]
        all_events = events(grid,0)
        self.assertTrue(all_events)
        self.assertCountEqual(all_events,events(grid[:10],0)+events(grid[4:],4))

    def test_simplified_border(self):
        samples = np.zeros((22,22,22),'<u2')
        samples[:,:11] = 0xff56
        p,n,f,r = evaluate(samples,'terrain')
        q,m,s,t = simplify(p,n,r,f,(16,16,16))
        self.assertLess(t.size,f.size)
        def boundary(x):
            return sorted(map(tuple,x[np.any((x<1)|(x>15),axis=1)]))
        self.assertEqual(boundary(p),boundary(q))

    def test_delta_and_parent(self):
        grid = np.zeros((14,14,14),'<u2')
        origin = np.array([32,20,48])
        local = np.array([3,2,2])
        changes = [dict(at=(origin+local).tolist(),word=0xff56)]
        child,touched = overlay(grid,origin,np.array([8,8,8]),changes,86)
        self.assertFalse(grid.any())
        self.assertNotEqual(signature(grid[:10],grid[:10],b''),signature(child[:10],grid[:10],b''))
        self.assertNotEqual(signature(grid[4:],grid[4:],b''),signature(child[4:],grid[4:],b''))
        parent,owners = propagate(np.zeros((10,10,10),'<u2'),origin//2,child,origin,touched)
        self.assertEqual(owners,{tuple((origin+local)//2)})
        self.assertEqual(parent[4,4,4],0x2056)
        with self.assertRaises(ValueError):
            overlay(grid,origin,np.array([8]*3),[dict(at=[0,0,0],word=0)],86)

    def test_unmodified_terrain_and_roofs(self):
        from source_samples import samples
        data = json.loads((LOCAL/'render-source/manifest.json').read_text('utf8'))
        self.assertTrue(data['source_only'])
        self.assertFalse(data['edits'] or data['fog']['removed'] or data['lights'])
        result = samples(data)
        self.assertEqual(result['material']['triangles_checked'],475904)
        for slot in (73,76):
            for state in ('whole','broken'):
                part = result['roofs'][slot][state]
                self.assertGreater(part['triangles'],0)
                self.assertEqual(part['bad_faces'],0)
        for k in range(159,162):
            self.assertGreater(result['material']['layer_'+str(k)],0)
            self.assertGreater(result['fog_material']['layers'][k+3]['count'],0)

    def test_water_payloads(self):
        count = 0
        with (LOCAL/'scene.bin').open('rb') as file:
            for table in self.scene['water'].values():
                for chunk in table['chunks'].values():
                    for x,z,block in water_tiles(file,chunk):
                        for u,v,step,bottom,height in columns(block):
                            self.assertTrue(0<=u<=16-step and 0<=v<=16-step and height>=0)
                            count+=1
        self.assertGreater(count,0)


if __name__=='__main__':
    unittest.main()
