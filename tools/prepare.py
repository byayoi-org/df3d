"""Build the local Enshrouded brush / material library and DF tile dictionary."""

from pathlib import Path
from functools import lru_cache
from struct import Struct, unpack_from, pack
from xml.etree import ElementTree
import os
import json
from render_assets import RenderAssets
from voxels import extract_models
from worlds import build_worlds
from material_tables import import_tables

try:
    from compression import zstd
except ImportError:
    import zstandard
    zstd = None

ROOT = Path(__file__).resolve().parents[1]
OUT = ROOT / ".local"
GAME = Path(
    os.environ.get("ENSHROUDED_DIR", Path.home() / ".local/share/Steam/steamapps/common/Enshrouded")
)
DFCN = Path(os.environ.get("DFCN_DIR", Path.home() / "workspace/dfcn"))


def u32(data, pos):
    return unpack_from("<I", data, pos)[0]


def array(data, pos):
    rel, count = unpack_from("<II", data, pos)
    return pos + rel, count


class Reflection:
    """Resolve qualified type, size, and field byte offsets in the local PE."""

    def __init__(self):
        self.exe = data = (GAME / "enshrouded.exe").read_bytes()
        pe = u32(data, 0x3C)
        (base,) = unpack_from("<Q", data, pe + 48)
        table = pe + 24 + unpack_from("<H", data, pe + 20)[0]
        for i in range(unpack_from("<H", data, pe + 6)[0]):
            name, _, rva, size, offset = unpack_from("<8s4I", data, table + 40 * i)
            if name.rstrip(b"\0") == b".rdata":
                self.delta = base + rva - offset
                self.start, self.end = offset, offset + size
                return
        raise ValueError("PE .rdata missing")

    def file_offset(self, field):
        raw = unpack_from("<Q", self.exe, field)[0] - self.delta
        if not self.start <= raw < self.end:
            raise ValueError("Invalid PE metadata address")
        return raw

    @lru_cache(None)
    def info(self, name):
        data = self.exe
        raw = ("keen::" + name).encode()
        string = data.index(b"\0" + raw + b"\0", self.start - 1, self.end) + 1
        record = data.index(pack("<QQ", string + self.delta, len(raw)), self.start, self.end) - 32
        fields = {}
        ptr = self.file_offset(record + 88)
        for i in range(u32(data, record + 72)):
            p = ptr + i * 48
            start = self.file_offset(p)
            fields[data[start : start + u32(data, p + 8)].decode()] = u32(data, p + 24)
        return u32(data, record + 80), u32(data, record + 64), fields

    def field(self, name, key):
        return self.info(name)[2][key]


class Archive:
    """Only fetch referenced zstd chunks and the requested native BC7 mip chains."""

    def __init__(self):
        self.pe = Reflection()
        self.index = (GAME / "enshrouded.kfc").read_bytes()
        if self.index[:4] != b"KFC4":
            raise ValueError("Expected KFC4")
        self.chunks = self.records(15, "5I")
        self.resources = list(zip(self.records(10, "16sI12x"), self.records(11, "II"), strict=True))
        self.contents = dict(
            zip((k for k, in self.records(7, "16s")), self.records(8, "IHH8x"), strict=True)
        )

    def records(self, table, fmt):
        layout = Struct("<" + fmt)
        start, count = array(self.index, 16 + table * 8)
        return list(layout.iter_unpack(self.index[start : start + count * layout.size]))

    @lru_cache(8)
    def chunk(self, number):
        off, _, size, _, length = self.chunks[number]
        with (GAME / "enshrouded.kfc_resources").open("rb") as file:
            file.seek(off)
            compressed = file.read(size)
            if len(compressed) != size:
                raise ValueError("Truncated resource chunk")
            result = (zstd.decompress(compressed) if zstd else
                      zstandard.decompress(compressed, max_output_size=length))
        if len(result) != length:
            raise ValueError("Incomplete resource chunk")
        return result

    def fetch(self, name):
        for guid, _, data in self.fetch_parts(name):
            yield guid, data

    def fetch_parts(self, name):
        key = self.pe.info(name)[0]
        # The third KFC resource field is the part number. Resource iteration may be sorted.
        rows = self.resources
        if name in ('VolumetricFog3ModelResource','WaterChunkResource'):
            rows = zip(self.records(10, "16sII8x"), self.records(11, "II"), strict=True)
        for meta, (offset, size) in rows:
            guid, kind = meta[:2]
            if kind != key:
                continue
            data = b"".join(
                self.chunk(i)[max(0, offset - start) : offset + size - start]
                for i, (*_, start, n) in enumerate(self.chunks)
                if start < offset + size and offset < start + n
            )
            if len(data) != size:
                raise ValueError("Invalid resource length")
            yield guid.hex(), meta[2] if len(meta)>2 else 0, data

    def read_content(self,key):
        offset, _, number=self.contents[key]
        size=u32(key,0)
        with (GAME/f"enshrouded_{number:03}.dat").open("rb") as file:
            file.seek(offset)
            payload=file.read(size)
        if len(payload)!=size:
            raise ValueError("Truncated DAT content")
        return payload


# These are native resource identifiers, in byte order as stored by KFC.
BRUSHES = {
    "rock": "7f4988d48941d24087db43cdf4b6c9c4",
    "soil": "b208f9285e6df64e996e45a5ce3bb68b",
    "ramp": "df2afee06b4f7c47b498c72aa1d1f693",
    "stone": "5710afd7545e3f4dae1843d13d9a2ffd",
    "bank": "b013f0a7a6acde4db3e8c8389e3e4ed7",
    "steps": "208cc27a05ff3349a76b3123a510c8b6",
    "floor": "03c6625cf391a041b9c7f863f35fc057",
    "wall": "d677a467c54ae44faae02b2e473bdea3",
    "window": "a5b83a6be4b3944ba99c42022c2c5b95",
    "gate": "a7d9f834eb2e2848b9340a4c8809749f",
    "post": "83f6670b5199694ebcbdcb6770706a9d",
    "block": "3517e8fcc7b3564ebaf58540e0b54a7e",
    "slab": "38ddc44d6d8b174bacb91a7733945a18",
    "beam": "42a4731508ced34c814c659170b7e222",
}
MATERIALS = [
    "PbrMaterial_env_" + key + "_albedo"
    for key in (
        "grassland_stone_base",
        "global_soil",
        "grassland_grass_normal",
        "steppes_grass_base",
        "deepforest_highgrass",
        "global_moss1",
        "coldheights_ice2",
        "coldheights_snow1",
        "global_clay",
        "deepforest_stone_base",
        "Wetland_Sand_base",
    )
] + [
    "Building_" + key + "_albedo"
    for key in (
        "47_buildings_set_Stone_Castle_01_baseTop",
        "47_buildings_set_Stone_Castle_01_baseSide",
        "29_buildings_set_Wood_01_baseTop",
        "29_buildings_set_Wood_01_baseSide",
        "01_buildings_set_DeadWood_01_baseSide",
        "10_buildings_set_marble_01_baseTop",
        "08_buildings_set_Metal_IronBars_01_baseTop",
        "14_buildings_set_Metal_BronzeBars_01_baseTop",
        "23_buildings_set_Glowdirt_02_red_baseTop",
        "28_buildings_set_Stone_01_baseTop",
        "28_buildings_set_Stone_01_baseSide",
        "15_buildings_set_deepforest_hardwood_01_baseTop",
    )
]


def build():
    OUT.mkdir(exist_ok=True)
    (OUT / ".gdignore").touch()
    archive = Archive()
    archive.resources.sort(key=lambda v:v[1][0])
    worlds = build_worlds(archive)
    from scene_assets import load
    load(worlds['source'],archive)
    print('世界体素校验：', worlds['validation'])
    xml = ElementTree.parse(DFCN / "data/upstream/df-structures/df.d_basics.xml")
    tiles = []
    for element in xml.findall(".//enum-type[@type-name='tiletype']/enum-item"):
        fields = {a.get("name"): a.get("value") for a in element.findall("item-attr")}
        tiles.append([fields.get(key, "") for key in ("shape", "material", "special", "caption")])
    if not tiles:
        raise ValueError("DF tile dictionary is empty")
    temp = OUT / f"assets.{os.getpid()}.tmp"
    manifest = OUT / f"library.{os.getpid()}.tmp"
    try:
        with temp.open("wb") as output:
            assets = RenderAssets(archive, output)
            materials = assets.terrain(MATERIALS)
            props = assets.props()
            models = extract_models(archive, assets, BRUSHES)
            tables = import_tables(assets, worlds, materials)
            length = output.tell()
        result = dict(schema=5, worlds=worlds['source'], rig=assets.rig, models=models, brushes=BRUSHES, materials=materials, tiles=tiles,
                      props=props, surfaces=assets.materials, textures=assets.textures, world_materials=tables,
                      bytes=length, sha256=assets.digest.hexdigest())
        manifest.write_text(json.dumps(result, separators=(",", ":")), encoding="utf-8")
        temp.replace(OUT / "assets.bin")
        manifest.replace(OUT / "library.json")
    finally:
        temp.unlink(missing_ok=True)
        manifest.unlink(missing_ok=True)
    print(f"LOD0 模型 {len(props)} 个，原始贴图 {len(assets.textures)} 张，缓存 {length/1048576:.1f} MiB")
    matched = sum(bool(model["blueprints"]) for model in models.values())
    print(f"体素模型 {len(models)} 个（{matched} 个匹配原生蓝图），{len(BRUSHES)} 个场景别名，"
          f"{len(materials)} 套材质和 {len(tiles)} 个地格定义")


if __name__ == "__main__":
    build()
