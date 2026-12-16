"""Rebuild authored animal meshes. Run pack.gd in Godot after this script."""
from concurrent.futures import ProcessPoolExecutor
from pathlib import Path
import argparse
from functools import partial

from sculpt import Sculpture
from field import insect, ape, gills
from special import marsh, centaur, shore, carapace
from herd import equine, livestock
from mammals import predator, burrower, elephant, primate, seal
from birds import bird
from wildlife import reptile, serpent, arthropod, swimmer, cave, dinosaur

OUT = Path(__file__).resolve().parents[2] / ".local" / "fauna"
# Length from tail to muzzle, in DF tiles. Preserve aspect ratios.
GROUPS = {
    insect: dict(butterfly=.046,moth=.028,dragonfly=.04,damselfly=.028,bee=.013,bumblebee=.018,
                 beetle=.026,ant=.009,termite=.006,firefly=.008,roach=.016,fly=.009,mosquito=.005,mantis=.032,grasshopper=.028),
    ape: dict(gorilla=.49,orangutan=.471,chimp=.372,gibbon=.30),
    gills: dict(axolotl=.104,olm=.118),
    marsh: dict(platypus=.24,cave_dragon=1.39),
    centaur: dict(centaur=.98),
    shore: dict(fishfolk=.343,sea_serpent=1.59,tully=.25,haikouichthys=.146,whale=2.8,dolphin=.81),
    carapace: dict(arthropleura=.79,wiwaxia=.15,hallucigenia=.133),
    primate: dict(aye_aye=.37,monkey=.631, kangaroo=.82),
    seal: dict(seal=.75,walrus=1.06),
    dinosaur: dict(raptor=1.17, sauropod=1.36),
    reptile: dict(turtle=.43, crocodile=1.14, lizard=.45, frog=.27),
    serpent: dict(snake=.53),
    arthropod: dict(crab=.36, spider=.25),
    swimmer: dict(sponge=.32, octopus=.62, fish=.48),
    cave: dict(crundle=.556, mushroom=.46, bat=.197),
    bird: dict(owl=.21,vulture=.415,parrot=.186,kakapo=.224,hornbill=.392,puffin=.124,loon=.261,
               albatross=.464,stork=.50,guineafowl=.32,peafowl=.69,elk_bird=.965,beak_dog=.76,kiwi=.242,dodo=.47,goose=.57, duck=.426, swan=.66, chicken=.423, turkey=.528, raven=.42,
               songbird=.27, ostrich=.835, eagle=.54),
    predator: dict(cave_bear=1.14,cat=.437, dog=.66, wolf=.799, fox=.56, tiger=1.06, panther=.99, bear=1.12),
    burrower: dict(rabbit=.32, cavy=.29, opossum=.455, rat=.298),
    elephant: dict(elephant=1.37, platybelodon=1.37),
    equine: dict(unicorn=1.16, horse=1.19, mule=1.02, donkey=.93, reindeer=.93, deer=.84),
    livestock: dict(llama=.89,cow=1.12, buffalo=1.17, yak=1.13, pig=.76, boar=.87,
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
