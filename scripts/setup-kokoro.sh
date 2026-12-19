#!/bin/bash
# Usage: scripts/setup-kokoro.sh [HartonEnglish checkout] [local model archive]
set -euo pipefail
base="$HOME/Library/Application Support/EasydictPlus"
target="$base/kokoro-v1.0-fp32"
if [[ -e "$target" ]]; then
    echo "Already present: $target"
    exit 0
fi
mkdir -p "$base"
stage=$(mktemp -d "$base/.install.XXXXXX")
trap 'rm -rf "$stage"' EXIT
archive="${2:-}"
if [[ -z "$archive" ]]; then
    archive="$stage/model.tar.bz2"
    curl -fL --retry 3 -o "$archive" \
        https://github.com/k2-fsa/sherpa-onnx/releases/download/tts-models/kokoro-multi-lang-v1_0.tar.bz2
fi
digest=$(shasum -a 256 < "$archive" | awk '{print $1}')
[[ "$digest" == 60703707bc05ccd48d60e1eb723f38b07d6e474795a0b6a588d7220400e0f7a4 ]] || { echo 'Invalid archive' >&2; exit 1; }
tar -xjf "$archive" -C "$stage"
model="$stage/kokoro-multi-lang-v1_0"
mkdir "$stage/voice"
cp "$model"/{LICENSE,README.md,model.onnx,voices.bin,tokens.txt,lexicon-us-en.txt} "$stage/voice/"
if [[ -n "${1:-}" ]]; then
    cp -R "$1/HartonEnglish/Resources/"{KokoroG2P,english-pronunciations.txt} "$stage/voice/"
fi
mv "$stage/voice" "$target"
