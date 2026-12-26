#!/bin/bash
set -euo pipefail
umask 077
root="$(cd "$(dirname "$0")" && pwd)"
if [[ $# != 3 || ! "$1" =~ ^[A-Za-z][A-Za-z0-9]+$ || ! "$2" =~ ^[A-Za-z][A-Za-z0-9]+$ ]]; then
    echo 'Usage: bash build-metal.sh <kernel stem> <bench stem> <new build path>' >&2
    exit 2
fi
source="$root/Metal/$1.metal"
driver="$root/Bench/$2.mm"
test -f "$source" && test -f "$driver" || exit 2
mkdir "$3"
out="$(cd "$3" && pwd)"
math=fast
if [[ "$1" == Vocabulary ]]; then math=safe; fi
xcrun -sdk macosx metal -std=metal4.0 -fmetal-math-mode="$math" -c "$source" -o "$out/code.air"
xcrun -sdk macosx metallib "$out/code.air" -o "$out/kernel.metallib"
xcrun clang++ -std=c++20 -O3 -fobjc-arc -Wall -Wextra -Werror -I "$root/Bench" "$driver" \
    -framework Foundation -framework Metal -o "$out/bench"
