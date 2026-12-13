#!/usr/bin/env bash
# Regression tests for measurement separation and validity (patch 200).
#
#  1. Patched-source assertions for both package variants (failed reports never overwrite valid
#     data, active/passive separation, steering needs trusted data on both APs, log throttling,
#     unconfirmed 802.11k capability).
#  2. Host unit tests of the pure helpers, including the hardware-observed sequence
#     (valid -54 dBm / 907.4 Mbps followed by a failed active measurement).
#
# Usage: tests/test-measurement-separation.sh [path/to/prplMesh-6.0.1.tar.gz]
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

has() { grep -qF -- "$2" "$1" || fail "${3:-missing}: $2 (in ${1#"$work"/})"; }
hasnt() { ! grep -qF -- "$2" "$1" || fail "${3:-unexpected}: $2 (in ${1#"$work"/})"; }

for variant in agent full; do
    pkg="$repo_root/package/prplmesh-mt7621-$variant"
    src="$work/$variant"
    mkdir -p "$src"
    tar -C "$src" --strip-components=1 -xzf "$tarball" 2>/dev/null
    for p in "$pkg"/patches/*.patch; do
        patch -d "$src" -p1 -s <"$p" || fail "$variant: $(basename "$p") does not apply"
    done
    ctl="$src/controller/src/beerocks/master"
    mon="$src/agent/src/beerocks/fronthaul_manager/monitor"
    hal="$src/common/beerocks/bwl/nl80211"

    # --- failed reports must not overwrite stored values (root cause of the zero PHY rate) ---
    hasnt "$ctl/controller.cpp" "client->cross_rx_phy_rate_100kb =" "PHY rate assigned unconditionally"
    hasnt "$ctl/controller.cpp" "client->cross_tx_phy_rate_100kb =" "PHY rate assigned unconditionally"
    has "$ctl/controller.cpp" "update_cross_phy_rates(" "PHY rates not validated"
    has "$ctl/db/station.cpp" "classify_rssi_report(" "reports not classified"
    has "$ctl/db/station.cpp" "stored measurements kept" "failed report overwrites"
    has "$ctl/db/station.cpp" "m_passive_rx_rssi" "passive RSSI not stored separately"
    has "$ctl/db/station.cpp" "select_rssi_source(" "active/passive selection missing"
    # associated STA link metrics (RCPI) feed the passive value
    has "$ctl/controller.cpp" "rssi_dbm_from_rcpi(" "link metrics RCPI not used as passive RSSI"
    has "$ctl/controller.cpp" "set_passive_rx_rssi(" "passive RSSI not stored"

    # --- steering needs trusted measurements on current AND target AP ---
    has "$ctl/tasks/optimal_path_task.cpp" "target_trusted" "target AP not checked"
    has "$ctl/tasks/optimal_path_task.cpp" "get_cross_rx_phy_rate_age_ms()" "RX PHY age not checked"
    has "$ctl/db/station.cpp" "cross_tx_phy_rate_time" "TX PHY rate has no own timestamp"
    hasnt "$ctl/db/station.cpp" "cross_phy_rate_time " "shared PHY timestamp"
    # no unconditional sibling fallback: only the backhaul-manager radio remap is accepted
    has "$ctl/tasks/optimal_path_task.cpp" "measurement_key(database, target_radio, sta_mac)" "target key"
    hasnt "$ctl/tasks/optimal_path_task.cpp" "sibling.empty() && station->get_cross_rx_rssi" "unconditional sibling fallback"
    has "$ctl/db/measurement_validity.h" "target_rssi_trusted" "no target condition"

    # --- no needless repeats after an explicit failure ---
    has "$ctl/tasks/optimal_path_task.cpp" "explicit_measurement_failure(" "repeat guard missing"
    has "$ctl/tasks/optimal_path_task.cpp" "not repeating" "failed AP is re-measured"

    # --- unanswered 802.11k probe is not recorded as incapability ---
    has "$ctl/tasks/association_handling_task.cpp" "beacon_measurement_probe_unanswered = true" "probe state"

    # --- agent: a failed active probe is answered instead of timing out; logs are throttled ---
    has "$mon/monitor_rssi.cpp" "send_passive_or_failed_response(sta_mac, sta_node, true)" "ARP failure unanswered"
    has "$mon/monitor_rssi.cpp" "arp_log_throttle()" "ARP logs not throttled"
    has "$hal/mon_wlan_hal_nl80211.cpp" "poll_log_throttle()" "HAL logs not throttled"
    test -f "$src/common/beerocks/bwl/include/bwl/log_throttle.h" || fail "log_throttle.h missing"
    echo "OK: $variant patched-source assertions"
done

src="$work/agent"
cat >"$work/unit.cpp" <<'CPP'
#include "measurement_validity.h"
#include <bwl/log_throttle.h>
#include <chrono>
#include <cstdio>

static int failures = 0;
#define CHECK(c)                                                                                   \
    do {                                                                                           \
        if (!(c)) {                                                                                \
            std::fprintf(stderr, "CHECK failed line %d: %s\n", __LINE__, #c);                      \
            ++failures;                                                                            \
        }                                                                                          \
    } while (0)

namespace meas = prplmesh::controller::measurement;
using kind     = meas::eRssiReportKind;

int main()
{
    // classification
    CHECK(meas::classify_rssi_report(-54, 12) == kind::ACTIVE);
    CHECK(meas::classify_rssi_report(-54, 0) == kind::PASSIVE);
    CHECK(meas::classify_rssi_report(-127, -1) == kind::FAILED);
    CHECK(meas::classify_rssi_report(-54, -1) == kind::FAILED);
    CHECK(meas::classify_rssi_report(-127, 0) == kind::FAILED);
    CHECK(meas::classify_rssi_report(0, 8) == kind::FAILED);

    // hardware-observed sequence: valid report (-54 dBm, 907.4 Mbps), then a failed one
    uint16_t phy = 0;
    auto apply   = [&](int rssi, int packets, uint16_t rate) {
        if (meas::may_update_phy_rate(meas::classify_rssi_report(rssi, packets), rate)) {
            phy = rate;
        }
    };
    apply(-54, 0, 9074);
    CHECK(phy == 9074);
    apply(-127, -1, 0); // failed active measurement
    CHECK(phy == 9074);
    apply(-127, -1, 5000); // failed report must not set a rate, even a non-zero one
    CHECK(phy == 9074);
    apply(-54, 0, 0); // valid RSSI but no rate reported
    CHECK(phy == 9074);
    apply(-60, 10, 6000); // a later valid report updates it
    CHECK(phy == 6000);

    // active/passive source selection: newer trusted wins, tie goes to active
    CHECK(meas::select_rssi_source(true, 1000, true, 5000) == 1);
    CHECK(meas::select_rssi_source(true, 5000, true, 1000) == 2);
    CHECK(meas::select_rssi_source(true, 1000, true, 1000) == 1);
    CHECK(meas::select_rssi_source(false, 0, true, 1000) == 2);
    CHECK(meas::select_rssi_source(true, 1000, false, 0) == 1);
    CHECK(meas::select_rssi_source(false, 0, false, 0) == 0);

    // RCPI conversion
    CHECK(meas::rssi_dbm_from_rcpi(110) == -55);
    CHECK(meas::rssi_dbm_from_rcpi(0) == -110);
    CHECK(meas::rssi_dbm_from_rcpi(255) == -127);
    CHECK(!meas::is_valid_rssi_dbm(meas::rssi_dbm_from_rcpi(255)));

    // steering: trusted data needed on both APs unless policy-forced
    CHECK(!meas::automatic_steering_allowed(false, true, false, true, 9074));
    CHECK(!meas::automatic_steering_allowed(false, false, true, true, 9074));
    CHECK(meas::automatic_steering_allowed(false, true, true, true, 0));
    CHECK(!meas::automatic_steering_allowed(false, true, true, false, 0));
    CHECK(meas::automatic_steering_allowed(false, true, true, false, 9074));
    CHECK(meas::automatic_steering_allowed(true, false, false, true, 0));

    // log throttle: one message per interval, suppressed ones are counted
    bwl::LogThrottle t(std::chrono::seconds(60));
    const auto t0 = std::chrono::steady_clock::now();
    uint32_t sup  = 99;
    CHECK(t.allow("a", t0, sup) && sup == 0);
    CHECK(!t.allow("a", t0 + std::chrono::seconds(1), sup));
    CHECK(!t.allow("a", t0 + std::chrono::seconds(30), sup));
    CHECK(t.allow("b", t0 + std::chrono::seconds(30), sup));
    CHECK(t.allow("a", t0 + std::chrono::seconds(61), sup) && sup == 2);
    CHECK(!t.allow("a", t0 + std::chrono::seconds(62), sup));

    if (failures) {
        return 1;
    }
    std::puts("unit tests passed");
    return 0;
}
CPP
g++ -std=c++14 -Wall -Wextra -Werror \
    -I"$src/controller/src/beerocks/master/db" -I"$src/common/beerocks/bwl/include" \
    "$work/unit.cpp" -o "$work/unit"
"$work/unit"
echo "OK: measurement separation and validity tests passed"
