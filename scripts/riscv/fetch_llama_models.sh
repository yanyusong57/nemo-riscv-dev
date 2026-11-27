#!/usr/bin/env bash
# Download tiny llama2.c "TinyStories" GGUF models usable with the pinned (Dec 2023) llama.cpp
# into build-riscv/models (gitignored). stories15M-q4_0.gguf ships with an empty vocab string
# (token 30143) that this llama.cpp asserts on, so a fixed copy *-fixed.gguf is written.
set -euo pipefail
NEMO=$(cd "$(dirname "$0")/../.." && pwd)
DIR=${DIR:-$NEMO/build-riscv/models}
URL=https://huggingface.co/ggml-org/models/resolve/main/tinyllamas
mkdir -p "$DIR"
for f in stories260K.gguf stories15M-q4_0.gguf; do
  [ -s "$DIR/$f" ] || curl -fsSL -o "$DIR/$f" "$URL/$f"
done
python3 -I "$NEMO/scripts/riscv/gguf_fix_empty_token.py" "$DIR/stories15M-q4_0.gguf" "$DIR/stories15M-q4_0-fixed.gguf"
ls -l "$DIR"
