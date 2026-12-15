"""Run the headless fortress checks. Each script runs in a fresh Godot process."""
import argparse
import os
from pathlib import Path
import shutil
import subprocess


ROOT = Path(__file__).resolve().parents[1]
LOCAL = ROOT / ".local"
LOGS = LOCAL / "tests"
OFFLINE = (
    "animals", "buildings", "camera", "environment", "item_stacks",
    "statues", "tour", "vegetation", "water",
)
CACHED = (
    "building_height", "engravings", "finish", "lighting", "materials", "residents",
    "sections", "section_stress", "stones", "trees", "unexplored", "voxels", "import",
)


def godot_path():
    if os.getenv("GODOT"):
        return os.environ["GODOT"]
    if shutil.which("godot"):
        return "godot"
    if os.name == "nt":
        # Same fallback directory as run.cmd.
        folder = Path(ROOT.anchor) / "godot"
        for pattern in ("Godot_v4*_win64_console.exe", "Godot_v4*_win64.exe"):
            matches = sorted(folder.glob(pattern))
            if matches:
                return str(matches[-1])
    return "godot"


def run(godot, case, timeout):
    command = [godot, "--headless", "--script", f"tests/{case}.gd"]
    if case == "tour":
        command.extend(["--fixed-fps", "60"])
    log = LOGS / f"{case}.log"
    with log.open("wb") as output:
        try:
            result = subprocess.run(command, cwd=ROOT, stdout=output, stderr=subprocess.STDOUT,
                                    timeout=timeout)
        except subprocess.TimeoutExpired:
            print(f"FAIL {case} timed out after {timeout}s ({log})")
            return False
    # A script error can leave Godot's exit status at zero.
    errors = [line for line in log.read_text("utf-8", errors="replace").splitlines() if "ERROR:" in line]
    if result.returncode or errors:
        print(f"FAIL {case} exit={result.returncode} ({log})")
        for line in errors[:3]:
            print("    " + line)
        return False
    print(f"PASS {case}", flush=True)
    return True


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("cases", nargs="*", help="Only run these checks: " + ", ".join(OFFLINE + CACHED))
    parser.add_argument("--cached", action="store_true", help="Include checks using the local asset cache")
    parser.add_argument("--godot", default=godot_path(), help="Godot 4.8 executable (default: GODOT or godot)")
    parser.add_argument("--timeout", type=int, default=180, help="Seconds per check (default: 180)")
    args = parser.parse_args()
    if args.timeout <= 0:
        parser.error("--timeout must be positive")
    if args.cases and args.cached:
        parser.error("Use either explicit check names or --cached")
    cases = args.cases or (OFFLINE + CACHED if args.cached else OFFLINE)
    for case in cases:
        if case not in OFFLINE + CACHED:
            parser.error(f"Unknown check: {case}")
    godot = shutil.which(args.godot)
    if not godot:
        parser.error("Godot not found. Set GODOT or pass --godot.")
    if any(case in CACHED for case in cases):
        required = [LOCAL / "library.json", LOCAL / "assets.bin"]
        if set(cases).difference(OFFLINE, {"building_height", "import", "voxels"}):
            required.append(LOCAL / "bin" / ("voxel.exe" if os.name == "nt" else "voxel"))
        for path in required:
            if not path.is_file():
                parser.error(f"Missing {path}. See README.md for first-run setup.")
    LOGS.mkdir(parents=True, exist_ok=True)
    failed = [case for case in cases if not run(godot, case, args.timeout)]
    print(f"{len(cases) - len(failed)}/{len(cases)} passed. Logs: {LOGS}")
    return int(bool(failed))


if __name__ == "__main__":
    raise SystemExit(main())
