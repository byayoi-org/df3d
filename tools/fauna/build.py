"""Rebuild authored animal meshes. Run pack.gd in Godot after this script."""
from concurrent.futures import ProcessPoolExecutor
from pathlib import Path
import argparse
from functools import partial

from sculpt import Sculpture
from herd import equine, livestock
from mammals import predator, burrower, elephant, primate, seal
from birds import bird
from wildlife import reptile, serpent, arthropod, swimmer, cave, dinosaur

OUT = Path(__file__).resolve().parents[2] / ".local" / "fauna"
# Length from tail to muzzle, in DF tiles. Preserve aspect ratios.
GROUPS = {
    primate: dict(monkey=.631, kangaroo=.82),
    seal: dict(seal=.75),
    dinosaur: dict(raptor=1.17, sauropod=1.36),
    reptile: dict(turtle=.43, crocodile=1.14, lizard=.45, frog=.27),
    serpent: dict(snake=.53),
    arthropod: dict(crab=.36, spider=.25, insect=.176),
    swimmer: dict(sponge=.32, octopus=.62, fish=.48),
    cave: dict(crundle=.556, mushroom=.46, beast=1.106, bat=.197),
    bird: dict(goose=.57, duck=.426, swan=.66, chicken=.423, turkey=.528, raven=.42,
               songbird=.27, ostrich=.835, eagle=.54),
    predator: dict(cat=.437, dog=.66, wolf=.799, fox=.56, tiger=1.06, panther=.99, bear=1.12),
    burrower: dict(rabbit=.32, cavy=.29, opossum=.455, rat=.298),
    elephant: dict(elephant=1.37, platybelodon=1.37),
    equine: dict(unicorn=1.16, horse=1.19, mule=1.02, donkey=.93, reindeer=.93, deer=.84),
    livestock: dict(cow=1.12, buffalo=1.17, yak=1.13, pig=.76, boar=.87,
                    sheep=.73, goat=.75, alpaca=.81),
}
MODELS = {k: (fn, length) for fn, group in GROUPS.items() for k, length in group.items()}


def build(name, output):
    model = Sculpture()
    sculpt, length = MODELS[name]
    sculpt(model, name)
    model.export(output / (name+".mesh"), length)
    return name


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, default=OUT)
    parser.add_argument("names", nargs="*")
    args = parser.parse_args()
    args.output.mkdir(exist_ok=True, parents=True)
    with ProcessPoolExecutor(max_workers=5) as pool:
        for key in pool.map(partial(build, output=args.output), args.names or MODELS):
            print(key, flush=True)
