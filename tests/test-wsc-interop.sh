#!/usr/bin/env bash
# Regression tests for the experimental WSC interoperability options (patch 160).
#
#  1. Host unit test of the identity helpers (SHA-1 vectors, UUID-E derivation, serial).
#  2. Patched-source assertions: defaults keep the upstream behaviour, the controller
#     destination is never overridden, and the diagnostics never log secrets.
#
# Usage: tests/test-wsc-interop.sh [path/to/prplMesh-6.0.1.tar.gz]
set -euo pipefail

script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
repo_root=$(cd -- "$script_dir/.." && pwd)
want_hash=68602c7bdf521de1797c0e58e66bb45cf105726dfd5a75d8429038012e19a702
url=https://gitlab.com/prpl-foundation/prplmesh/prplMesh/-/archive/6.0.1/prplMesh-6.0.1.tar.gz

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }

tarball=${1:-$work/prplMesh-6.0.1.tar.gz}
[[ -f "$tarball" ]] || curl -fsSL --retry 3 -o "$tarball" "$url"
echo "$want_hash  $tarball" | sha256sum -c - >/dev/null

patched=()
for variant in agent full; do
    pkg="$repo_root/package/prplmesh-mt7621-$variant"
    src="$work/$variant"
    mkdir -p "$src"
    tar -C "$src" --strip-components=1 -xzf "$tarball" 2>/dev/null
    for p in "$pkg"/patches/*.patch; do
        patch -d "$src" -p1 -s <"$p" || fail "$variant: $(basename "$p") does not apply"
    done
    patched+=("$src")

    m1="$src/framework/tlvf/src/src/WSC/m1.cpp"
    m1h="$src/framework/tlvf/src/include/tlvf/WSC/m1.h"
    task="$src/agent/src/beerocks/slave/tasks/ap_autoconfiguration_task.cpp"
    uci="$src/framework/platform/bpl/cfg/uci/bpl_cfg.cpp"
    opts="$src/agent/src/beerocks/slave/interop_options.h"

    # Default UUID-E stays all 0xFF unless explicitly requested.
    grep -q 'bool use_uuid_e = false;' "$m1h" || fail "$variant: use_uuid_e must default to false"
    grep -q 'std::memset(uuide_attr->data(), 0xff' "$m1" || fail "$variant: 0xFF UUID-E removed"
    # Option defaults.
    grep -q 'bool uuid_e_derived = false;' "$opts" || fail "$variant: uuid_e default"
    grep -q 'bool serial_stable  = false;' "$opts" || fail "$variant: serial default"
    grep -q 'bool diagnostics    = false;' "$opts" || fail "$variant: diagnostics default"
    # Only whitelisted names are readable through the interop accessor.
    grep -q 'name != "wsc_controller_mac_override"' "$uci" || fail "$variant: override not whitelisted"
    grep -q 'name != "wsc_uuid_e_mode" && name != "wsc_serial_mode" && name != "wsc_diagnostics"' \
        "$uci" || fail "$variant: interop option whitelist missing"
    # Controller destination is still the response source address, never overridden.
    [[ $(grep -c 'db->controller_info.bridge_mac *= src_mac;' "$task") -eq 1 ]] ||
        fail "$variant: controller destination assignment changed"
    # The WSC M1 MAC attribute stays the AL MAC.
    grep -q 'cfg.mac *= db->bridge.mac;' "$task" || fail "$variant: M1 MAC attribute changed"
    # Diagnostics must not print secrets or key material.
    if grep '\[interop\]' "$task" | grep -qiE 'nonce|pub_key|public_key|passphrase|psk|auth_key|key_wrap'; then
        fail "$variant: a diagnostic line mentions secret material"
    fi
done

# Controller MAC override: only the WSC M1 may use it; the discovered identity is kept.
for src in "${patched[@]}"; do
    th="$src/agent/src/beerocks/slave/son_slave_thread.cpp"
    # Default argument keeps every other caller on the discovered controller.
    grep -q 'const sMacAddr \*wsc_m1_dst_override = nullptr' \
        "$src/agent/src/beerocks/slave/son_slave_thread.h" || fail "override must default to null"
    grep -q 'wsc_m1_dst_override ? \*wsc_m1_dst_override : db->controller_info.bridge_mac' "$th" ||
        fail "WSC destination selection changed"
    [[ $(grep -c 'wsc_m1_dst_override' "$th") -eq 2 ]] || fail "override used outside the WSC case"
    [[ $(grep -c 'db->controller_info.bridge_mac *= src_mac;' \
        "$src/agent/src/beerocks/slave/tasks/ap_autoconfiguration_task.cpp") -eq 1 ]] ||
        fail "discovered controller identity must still be stored separately"
    # The controller identity is never assigned from the override.
    if grep -rn 'controller_info.bridge_mac *= *\(wsc_\|override\)' "$src/agent" >/dev/null; then
        fail "override leaks into controller_info.bridge_mac"
    fi
done

# Both variants carry byte-identical interop sources.
for f in agent/src/beerocks/slave/interop_options.h agent/src/beerocks/slave/wsc_identity.h \
    agent/src/beerocks/slave/tasks/ap_autoconfiguration_task.cpp; do
    cmp "${patched[0]}/$f" "${patched[1]}/$f" || fail "variants differ in $f"
done

# Host unit test of the identity helpers.
cat >"$work/t.cpp" <<'C'
#include "wsc_identity.h"
#include <cassert>
#include <cstring>
#include <vector>
using namespace beerocks::wsc_identity;

static std::string sha1_hex(const std::string &s)
{
    Sha1 h;
    h.update(reinterpret_cast<const uint8_t *>(s.data()), s.size());
    auto d = h.finish();
    char b[41];
    for (int i = 0; i < 20; ++i) {
        std::snprintf(b + 2 * i, 3, "%02x", d[i]);
    }
    return b;
}

int main()
{
    assert(sha1_hex("abc") == "a9993e364706816aba3e25717850c26c9cd0d89d");
    assert(sha1_hex("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq") ==
           "84983e441c3bd26ebaae4aa1f95129e5e54670f1");
    assert(sha1_hex("") == "da39a3ee5e6b4b0d3255bfef95601890afd80709");

    const uint8_t mac1[6] = {0x02, 0, 0, 0, 0, 0x01};
    const uint8_t mac2[6] = {0x02, 0, 0, 0, 0, 0x02};
    // Expected values computed independently with Python hashlib using the same construction.
    assert(uuid_to_string(uuid_from_mac(mac1)) == "d4c48495-1b46-5f88-9df0-25af35ca35f7");
    assert(uuid_to_string(uuid_from_mac(mac2)) == "ed0bfab2-2afe-50f2-9fcb-5dc0a86a824e");
    // Stable: same input, same output; version 5 and RFC 4122 variant bits.
    assert(uuid_from_mac(mac1) == uuid_from_mac(mac1));
    assert((uuid_from_mac(mac1)[6] >> 4) == 5);
    assert((uuid_from_mac(mac1)[8] & 0xc0) == 0x80);
    // Never the all-0xFF placeholder.
    std::array<uint8_t, 16> ff;
    ff.fill(0xff);
    assert(!(uuid_from_mac(mac1) == ff));
    assert(synthetic_serial_from_al_mac(mac1) == "prplmesh-020000000001");

    // Controller MAC override validation.
    std::vector<std::array<uint8_t, 6>> local = {{{0x02, 0, 0, 0, 0, 0x01}},
                                                 {{0x02, 0, 0, 0, 0, 0x02}}};
    std::array<uint8_t, 6> out{};
    auto v = [&](const char *t) { return validate_controller_mac_override(t, local, out); };
    assert(v("") == eMacOverrideStatus::EMPTY);
    assert(v("06:10:35:ff:e0:a4") == eMacOverrideStatus::OK); // locally administered unicast
    assert(out[0] == 0x06 && out[5] == 0xa4);
    assert(v("06:10:35:FF:E0:A4") == eMacOverrideStatus::OK); // case-insensitive
    assert(v("00:00:00:00:00:00") == eMacOverrideStatus::ZERO);
    assert(v("ff:ff:ff:ff:ff:ff") == eMacOverrideStatus::BROADCAST);
    assert(v("01:80:c2:00:00:13") == eMacOverrideStatus::MULTICAST);
    assert(v("33:33:00:00:00:01") == eMacOverrideStatus::MULTICAST);
    assert(v("02:00:00:00:00:01") == eMacOverrideStatus::LOCAL_ADDRESS);
    assert(v("02:00:00:00:00:02") == eMacOverrideStatus::LOCAL_ADDRESS);
    assert(v("06:10:35:ff:e0") == eMacOverrideStatus::BAD_SYNTAX);
    assert(v("06-10-35-ff-e0-a4") == eMacOverrideStatus::BAD_SYNTAX);
    assert(v("06:10:35:ff:e0:a4 ") == eMacOverrideStatus::BAD_SYNTAX);
    assert(v("06:10:35:ff:e0:zz") == eMacOverrideStatus::BAD_SYNTAX);
    assert(v("0610.35ff.e0a4xx") == eMacOverrideStatus::BAD_SYNTAX);
    return 0;
}
C
g++ -std=c++14 -Wall -Werror -I"${patched[0]}/agent/src/beerocks/slave" -o "$work/t" "$work/t.cpp"
"$work/t"

printf 'WSC_INTEROP=PASS\n'
