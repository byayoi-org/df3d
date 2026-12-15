"""Measure the same 4K replay path in alternating AB/BA order. No live connection."""
import argparse
import json
import os
import subprocess
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
OUT = ROOT / ".local" / "finish-check"


def measure(godot, renderer, mode, index):
    path = OUT / f"{renderer}-{mode}.json"
    command = [godot, "--windowed", "--resolution", "3840x2160", "--disable-vsync",
               "--max-fps", "0", "--audio-driver", "Dummy", "--rendering-method", renderer,
               "--script", "analysis/se_compare.gd", "--", "--perf"]
    if mode == "classic":
        command.append("--classic")
    log = OUT / f"{renderer}-{mode}-{index}.log"
    start = path.stat().st_mtime_ns if path.exists() else None
    with log.open("wb") as stream:
        subprocess.run(command, cwd=ROOT, stdout=stream, stderr=subprocess.STDOUT, timeout=300, check=True)
    if b"ERROR:" in log.read_bytes() or path.stat().st_mtime_ns == start:
        raise RuntimeError(f"Capture failed, see {log}")
    result = json.loads(path.read_text(encoding="utf-8"))
    if (result["size"] != [3840, 2160] or result["blocks"] != 320 or
            len(result["frames"]) != 240 or result["renderer"] != renderer):
        raise ValueError(f"Unexpected workload, see {log}")
    print(renderer, mode, index, result["device"], flush=True)
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--godot", default=os.getenv("GODOT", "godot"))
    parser.add_argument("--rounds", default=2, type=int)
    args = parser.parse_args()
    if args.rounds < 1:
        parser.error("At least one round is required")
    OUT.mkdir(parents=True, exist_ok=True)
    for renderer in ("gl_compatibility", "forward_plus"):
        modes = ["classic", "current"]
        runs = {mode: [] for mode in modes}
        for i in range(args.rounds):
            for mode in modes:
                runs[mode].append(measure(args.godot, renderer, mode, i))
            modes.reverse()
        (OUT / f"{renderer}-bench.json").write_text(json.dumps(runs), encoding="utf-8")


if __name__ == "__main__":
    main()
