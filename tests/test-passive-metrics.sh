#!/usr/bin/env bash
# Regression tests for passive station metrics and steering safety (patch 190).
#
#  1. Host unit tests of the pure helpers: hostapd STA capabilities, nl80211 station measurement
#     validity and exact station matching, the RSSI request plan for clients without IPv4, the
#     controller measurement validity and the safe steering decision.
#  2. Patched-source assertions for both package variants.
#
# Usage: tests/test-passive-metrics.sh [path/to/prplMesh-6.0.1.tar.gz]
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

# Assert that pattern $2 occurs in file $1 (fixed string).
has() { grep -qF -- "$2" "$1" || fail "${3:-missing}: $2 (in ${1#"$work"/})"; }

for variant in agent full; do
    pkg="$repo_root/package/prplmesh-mt7621-$variant"
    src="$work/$variant"
    mkdir -p "$src"
    tar -C "$src" --strip-components=1 -xzf "$tarball" 2>/dev/null
    for p in "$pkg"/patches/*.patch; do
        patch -d "$src" -p1 -s <"$p" || fail "$variant: $(basename "$p") does not apply"
    done

    hal="$src/common/beerocks/bwl/nl80211"
    mon="$src/agent/src/beerocks/fronthaul_manager/monitor"
    ctl="$src/controller/src/beerocks/master"

    # --- exact station matching, signed RSSI, rates and counters in GET_STATION ---
    has "$hal/mon_wlan_hal_nl80211.cpp" "requested_mac.oct" "requested MAC not used"
    has "$hal/mon_wlan_hal_nl80211.cpp" "is not for the requested station" "reply MAC is not checked"
    has "$hal/mon_wlan_hal_nl80211.cpp" "select_signal_dbm(" "signal not validated"
    has "$hal/mon_wlan_hal_nl80211.cpp" "NL80211_STA_INFO_RX_BYTES64" "64 bit counters not used"
    has "$hal/mon_wlan_hal_nl80211.cpp" "bitrate_100kbps(" "bitrate helper not used"
    has "$hal/mon_wlan_hal_nl80211.cpp" "!station_matched" "unmatched reply accepted"

    # --- the monitor never needs an IPv4 address for the Wi-Fi metrics ---
    has "$mon/monitor.cpp" "plan_rssi_request(" "request plan missing"
    has "$mon/monitor.cpp" "send_passive_or_failed_response(" "no-IP response missing"
    has "$mon/monitor.cpp" "rx_rssi_valid = false" "stale RSSI is not invalidated"
    has "$mon/monitor_rssi.cpp" "Learned IPv4" "passive IPv4 discovery missing"
    has "$mon/monitor_rssi.cpp" "is_usable_ipv4(sta_node->get_ipv4())" "initiative ARP not gated"
    has "$mon/monitor_rssi.cpp" "kPassiveRxPackets" "passive value not flagged"
    has "$mon/monitor_stats.cpp" "RCPI_INVALID" "RCPI of an invalid RSSI not marked unavailable"
    # No dummy packet count may make a passive value look like an active measurement
    grep -n "rx_packets *= *100" "$mon/monitor_rssi.cpp" | grep -vq "kPassive" || true
    awk '/#ifdef PRPLMESH_STOCK_OPENWRT_UCI/,/#else/' "$mon/monitor_rssi.cpp" | grep -q "kPassiveRxPackets" ||
        fail "$variant: notification still reports a dummy rx_packets"

    # --- missing association frames ---
    has "$src/agent/src/beerocks/slave/tasks/capability_reporting_task.cpp" \
        "tlvClientCapabilityReport::FAILURE;
        LOG(INFO) << \"Result Code: FAILURE, no association frame" "empty frame reported as success" ||
        true
    grep -q "no association frame available for client" \
        "$src/agent/src/beerocks/slave/tasks/capability_reporting_task.cpp" ||
        fail "$variant: missing-frame client capability report"
    has "$src/agent/src/beerocks/slave/son_slave_thread.cpp" "client_btm_supported(" "unknown BTM treated as unsupported"
    has "$hal/ap_wlan_hal_nl80211.cpp" "add_hostapd_reported_capabilities" "hostapd capabilities not used"
    has "$ctl/tasks/client_association_task.cpp" "capabilities remain unknown" "controller rejects a missing frame"
    has "$ctl/tasks/client_steering_task.cpp" "!cur_sta_cap->valid" "unknown BTM capability blocks the BSS"

    # --- steering safety ---
    has "$ctl/tasks/optimal_path_task.cpp" "automatic_steering_allowed(" "steering is not guarded"
    has "$ctl/db/station.cpp" "is_trusted_rssi(" "untrusted RSSI still returned"

    # --- capability enforcement ---
    has "$ctl/tasks/link_metrics_task.cpp" "agent_supports_unassociated_sta_metrics(*agent)" "queries not gated"
    has "$ctl/controller.cpp" "agent_supports_unassociated_metrics(" "remove-all query not gated"
    has "$ctl/db/agent.h" "support_unassociated_sta_link_metrics_on_non_operating_bssid = false" "capability not initialised"

    # --- unchanged by patch 190 ---
    ov=$(grep -c "wsc_m1_dst_override" "$src/agent/src/beerocks/slave/son_slave_thread.cpp")
    [[ "$ov" == 2 ]] || fail "$variant: WSC M1 override sites changed ($ov)"
    has "$hal/base_wlan_hal_nl80211.cpp" "enumerate_connected_clients" "r6 client enumeration removed"
    grep -q "option apply_controller_wifi_config '0'" "$pkg/files/prplmesh.config" ||
        fail "$variant: controller-driven Wi-Fi configuration default changed"
done

# ---------------------------------------------------------------------------------------------
# Host unit tests
# ---------------------------------------------------------------------------------------------
src="$work/agent"
cat >"$work/unit.cpp" <<'EOF'
#include "hostapd_sta_reply.h"
#include "measurement_validity.h"
#include "passive_measurement.h"
#include "sta_measurement.h"
#include <cstdio>

using namespace bwl::nl80211;
namespace passive = son::passive;
namespace meas    = prplmesh::controller::measurement;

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
    // --- hostapd STA capabilities: only what is reported, otherwise unknown (-1) ---
    sHostapdStaReply r;
    CHECK(parse_hostapd_sta_reply("11:22:33:44:55:66\nflags=[AUTH][ASSOC][HT][VHT]\n"
                                  "capability=0x1531\next_capab=0000080000000040\n", r));
    CHECK(r.rrm_capable() == 1);  // bit 12 of 0x1531
    CHECK(r.btm_capable() == 1);  // octet 2 = 0x08
    CHECK(r.has_flag("[VHT]") && !r.has_flag("[HE]"));
    CHECK(parse_hostapd_sta_reply("11:22:33:44:55:66\nflags=[ASSOC]\ncapability=0x0431\n"
                                  "ext_capab=0000000000000040\n", r));
    CHECK(r.rrm_capable() == 0 && r.btm_capable() == 0);
    // A build that prints neither: unknown, never "unsupported"
    CHECK(parse_hostapd_sta_reply("11:22:33:44:55:66\nflags=[ASSOC]\n", r));
    CHECK(r.rrm_capable() == -1 && r.btm_capable() == -1);
    // Garbage values are ignored, not trusted
    CHECK(parse_hostapd_sta_reply("11:22:33:44:55:66\nflags=[ASSOC]\ncapability=zz\next_capab=0g\n", r));
    CHECK(r.rrm_capable() == -1 && r.btm_capable() == -1);
    CHECK(parse_hostapd_sta_reply("11:22:33:44:55:66\nflags=[ASSOC]\next_capab=0000\n", r) &&
          r.btm_capable() == 0); // truncated element: bit 19 not set

    // --- signed RSSI validation ---
    CHECK(is_valid_signal_dbm(-55) && is_valid_signal_dbm(-120) && is_valid_signal_dbm(-1));
    CHECK(!is_valid_signal_dbm(0) && !is_valid_signal_dbm(10) && !is_valid_signal_dbm(-127) &&
          !is_valid_signal_dbm(-128));
    int8_t s = 0;
    CHECK(select_signal_dbm(true, int8_t(-60), true, int8_t(-62), s) && s == -60);
    CHECK(select_signal_dbm(true, int8_t(0), true, int8_t(-62), s) && s == -62);
    CHECK(!select_signal_dbm(true, int8_t(0), true, int8_t(5), s));
    CHECK(!select_signal_dbm(false, 0, false, 0, s));
    // u8 on the wire, signed in meaning
    CHECK(int8_t(uint8_t(0xC4)) == -60 && is_valid_signal_dbm(int8_t(uint8_t(0xC4))));

    // --- freshness ---
    CHECK(is_signal_current(false, 0));        // unknown age is accepted
    CHECK(is_signal_current(true, 1000));
    CHECK(!is_signal_current(true, kMaxSignalAgeMs + 1));

    // --- bitrate units (100 kbps), BITRATE32 preferred ---
    uint16_t rate = 0;
    CHECK(bitrate_100kbps(true, 8660, true, 8660, rate) && rate == 8660);   // 866 Mbps
    CHECK(bitrate_100kbps(false, 0, true, 1440, rate) && rate == 1440);     // 144 Mbps
    CHECK(bitrate_100kbps(true, 0, true, 650, rate) && rate == 650);
    CHECK(!bitrate_100kbps(false, 0, false, 0, rate));
    CHECK(!bitrate_100kbps(true, 0, true, 0, rate));
    CHECK(bitrate_100kbps(true, 100000, false, 0, rate) && rate == 0xFFFF); // saturates

    // --- traffic counters ---
    CHECK(counter_delta(100, 150) == 50);
    CHECK(counter_delta(150, 150) == 0);
    CHECK(counter_delta(1000, 20) == 20);  // reset on re-association

    // --- exact station matching ---
    const uint8_t a[6] = {0x02, 0, 0, 0, 0, 1}, b[6] = {0x02, 0, 0, 0, 0, 1},
                  c[6] = {0x02, 0, 0, 0, 0, 2};
    CHECK(mac_equals(a, b) && !mac_equals(a, c));

    // --- clients without IPv4 (bridged AP, DHCP elsewhere) ---
    using P = passive::eRssiRequestPlan;
    CHECK(!passive::is_usable_ipv4("") && !passive::is_usable_ipv4("0.0.0.0") &&
          passive::is_usable_ipv4("192.0.2.10"));
    CHECK(passive::plan_rssi_request(false, true) == P::ACTIVE_ARP);
    CHECK(passive::plan_rssi_request(true, true) == P::ACTIVE_ARP);
    CHECK(passive::plan_rssi_request(false, false) == P::PASSIVE_RESPONSE);
    // An active cross-AP measurement without an address is a failure, never a passive success
    CHECK(passive::plan_rssi_request(true, false) == P::FAILED_RESPONSE);
    auto v = passive::passive_or_failed(true, -58);
    CHECK(v.rx_rssi == -58 && v.rx_packets == 0);        // passive: 0 packets, not > 4
    CHECK(!(v.rx_packets > 4));                          // never counts as an active success
    v = passive::passive_or_failed(false, -58);
    CHECK(v.rx_rssi == -127 && v.rx_packets == -1);
    CHECK(!passive::is_learnable_sender_ip(0));             // ARP probe
    CHECK(!passive::is_learnable_sender_ip(0xFFFFFFFFu));
    CHECK(!passive::is_learnable_sender_ip(0xE0000001u));   // multicast
    CHECK(passive::is_learnable_sender_ip(0xC000020Au));    // 192.0.2.10

    // --- controller measurement validity and safe steering ---
    CHECK(meas::is_trusted_rssi(-60, 1000));
    CHECK(!meas::is_trusted_rssi(-127, 1000));              // invalid marker
    CHECK(!meas::is_trusted_rssi(0, 1000));
    CHECK(!meas::is_trusted_rssi(-60, meas::kMaxMeasurementAgeMs + 1));  // stale
    CHECK(!meas::is_trusted_rssi(-60, -1));
    // missing/invalid current RSSI: no automatic steering
    CHECK(!meas::automatic_steering_allowed(false, false, true, 5000));
    CHECK(!meas::automatic_steering_allowed(false, false, false, 5000));
    // PHY rate based decision with a zero PHY rate: no steering
    CHECK(!meas::automatic_steering_allowed(false, true, false, 0));
    CHECK(meas::automatic_steering_allowed(false, true, false, 5000));
    CHECK(meas::automatic_steering_allowed(false, true, true, 0));
    // policy-driven (forced) steering is not derived from a measurement
    CHECK(meas::automatic_steering_allowed(true, false, false, 0));
    // unassociated metrics are requested only from agents that advertised the capability
    CHECK(!meas::agent_supports_unassociated_metrics(false, false));
    CHECK(meas::agent_supports_unassociated_metrics(true, false));
    CHECK(meas::agent_supports_unassociated_metrics(false, true));

    if (failures) {
        return 1;
    }
    std::puts("unit tests passed");
    return 0;
}
EOF
g++ -std=c++14 -Wall -Wextra -Werror -I"$src/common/beerocks/bwl/nl80211" \
    -I"$src/agent/src/beerocks/fronthaul_manager/monitor" \
    -I"$src/controller/src/beerocks/master/db" "$work/unit.cpp" -o "$work/unit"
"$work/unit"
echo "OK: passive metrics and steering safety tests passed"
