#!/bin/bash
set -euo pipefail
umask 077
root="$(cd "$(dirname "$0")" && pwd)"
src="$(cd "$1/SwiftPackage/Sources" && pwd)"
mkdir "$2"
out="$(cd "$2" && pwd)"
printf 'module Meter { header "Rows.h" export * }\n' > "$out/module.modulemap"
cp "$src/Meter/include/Rows.h" "$out/"
xcrun clang -O3 -Wall -Werror -I "$out" -c "$src/Meter/Rows.c" -o "$out/Rows.o"
xcrun swiftc -swift-version 6 -O -parse-as-library -enable-experimental-feature Lifetimes \
    -enable-upcoming-feature NonisolatedNonsendingByDefault -I "$out" \
    "$src"/TRQwenKit/{HashSettings,Language,Manifest,Problem,RowRecipe,RowTable}.swift \
    "$root"/Functions/*.swift "$out/Rows.o" -o "$out/probe"
