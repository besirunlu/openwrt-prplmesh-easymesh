#!/usr/bin/env bash
# Regression tests for the nl80211 HAL client discovery and metrics (patch 180).
#
#  1. Host unit tests of the hostapd STA reply parser and the survey utilization tracker.
#  2. Patched-source assertions: existing-client enumeration is implemented, live events carry
#     the BSSID, unsupported capabilities are not advertised, and the r4/r5 options and the
#     "controller-driven Wi-Fi configuration disabled" default are untouched.
#
# Usage: tests/test-nl80211-clients.sh [path/to/prplMesh-6.0.1.tar.gz]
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

for variant in agent full; do
    pkg="$repo_root/package/prplmesh-mt7621-$variant"
    src="$work/$variant"
    mkdir -p "$src"
    tar -C "$src" --strip-components=1 -xzf "$tarball" 2>/dev/null
    for p in "$pkg"/patches/*.patch; do
        patch -d "$src" -p1 -s <"$p" || fail "$variant: $(basename "$p") does not apply"
    done

    hal="$src/common/beerocks/bwl/nl80211"
    base="$hal/base_wlan_hal_nl80211.cpp"
    ap="$hal/ap_wlan_hal_nl80211.cpp"
    mon="$hal/mon_wlan_hal_nl80211.cpp"

    # Enumeration is implemented and no longer a stub in both HALs.
    for f in "$ap" "$mon"; do
        awk '/::generate_connected_clients_events\(/,/^}/' "$f" | grep -q "NOT IMPLEMENTED" &&
            fail "$variant: $(basename "$f") generate_connected_clients_events is still a stub"
        awk '/::generate_connected_clients_events\(/,/^}/' "$f" | grep -q "enumerate_connected_clients" ||
            fail "$variant: $(basename "$f") does not enumerate clients"
    done
    grep -q '"STA-FIRST"' "$base" || fail "$variant: STA-FIRST not used"
    grep -q '"STA-NEXT "' "$base" || fail "$variant: STA-NEXT not used"
    # Live association events must not leave the BSSID zero.
    grep -q "Stock hostapd does not normally report the association frame" "$ap" ||
        fail "$variant: live STA_Connected BSSID defaulting missing"
    # No fabricated association frame for pre-existing clients.
    grep -q "association_frame_length = 0" "$ap" || fail "$variant: pre-existing client frame length"
    # Channel utilization and tx errors come from real counters.
    grep -q "m_survey_utilization.update" "$mon" || fail "$variant: survey utilization not used"
    grep -q "NL80211_STA_INFO_TX_FAILED" "$mon" || fail "$variant: tx failed not read"

    # Unsupported capabilities must not be advertised on the stock platform.
    cap="$src/agent/src/beerocks/slave/tasks/capability_reporting_task.cpp"
    awk '/#ifdef PRPLMESH_STOCK_OPENWRT_UCI/,/#else/' "$cap" |
        grep -q "support_unassociated_sta_link_metrics_on_operating_bssid     = false" ||
        fail "$variant: unassociated metrics capability still advertised"

    # r4/r5 options and the safe defaults are untouched by patch 180.
    ov=$(grep -c "wsc_m1_dst_override" "$src/agent/src/beerocks/slave/son_slave_thread.cpp")
    [[ "$ov" == 2 ]] || fail "$variant: WSC M1 override sites changed ($ov)"
    grep -q "option apply_controller_wifi_config '0'" "$pkg/files/prplmesh.config" ||
        fail "$variant: controller-driven Wi-Fi configuration default changed"
done

# Host unit tests of the pure helpers.
src="$work/agent/common/beerocks/bwl/nl80211"
cat >"$work/unit.cpp" <<'EOF'
#include "hostapd_sta_reply.h"
#include "survey_utilization.h"
#include <cstdio>
#include <cstdlib>

using namespace bwl::nl80211;
static int failures;
#define CHECK(c)                                                                                   \
    do {                                                                                           \
        if (!(c)) {                                                                                \
            std::fprintf(stderr, "CHECK failed line %d: %s\n", __LINE__, #c);                      \
            ++failures;                                                                            \
        }                                                                                          \
    } while (0)

int main()
{
    sHostapdStaReply r;
    CHECK(parse_hostapd_sta_reply("aa:bb:cc:dd:ee:ff\nflags=[AUTH][ASSOC][AUTHORIZED][HT]\n"
                                  "aid=3\nconnected_time=120\n", r));
    CHECK(r.mac == "aa:bb:cc:dd:ee:ff" && r.associated() && r.aid == 3 && r.connected_time == 120);
    // Authenticated only: not a client of the BSS yet
    CHECK(parse_hostapd_sta_reply("11:22:33:44:55:66\nflags=[AUTH]\n", r) && !r.associated());
    // No flags: connected_time decides
    CHECK(parse_hostapd_sta_reply("11:22:33:44:55:66\nconnected_time=5\n", r) && r.associated());
    CHECK(parse_hostapd_sta_reply("11:22:33:44:55:66\n", r) && !r.associated());
    // End of list and errors
    CHECK(!parse_hostapd_sta_reply("", r));
    CHECK(!parse_hostapd_sta_reply("OK\n", r));
    CHECK(!parse_hostapd_sta_reply("FAIL\n", r));
    CHECK(!parse_hostapd_sta_reply("aa:bb:cc:dd:ee\n", r));
    CHECK(!parse_hostapd_sta_reply("zz:bb:cc:dd:ee:ff\n", r));
    // CRLF tolerated
    CHECK(parse_hostapd_sta_reply("aa:bb:cc:dd:ee:ff\r\nflags=[ASSOC]\r\n", r) && r.associated());

    SurveyUtilizationTracker t;
    uint8_t u = 99, x = 99;
    // First sample: ratio since the driver started counting
    CHECK(t.update(5180, 1000, 500, 100, u, x) && u == 127 && x == 25);
    // Delta: 1000 ms on, 250 busy, 50 tx
    CHECK(t.update(5180, 2000, 750, 150, u, x) && u == 63 && x == 12);
    // No time elapsed: nothing produced, values untouched
    u = 7; x = 8;
    CHECK(!t.update(5180, 2000, 750, 150, u, x) && u == 7 && x == 8);
    // Channel change: back to cumulative ratio
    CHECK(t.update(5200, 400, 400, 0, u, x) && u == 255 && x == 0);
    // Counter reset
    CHECK(t.update(5200, 100, 10, 1, u, x) && u == 25 && x == 2);
    // Busy larger than on is clamped
    CHECK(t.update(5200, 200, 400, 0, u, x) && u == 255);

    if (failures) {
        return 1;
    }
    std::puts("unit tests passed");
    return 0;
}
EOF
g++ -std=c++14 -Wall -Wextra -Werror -I"$src" "$work/unit.cpp" -o "$work/unit"
"$work/unit"
echo "OK: nl80211 client discovery tests passed"
