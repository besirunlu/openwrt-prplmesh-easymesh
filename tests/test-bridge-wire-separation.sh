#!/usr/bin/env bash
# Regression test: the private bridge and the wired backhaul port are independent settings.
#
# Applies the package patch series to the pristine prplMesh tarball (downloaded and
# hash-checked when not given), asserts that no consumer derives the bridge from the
# wired backhaul interface, and runs a host unit test of the bridge selection helper.
#
# Usage: tests/test-bridge-wire-separation.sh [path/to/prplMesh-6.0.1.tar.gz]
set -euo pipefail

script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
repo_root=$(cd -- "$script_dir/.." && pwd)
want_hash=68602c7bdf521de1797c0e58e66bb45cf105726dfd5a75d8429038012e19a702
url=https://gitlab.com/prpl-foundation/prplmesh/prplMesh/-/archive/6.0.1/prplMesh-6.0.1.tar.gz

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

tarball=${1:-$work/prplMesh-6.0.1.tar.gz}
[[ -f "$tarball" ]] || curl -fsSL --retry 3 -o "$tarball" "$url"
echo "$want_hash  $tarball" | sha256sum -c - >/dev/null

fail() { echo "FAIL: $*" >&2; exit 1; }

for variant in agent full; do
    pkg="$repo_root/package/prplmesh-mt7621-$variant"
    src="$work/$variant"
    mkdir -p "$src"
    tar -C "$src" --strip-components=1 -xzf "$tarball"
    for p in "$pkg"/patches/*.patch; do
        patch -d "$src" -p1 -s <"$p" || fail "$variant: $(basename "$p") does not apply"
    done

    agent_main="$src/agent/src/beerocks/slave/beerocks_agent_main.cpp"
    master_main="$src/controller/src/beerocks/master/beerocks_master_main.cpp"
    uci_cfg="$src/framework/platform/bpl/cfg/uci/bpl_cfg.cpp"

    # The bridge override must come from the dedicated option only.
    for f in "$agent_main" "$master_main"; do
        grep -q 'bpl_cfg_get_bridge_iface(' "$f" || fail "$variant: $f lacks bridge option"
        if grep -q 'bpl_cfg_get_backhaul_wire_iface(configured_bridge_iface' "$f"; then
            fail "$variant: $f derives the bridge from the wired backhaul interface"
        fi
    done
    # The wired backhaul interface is still used for the wired port only.
    grep -q 'bpl_cfg_get_backhaul_wire_iface(db->ethernet.wan.iface_name)' "$agent_main" ||
        fail "$variant: agent no longer applies backhaul_wire_iface to the wired port"
    # cfg_get_private_bridge_iface() must not read the wired backhaul option.
    awk '/^bool cfg_get_private_bridge_iface/,/^}/' "$uci_cfg" >"$work/fn.txt"
    [[ -s "$work/fn.txt" ]] || fail "$variant: cfg_get_private_bridge_iface not found"
    if grep -q 'backhaul_wire_iface' "$work/fn.txt"; then
        fail "$variant: cfg_get_private_bridge_iface still uses the wired backhaul option"
    fi
done

# Host unit test of the selection helper, compiled from the header the patch adds.
hdr="$work/bpl_cfg_bridge_utils.h"
sed -n '/^+++ b\/framework\/platform\/bpl\/cfg\/uci\/bpl_cfg_bridge_utils.h/,/^diff --git\|^--- a\//p' \
    "$repo_root/package/prplmesh-mt7621-agent/patches/140-separate-bridge-and-wired-backhaul.patch" |
    sed -n 's/^+\(.*\)$/\1/p' | sed '1d' >"$hdr"
[[ -s "$hdr" ]] || fail "could not extract bridge helper header"
cat >"$work/t.cpp" <<'C'
#include "bpl_cfg_bridge_utils.h"
#include <cassert>
using beerocks::bpl::bridge_cfg_utils::select_private_bridge_iface;
int main()
{
    assert(select_private_bridge_iface("br-lan", "br-lan") == "br-lan");
    assert(select_private_bridge_iface("br-mesh", "br-lan") == "br-mesh");
    assert(select_private_bridge_iface("", "br-lan") == "br-lan");
    return 0;
}
C
g++ -std=c++14 -Wall -Werror -I"$work" -o "$work/t" "$work/t.cpp"
"$work/t"

printf 'BRIDGE_WIRE_SEPARATION=PASS\n'
