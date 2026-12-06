#!/bin/bash
# Compile le moteur Pixal3D (pixal3d.cpp, MIT, GGML + Metal) avec la petite sortie « occupation » de Bricolo.
# Résultat : build/pixal3d-helper/ (trellis-cli + bibliothèques ggml), copié dans l'app par make_app.sh.
# Prérequis : Xcode, cmake (brew install cmake).
set -euo pipefail
cd "$(dirname "$0")/.."
COMMIT=142105033299568be2e889f55a4f36cef3723e7b
SRC=build/pixal3d.cpp
if [ ! -d "$SRC/.git" ]; then
  git clone -q https://github.com/raven38/pixal3d.cpp.git "$SRC"
fi
git -C "$SRC" fetch -q --depth 1 origin "$COMMIT" 2>/dev/null || true
git -C "$SRC" checkout -q -f "$COMMIT"
git -C "$SRC" submodule update --init --depth 1 -q
git -C "$SRC" apply "$PWD/tools/pixal3d-dump-coords.patch"
cmake -S "$SRC" -B "$SRC/build" -DCMAKE_BUILD_TYPE=Release >/dev/null
cmake --build "$SRC/build" -j "$(sysctl -n hw.ncpu)" --target trellis-cli
OUT=build/pixal3d-helper
rm -rf "$OUT"; mkdir -p "$OUT"
cp "$SRC/build/trellis-cli" "$OUT/"
cp "$SRC"/build/libggml*.0.dylib "$OUT/"
install_name_tool -add_rpath @executable_path "$OUT/trellis-cli"
for f in "$OUT"/*; do codesign --force --sign - "$f" >/dev/null 2>&1 || true; done
echo "→ $OUT"
