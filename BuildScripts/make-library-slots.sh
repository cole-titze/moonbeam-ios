#!/bin/sh
# Xcode build phase (iOS app target): make two isolated copies of the streaming
# library so the app can run two streams at once.
#
# moonlight-common-c keeps one session per process (it is full of globals). For
# each copy N, `ld -r` merges every object of libmoonlight-common.a into one
# object, adds the alias MbN_LiFoo for each public function listed in
# VoidLink/Stream/LibrarySlots.symbols, and exports only those aliases. Every
# other global (including enet and nanors) becomes private to that object, so
# the two copies share no state. The app-side shim (LibrarySlots.inc, generated
# by gen-library-slots.py) provides the usual LiFoo names on top.
set -eu

LIB="${BUILT_PRODUCTS_DIR}/libmoonlight-common.a"
SYMBOLS="${PROJECT_DIR}/VoidLink/Stream/LibrarySlots.symbols"
OUT="${BUILT_PRODUCTS_DIR}/libmoonlight-slots.a"
WORK="${DERIVED_FILE_DIR}/moonlight-slots"

rm -rf "$WORK"
mkdir -p "$WORK"

# Each listed function must exist, or the generated shim won't link.
nm -g --defined-only "$LIB" | awk 'NF==3 {print $3}' | sort -u > "$WORK/defined.txt"
missing=0
while read -r name; do
    if ! grep -qx "_${name}" "$WORK/defined.txt"; then
        echo "error: ${name} is in LibrarySlots.symbols but not in libmoonlight-common.a; run BuildScripts/gen-library-slots.py" >&2
        missing=1
    fi
done < "$SYMBOLS"
[ "$missing" = 0 ]

objs=""
for slot in 1 2; do
    : > "$WORK/exports$slot.txt"
    : > "$WORK/aliases$slot.txt"
    while read -r name; do
        echo "_Mb${slot}_${name}" >> "$WORK/exports$slot.txt"
        printf -- '-Wl,-alias,_%s,_Mb%s_%s\n' "$name" "$slot" "$name" >> "$WORK/aliases$slot.txt"
    done < "$SYMBOLS"

    thin=""
    for arch in $ARCHS; do
        target="${arch}-${LLVM_TARGET_TRIPLE_VENDOR}-${LLVM_TARGET_TRIPLE_OS_VERSION}${LLVM_TARGET_TRIPLE_SUFFIX:-}"
        o="$WORK/slot${slot}-${arch}.o"
        # shellcheck disable=SC2046
        xcrun clang -r -nostdlib -target "$target" -isysroot "$SDKROOT" \
            -Wl,-all_load "$LIB" \
            $(cat "$WORK/aliases$slot.txt") \
            -Wl,-exported_symbols_list,"$WORK/exports$slot.txt" \
            -o "$o"
        thin="$thin $o"
    done
    # shellcheck disable=SC2086
    xcrun lipo -create $thin -output "$WORK/slot${slot}.o"
    objs="$objs $WORK/slot${slot}.o"
done

# Neither copy may export anything but its MbN_ names.
for slot in 1 2; do
    if nm -g --defined-only "$WORK/slot${slot}.o" | awk 'NF==3 {print $3}' | grep -v "^_Mb${slot}_" | grep -q .; then
        echo "error: slot ${slot} exports symbols other than _Mb${slot}_*" >&2
        exit 1
    fi
done

rm -f "$OUT"
# shellcheck disable=SC2086
xcrun libtool -static -no_warning_for_no_symbols -o "$OUT" $objs
