#!/usr/bin/env bash
set -euo pipefail
cd -- "$(dirname -- "${BASH_SOURCE[0]}")"
mkdir -p .local/bin
if [[ ! -x .local/reader || native/reader.cpp -nt .local/reader ]]; then
  g++ -std=c++20 -O3 -Wall -Wextra native/reader.cpp -o ".local/reader.$$" -lcrypto
  mv ".local/reader.$$" .local/reader
fi
if [[ ! -x .local/bin/voxel || native/voxel.cpp -nt .local/bin/voxel || native/voxel_codec.hpp -nt .local/bin/voxel || native/voxel_surface.hpp -nt .local/bin/voxel || native/voxel_wood.hpp -nt .local/bin/voxel ]]; then
  g++ -std=c++20 -O3 -Wall -Wextra native/voxel.cpp -o ".local/voxel.$$"
  mv ".local/voxel.$$" .local/bin/voxel
fi
if [[ ! -s .local/library.json || ! -s .local/assets.bin || ! -s .local/worlds.json || ! -s .local/worlds.bin || tools/render_assets.py -nt .local/library.json || tools/density.py -nt .local/library.json || tools/voxels.py -nt .local/library.json || tools/prepare.py -nt .local/library.json || tools/worlds.py -nt .local/library.json || tools/material_tables.py -nt .local/library.json || native/voxel_surface.hpp -nt .local/library.json || "${ENSHROUDED_DIR:-$HOME/.local/share/Steam/steamapps/common/Enshrouded}/enshrouded.kfc" -nt .local/library.json ]]; then
  python3 tools/prepare.py
fi
exec godot --path "$PWD" "$@"
