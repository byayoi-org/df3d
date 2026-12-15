"""Local Keen render assets. All offsets in the cache are byte offsets."""
from hashlib import sha256
from struct import unpack_from

import numpy as np

PROPS = {
    "table": "castleprops_furniture_table_small_01",
    "chair": "castleprops_furniture_chair_01",
    "bed": "castleprops_furniture_bed_01",
    "door": "door_castle_small",
    "hatch": "door_trap_2m_wood",
    "wood": "resources_wood_loose_01",
    "timber": "resources_wood_01",
    "boulder": "resources_limestone_fragment_01",
    "pebbles": "resources_stone",
    "barrel": "global_props_roughwood_barrel_01_a",
    "crate": "env_tall_trees_props_crate_01_b",
    "bag": "enemy_camp_props_sack_01a",
    "goblet": "kitchen_props_craftable_cup_bronze_01",
    "seeds": "resources_grain_01",
    "cloth": "resources_torn_cloth_01",
    "bench": "npc_props_workbench_01",
    "saw": "npc_props_table_saw_01",
    "rack": "npc_props_tanningrack_01",
    "distillery": "npc_props_distillery_01",
    "mill": "npc_props_GrindingStoneAdvanced_01",
    "loom": "npc_props_loom_01",
    "forge": "npc_props_forge_01",
    "anvil": "npc_props_anvil_01",
    "kiln": "npc_props_kiln_01",
    "oven": "npc_props_oven_00",
    "well": "env_desert_props_well_01",
    "broadleaf": "env_greenhillzone_tree_01_a",
    "pine": "env_coldheights_mountainpine_01_a",
    "snag": "env_greenhillzone_tree_ruined_01_b",
    "stump": "env_greenhillzone_tree_broken_01_a_below",
    "sapling": "env_greenhillzone_tree_01_seedling_a",
    "shrub": "env_greenhillzone_bush_01_c",
    "fern": "env_deepforest_fern_02_fern_01_c",
    "grass": "env_scatter_grassland_grass_highgrass_a_1",
    "herbs": "env_scatter_deepforest_dirt_highgrass_a_1",
    "meadow": "env_scatter_grassland_grass_b_1",
    "hawkweed": "env_scatter_grassland_grass_hawkweed_1",
    "yarrow": "env_scatter_grassland_grass_yarrow_1",
}
RESIDENT = {
    "face": "char_player_male_01_head",
    "neck": "char_player_male_01_neck",
    "hands": "char_player_male_01_hands",
    "beard": "char_player_beards_01_char_player_beard_01",
    "hat": "armor_n_ear_farmer_02_head",
    "coat": "armor_n_ear_farmer_02_chest",
    "pants": "armor_n_ear_farmer_02_legs",
    "boots": "armor_n_ear_farmer_02_feet",
}
BLOCK_BYTES = {131: 8, 132: 8, 139: 8, 141: 16, 143: 16, 146: 16}
CHANNELS = {"albedo":146, "normal":141, "roughness":139, "ao":139,
            "height":139, "metallic":139, "reflectance":139, "emissive":132}


def span(data, pos, stride=1):
    rel, n = unpack_from("<II", data, pos)
    if n and pos + rel + n * stride > len(data):
        raise ValueError("Invalid blob range")
    return pos + rel, n


def label(data, pos):
    p, n = span(data, pos)
    return data[p:p+n].decode()


def snorm(words):
    values = (words[:,None] >> np.array([0,10,20],dtype=np.uint32)).astype(np.int32)
    return (((values & 1023) ^ 512) - 512).astype(np.float32) / 511


def decode_surface(vertices, indices, scale, origin, *, two_sided=False):
    # A 24-byte stride describes five contiguous streams, NOT interleaved vertices.
    n = len(vertices)//24
    raw = np.frombuffer(vertices, "<u4")
    x, z = raw[:2*n].reshape(-1,2).T
    if (z >> 31).any():
        raise ValueError("Unsupported position packing")
    y = ((x & 2047) << 10) | ((z >> 21) & 1023)
    xyz = np.stack((x >> 11, y, z & 2097151),axis=1)
    pos = (xyz / 2097151 * scale + origin).astype("<f4")
    normal = snorm(raw[2*n:3*n])
    t = raw[3*n:4*n]
    tangent = snorm(t)
    # The fourth component is a signed two-bit value. Godot uses N cross T * w.
    if not np.isin(t>>30,[1,3]).all():
        raise ValueError("Invalid tangent sign")
    sign = (t>>30).astype(np.float32)-2
    tangents = np.column_stack((tangent,sign))
    colors = raw[4*n:5*n].view("u1").reshape(-1,4)
    uv = raw[5*n:].view("<f2").astype("<f4").reshape(-1,2)
    idx = np.frombuffer(indices,"<u2").astype("<i4")
    if not n or not idx.size or idx.size%3 or idx.max() >= n:
        raise ValueError("Invalid triangle indices")
    if not np.isfinite(pos).all() or not np.isfinite(uv).all():
        raise ValueError("Non-finite vertex attribute")
    for vec in (normal,tangent):
        if not vec.any(axis=1).all():
            raise ValueError("Malformed packed direction")
    tri = idx.reshape(-1,3)
    a,b,c = pos[tri].transpose(1,0,2)
    cross = np.cross(b-a,c-a)
    facing = (cross * normal[tri[:,0]]).sum(axis=1)
    if not two_sided and np.median(facing) >= 0:
        raise ValueError("Expected clockwise front faces")
    return pos,normal,tangents,uv,colors,idx


class RenderAssets:
    def __init__(self, archive, stream):
        self.archive = archive
        self.out = stream
        self.textures = {}
        self.materials = {}
        self.rig = {}
        self.digest = sha256()
        pe = archive.pe
        for name, size, offsets in [
            ("RenderModel",352,dict(positionScale=64,materials=92,meshes=108,lods=116,hierarchy=128,
                skinningMap=212,jointCount=264,hierarchyJointCount=266,renderData=272,indexData=304,vertexData=320,skinningData=328)),
            ("RenderModelMesh",56,dict(vertexCount=20,indexOffset=24,vertexDataByteOffset=40,skinVertexOffset=48,vertexFormat=52)),
            ("ModelHierarchyResource",72,dict(jointNames=16,jointParentIndices=24,skinToJointMatrices=40,jointCount=48)),
            ("RenderModelMaterial",20,{}),
            ("RenderModelLod",12,{}),
            ("RenderMaterialResource",40,dict(images=16,debugName=32)),
            ("RenderMaterialImage",96,dict(texture=8)),
            ("RenderStreamedTexture",88,dict(content=8,debugName=80,format=5,mipChainContentRanges=72)),
        ]:
            _,actual,fields=pe.info(name)
            if actual!=size or not offsets.items() <= fields.items():
                raise ValueError(f"Render data layout changed: {name}")

    def save(self,data):
        pos = self.out.tell()
        self.digest.update(data)
        self.out.write(data)
        return pos

    def texture(self,data,p):
        name=label(data,p+80)
        w,h,levels,fmt=unpack_from("<HHBB",data,p)
        key=data[p+8:p+24]
        if fmt not in BLOCK_BYTES or not min(w,h) or levels!=max(w,h).bit_length():
            raise ValueError(f"Unsupported texture {name}: {w}x{h} {levels} {fmt}")
        length=0
        starts=[]
        for i in range(levels):
            starts.append(length)
            length+=((max(1,w>>i)+3)//4)*((max(1,h>>i)+3)//4)*BLOCK_BYTES[fmt]
        ranges,n=span(data,p+72,8)
        for i in range(n):
            sub=unpack_from("<II",data,ranges+i*8)
            if sub!=(starts[i],length-starts[i]):
                raise ValueError(f"Invalid mip range {name} {i}")
        if length!=unpack_from("<I",key)[0]:
            raise ValueError(f"Expected complete native mip chain for {name}")
        ref=key.hex()
        if ref not in self.textures:
            payload=self.archive.read_content(key)
            self.textures[ref]=dict(name=name,width=w,height=h,format=fmt,levels=levels,
                         container=self.archive.contents[key][2],offset=self.save(payload),size=length,
                         sha256=sha256(payload).hexdigest())
        info=self.textures[ref]
        if (info['width'],info['height'],info['format'])!=(w,h,fmt):
            raise ValueError(f"Texture alias mismatch: {name}")
        return ref

    def terrain(self,names):
        wanted={name[:-6]+channel:(name,channel) for name in names for channel in CHANNELS}
        result={name:dict(name=name,channels={}) for name in names}
        for resource,field in [("WorldMaterialBlending2Resource","renderingTextureDataBlock"),
                               ("BuildingMaterialBlendingResource","renderingDataBlock")]:
            _,data=next(self.archive.fetch(resource))
            pe=self.archive.pe
            offset=pe.field(resource,field)+pe.field("RenderDataBlock","textures")
            stride=pe.info("RenderDataBlockTextureParameter")[1]
            start,n=span(data,offset,stride)
            for p in range(start,start+n*stride,stride):
                name=label(data,p+80)
                if name not in wanted:
                    continue
                base,channel=wanted[name]
                channels=result[base]['channels']
                ref=self.texture(data,p)
                if self.textures[ref]['format']!=CHANNELS[channel] or channels.setdefault(channel,ref)!=ref:
                    raise ValueError(f"Ambiguous texture binding {name}")
        for name in names:
            if not {'albedo','normal','height','roughness','ao'} <= result[name]['channels'].keys():
                raise ValueError(f"Incomplete material {name}")
        return list(result.values())

    def material(self,guid):
        if guid in self.materials:
            return
        data=self.source_materials[guid]
        name=label(data,32)
        start,n=span(data,16,96)
        channels={}
        formats=dict(albedo=146,normal=141,material=131,height=139,emissive=143,
                     translucency=139,tint=139,albedo1=146,normal1=141,material1=131,height1=139)
        for p in range(start+8,start+8+n*96,96):
            tex_name=label(data,p+80)
            if tex_name.endswith('_translucency'):
                channel='translucency'
            elif tex_name.endswith('_tintLayerMask_0_0'):
                channel='tint'
            elif tex_name.endswith(('_map_0','_map_1')):
                channel=tex_name.rsplit('_',3)[-3]+('1' if tex_name.endswith('_1') else '')
            else:
                raise ValueError(f"Unknown material channel {tex_name}")
            if channel in channels or formats.get(channel)!=data[p+5]:
                raise ValueError(f"Unsupported material binding {tex_name}")
            channels[channel]=self.texture(data,p)
        if data[0]!=1 or not {'albedo','normal','material'}<=channels.keys():
            raise ValueError(f"Unsupported material {name}")
        if 'albedo1' in channels and not {'normal1','material1','height1','height'}<=channels.keys():
            raise ValueError(f"Incomplete second material layer {name}")
        self.materials[guid]=dict(name=name,flags=data[1],channels=channels)

    def resident_rig(self, guid):
        data = next(blob for key, blob in self.archive.fetch('ModelHierarchyResource') if key == guid)
        count = unpack_from('<I', data, 48)[0]
        names, parents, matrices = [span(data, field, stride) for field, stride in ((16,4),(24,2),(40,64))]
        if not count or any(length != count for _, length in (names, parents, matrices)):
            raise ValueError('Incomplete joint table')
        hashes = np.frombuffer(data, '<u4', count, names[0])
        tree = np.frombuffer(data, '<i2', count, parents[0])
        binds = np.frombuffer(data, '<f4', count*16, matrices[0]).reshape(count,4,4)[:,:,:3]
        if (tree < -1).any() or (tree >= np.arange(count)).any() or not np.isfinite(binds).all():
            raise ValueError('Invalid joint hierarchy')
        return dict(guid=guid, names=hashes.tolist(), parents=tree.tolist(), binds=binds.tolist())

    def model(self,guid,d,skinned):
        name=label(d,0)
        bounds=np.frombuffer(d,'<f4',8,16).reshape(2,4)[:,:3]
        scale,origin=np.frombuffer(d,'<f4',6,64).reshape(2,3)
        materials,num=span(d,92,20)
        meshes,total=span(d,108,56)
        lods,nlod=span(d,116,12)
        first,count,pixels=unpack_from('<IIf',d,lods)
        factor, = unpack_from('<f',d,156)
        if not nlod or not count or pixels!=0 or first+count>total or not 0 < factor < 100 or (skinned and factor!=1):
            raise ValueError(f"Unsupported LOD or scale: {name}")
        key=d[272:288]
        raw=memoryview(self.archive.read_content(key))
        ip,ilen=unpack_from('<II',d,304)
        vp,vlen=unpack_from('<II',d,320)
        if ip+ilen>len(raw) or vp+vlen>len(raw):
            raise ValueError(f"Invalid model ranges: {name}")
        if skinned:
            start, bones = span(d, 212, 2)
            palette = np.frombuffer(d, '<u2', bones, start)
            joints = len(self.rig['parents'])
            skin, length = unpack_from('<II', d, 328)
            if (d[128:144].hex() != self.rig['guid'] or unpack_from('<HH',d,264) != (bones,joints)
                    or not bones or palette.max() >= joints or skin+length > len(raw)):
                raise ValueError(f'Invalid skin palette: {name}')
        surfaces=[]
        positions=[]
        for j in range(first,first+count):
            mat,n,off,ni,_,_,v,_,skin_vertex,fmt,stride,cloth,quant=unpack_from('<9I4B',d,meshes+56*j+16)
            if (fmt,stride,quant,cloth)!=(4,24,1,0) or mat>=num or (off+ni)*2>ilen or v+n*stride>vlen:
                raise ValueError(f"Unsupported mesh: {name} {j}")
            ptr=materials+20*mat
            material=d[ptr:ptr+16].hex()
            self.material(material)
            arrays=decode_surface(raw[vp+v:vp+v+n*stride],raw[ip+2*off:ip+2*(off+ni)],scale,origin,
                                  two_sided=bool(self.materials[material]['flags'] & 4))
            arrays[0][:] *= factor
            positions.append(arrays[0])
            offset=self.out.tell()
            for values in arrays:
                self.save(values.tobytes())
            surface = dict(material=material,vertices=n,indices=ni,offset=offset,
                           source_vertex=vp+v,source_index=ip+2*off)
            if skinned:
                if (skin_vertex+n)*8 > length:
                    raise ValueError(f'Truncated skin: {name}')
                influences = np.frombuffer(raw, 'u1', n*8, skin+8*skin_vertex).reshape(n,8)
                local, weights = influences[:,:4], influences[:,4:]
                if local.max() >= bones or not (weights.sum(axis=1) == 255).all():
                    raise ValueError(f'Invalid joint or weight: {name}')
                surface['skin'] = self.save(palette[local].astype('<i4').tobytes())
                self.save(weights.tobytes())
                self.materials[material]['skinned'] = True
            surfaces.append(surface)
        points=np.concatenate(positions)
        bounds=bounds*factor
        err=float(np.max(abs(np.stack([points.min(0),points.max(0)])-bounds)))
        if not np.isfinite(err):
            raise ValueError(f"Non-finite LOD0 bounds: {name}")
        return dict(name=name,guid=guid,content=key.hex(),lod=0,surfaces=surfaces,bounds=bounds.tolist(),
                    max_error=err)

    def props(self):
        selected={}
        models = PROPS | RESIDENT
        wanted=set(models.values())
        for guid,d in self.archive.fetch("RenderModel"):
            name=label(d,0)
            if name in wanted:
                if name in selected:
                    raise ValueError(f"Ambiguous RenderModel {name}")
                selected[name]=(guid,d)
        self.source_materials=dict(self.archive.fetch("RenderMaterialResource"))
        self.rig = self.resident_rig(selected[RESIDENT['coat']][1][128:144].hex())
        return {key:self.model(*selected[name],key in RESIDENT) for key,name in models.items()}
