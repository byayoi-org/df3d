#!/usr/bin/env bash
set -euo pipefail
cd -- "$(dirname -- "${BASH_SOURCE[0]}")"
mkdir -p .local/bin
touch .local/.gdignore
build_helper() {
  local output="$1" source="$2" dependency
  shift 2
  for dependency in "$source" native/*.hpp native/*.inc; do
    if [[ ! -x "$output" || "$dependency" -nt "$output" ]]; then
      "${CXX:-g++}" -std=c++20 -O3 -pthread -Wall -Wextra "$source" -o "$output.$$" "$@"
      mv "$output.$$" "$output"
      break
    fi
  done
}
build_helper .local/reader native/reader.cpp -lcrypto
build_helper .local/bin/voxel native/voxel.cpp
if [[ ! -s .local/bin/gdextension_interface.h || "$(command -v "${GODOT:-godot}")" -nt .local/bin/gdextension_interface.h ]]; then
  (cd .local/bin && "${GODOT:-godot}" --headless --dump-gdextension-interface --quiet)
fi
if [[ ! -s .local/bin/heap.so || native/heap.cpp -nt .local/bin/heap.so || .local/bin/gdextension_interface.h -nt .local/bin/heap.so ]]; then
  "${CXX:-g++}" -std=c++20 -O2 -fPIC -shared -Wall -Wextra -I.local/bin native/heap.cpp -ldl -o ".local/bin/heap.so.$$"
  mv ".local/bin/heap.so.$$" .local/bin/heap.so
fi
cp -u native/heap.gdextension.in .local/bin/heap.gdextension
for name in fortress_rays history; do
  shader_cache=(.godot/imported/"$name".glsl-*.res)
  if [[ "shaders/$name.glsl" -nt "${shader_cache[0]}" ]]; then
    "${GODOT:-godot}" --headless --path "$PWD" --import --quiet
    break
  fi
done
if [[ "${1:-}" == "-BuildOnly" ]]; then exit 0; fi
if [[ ! -s .local/library.json || ! -s .local/assets.bin ]]; then
  python3 tools/prepare.py
fi
exec "${GODOT:-godot}" --path "$PWD" "$@"
