#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# Regenerate checked-in PNGs using librsvg. No external images or fonts.
set -euo pipefail
cd "$(dirname "$0")/.."
dest=App/Assets.xcassets/AppIcon.appiconset
mkdir -p "$dest"
for size in 16 32 64 128 256 512 1024; do
    rsvg-convert -w "$size" -h "$size" docs/code-icon.svg -o "$dest/code-$size.png"
done
