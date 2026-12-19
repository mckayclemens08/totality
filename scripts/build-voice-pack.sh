#!/bin/sh
# Builds the voice pack from a folder FluidAudio has already downloaded into, which it checks as it goes,
# with every .mlpackage compiled beside itself (`xcrun coremlcompiler compile <pkg> <its folder>`). Run this only when the FluidAudio pin moves. Then publish the result as a GitHub
# release asset and put its new tag and hash in embed-voice-pack.sh.
#
#   scripts/build-voice-pack.sh <FluidAudio models folder> <output.tar.gz>
set -eu
models=$1
output=$2
here=$(cd "$(dirname "$0")" && pwd)
en=kokoro-82m-coreml/ANE-v3/8707eee7982d47e7d8010b20af482dff78ef3ca4/en
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

mkdir -p "$work/Voice/$en/fast" "$work/Voice/$en/voices"
cp -R "$models/kokoro" "$work/Voice/kokoro"
# Michael runs off the GPU without the folded generator (NaturalSpeechEngine.swift), so the decoder and
# fold buckets, about 525 MB, aren't loaded and stay out.
for item in manifest.json base-index-v3.json vocoder-v2-index-v3.json vocab.json base; do
    cp -R "$models/$en/$item" "$work/Voice/$en/$item"
done
cp -R "$models/$en"/fast/*.mlmodelc "$work/Voice/$en/fast/"
# FluidAudio always loads its default voice, Heart, even though only Michael speaks.
cp "$models/$en/voices/am_michael.bin" "$models/$en/voices/af_heart.bin" "$work/Voice/$en/voices/"
find "$work/Voice" -name '*.mlpackage' -prune -exec rm -rf {} +
find "$work/Voice" -name '.DS_Store' -delete
cp "$here/voice-pack/LICENSE.txt" "$here/voice-pack/NOTICE.txt" "$work/Voice/"

COPYFILE_DISABLE=1 tar -C "$work" -czf "$output" Voice
shasum -a 256 "$output"
