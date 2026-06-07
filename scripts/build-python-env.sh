#!/usr/bin/env bash
# Assembles a relocatable Python with mlx-vlm + huggingface_hub into build/python/.
# Run on an Apple Silicon Mac. Produces the tree bundled into Maya.app/Contents/Resources.
set -euo pipefail

cd "$(dirname "$0")/.."
ROOT="$(pwd)"
BUILD="$ROOT/build"
PY_DIR="$BUILD/python"

# python-build-standalone "install_only" build (relocatable). Pin a known-good release.
PBS_RELEASE="20240814"
PY_VERSION="3.11.9"
TARBALL="cpython-${PY_VERSION}+${PBS_RELEASE}-aarch64-apple-darwin-install_only.tar.gz"
URL="https://github.com/indygreg/python-build-standalone/releases/download/${PBS_RELEASE}/${TARBALL}"

rm -rf "$PY_DIR"
mkdir -p "$BUILD"
echo "Downloading $TARBALL ..."
curl -L --fail -o "$BUILD/$TARBALL" "$URL"
tar -xzf "$BUILD/$TARBALL" -C "$BUILD"   # extracts to $BUILD/python
rm "$BUILD/$TARBALL"

PYBIN="$PY_DIR/bin/python3"
echo "Installing dependencies ..."
"$PYBIN" -m pip install --upgrade pip
"$PYBIN" -m pip install mlx-vlm huggingface_hub hf_transfer

echo "Pruning ..."
find "$PY_DIR" -type d -name "__pycache__" -prune -exec rm -rf {} +
find "$PY_DIR" -type d -name "tests" -prune -exec rm -rf {} +
find "$PY_DIR" -type d -name "test" -prune -exec rm -rf {} +

echo "Done: $PY_DIR"
"$PYBIN" -c "import mlx_vlm, huggingface_hub; print('python env OK')"
