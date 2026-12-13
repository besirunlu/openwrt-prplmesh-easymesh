#!/usr/bin/env bash
# Collect the two MT7621 APK variants into separate directories and write
# BUILD-INFO.txt (sizes, SHA256, ELF architecture, NEEDED libraries).
#
# Usage: collect-mt7621.sh SDK_DIR OUT_DIR
set -euo pipefail

[[ $# -eq 2 ]] || { echo "Usage: $0 SDK_DIR OUT_DIR" >&2; exit 2; }
sdk=$(readlink -f "$1")
out=$(readlink -m "$2")
apk_bin="$sdk/staging_dir/host/bin/apk"
readelf_bin=$(find "$sdk/staging_dir" -path '*toolchain-*/bin/*-readelf' -print -quit)
[[ -x "$apk_bin" && -x "$readelf_bin" ]] || { echo "SDK tools not found" >&2; exit 1; }

version=6.0.1-r12
declare -A variant=(
    [prplmesh-mt7621-agent]=agent-only
    [prplmesh-mt7621-full]=controller-agent
)

rm -rf -- "$out"
mkdir -p "$out/dependencies"
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT

for pkg in "${!variant[@]}"; do
    dir="$out/${variant[$pkg]}"
    mkdir -p "$dir"
    mapfile -t found < <(find "$sdk/bin/packages/mipsel_24kc" -type f -name "${pkg}-${version}.apk")
    [[ ${#found[@]} -eq 1 ]] || { echo "Expected one ${pkg} APK" >&2; exit 1; }
    cp -- "${found[0]}" "$dir/"
    root="$scratch/$pkg"
    mkdir -p "$root"
    "$apk_bin" extract --allow-untrusted --destination "$root" "${found[0]}" >/dev/null
    {
        echo "EXPERIMENTAL: not validated on physical hardware or against any EasyMesh controller."
        echo "Package: $pkg-$version ($(basename "${found[0]}"))"
        echo "Target: ramips/mt7621, mipsel_24kc, OpenWrt 25.12.6"
        echo "Source commit: ${GITHUB_SHA:-local}"
        echo "Compressed size (bytes): $(stat -c %s "${found[0]}")"
        echo "Installed size (bytes): $(find "$root" -type f -printf '%s\n' | awk '{s+=$1} END {print s}')"
        echo
        echo "ELF check (class/data/machine and NEEDED libraries):"
        while IFS= read -r elf; do
            if head -c 4 "$elf" | grep -q 'ELF'; then
                echo "== ${elf#"$root"/}"
                "$readelf_bin" -h "$elf" | grep -E 'Class:|Data:|Machine:' | sed 's/^ */  /'
                "$readelf_bin" -d "$elf" | grep NEEDED | sed 's/.*\[\(.*\)\]/  NEEDED \1/'
            fi
        done < <(find "$root/opt" "$root/usr/lib" -type f | sort)
    } > "$dir/BUILD-INFO.txt"
    (cd "$dir" && sha256sum -- *.apk > SHA256SUMS)
done

# Reference-only copies of the dependency APKs built by the SDK. They are NOT
# meant to replace system libraries on the device.
find "$sdk/bin/packages/mipsel_24kc" -type f -name '*.apk' \
    ! -name 'prplmesh-mt7621-*' -exec cp -t "$out/dependencies/" {} +
(cd "$out/dependencies" && sha256sum -- *.apk > SHA256SUMS)
echo "Collected into $out"
