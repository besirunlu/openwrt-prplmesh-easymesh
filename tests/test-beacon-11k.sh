#!/usr/bin/env bash
# Regression tests for 802.11k beacon measurements and central roaming (patch 210).
#
#  1. Host tests that compile the real parsing/matching headers from the patched source tree and
#     replay hostapd event lines: REQ_BEACON replies, BEACON-REQ-TX-STATUS, BEACON-RESP-RX.
#  2. Patched-source assertions for both package variants (the places that wire the helpers in).
#
# The event lines are reconstructed from the values reported on hardware (dialog tokens 10-12,
# token 0 from the second AP, RCPI 207 and 198) in the format hostapd documents; they are not
# captures. Add raw captures to the vectors below when available.
#
# Usage: tests/test-beacon-11k.sh [path/to/prplMesh-6.0.1.tar.gz]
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
    slave="$src/agent/src/beerocks/slave"

    # request: real dialog token from hostapd, refused request is a failure, 20 MHz op class
    has "$hal/mon_wlan_hal_nl80211.cpp" "parse_req_beacon_reply(" "dialog token not read from hostapd"
    has "$hal/mon_wlan_hal_nl80211.cpp" "beacon_request_op_class(" "operating class not normalised"
    if grep -q "dialog_token = 0; //tmp_int" "$hal/mon_wlan_hal_nl80211.cpp"; then
        fail "$variant: dialog token is still hard-coded to 0"
    fi
    has "$hal/mon_wlan_hal_nl80211.cpp" "parse_report(" "report not parsed with the checked parser"
    # monitor: response is no longer dropped, matching is strict, failures are reported
    has "$mon/monitor.cpp" "m_beacon_pending.match(" "responses are not matched"
    has "$mon/monitor.cpp" "m_beacon_pending.add(pending)" "request not tracked"
    has "$mon/monitor.cpp" "was refused, not pending" "refused request still pending"
    has "$mon/monitor.cpp" "send_beacon_local_failure(" "no failure answer"
    has "$mon/monitor.cpp" "on_tx_status(" "ack status not applied"
    # no 1905.1 report with invented content for a request that was not performed
    has "$slave/son_slave_thread.cpp" "rep_mode & 0x80" "1905.1 response for a failed request"
    # controller: explicit failures are not repeated, cross measurement only where supported
    has "$ctl/tasks/optimal_path_task.cpp" "beacon_failed_aps.insert(" "failed AP is requested again"
    has "$ctl/tasks/optimal_path_task.cpp" "agent_can_measure_unassociated(" "cross request to agents that cannot measure"
    has "$ctl/tasks/association_handling_task.cpp" "kBeaconRepModeRequestRefused" "refused probe"
    has "$src/common/beerocks/bwl/shared/nl80211_client_impl.cpp" "noise_log_throttle" "survey noise log not limited"
    echo "OK: $variant patched-source assertions"
done

src="$work/agent"
cat >"$work/unit.cpp" <<'CPP'
#include "beacon_pending.h"
#include "beacon_report.h"
#include "measurement_validity.h"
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

using namespace bwl::beacon11k;
namespace bp = beerocks::beacon11k_pending;
using clk    = std::chrono::steady_clock;

// "BEACON-RESP-RX <sta> <token> <mode> <report>": op class 115, channel given, start time
// 0x0807060504030201 (little endian), duration 100 TU, frame info 0, RCPI, RSNI 0, BSSID,
// antenna 0, parent TSF 0x12345678 (little endian).
static std::string report_hex(const char *channel_hex, const char *rcpi_hex, const char *bssid_hex)
{
    return std::string("73") + channel_hex + "0102030405060708" + "6400" + "00" + rcpi_hex + "00" +
           bssid_hex + "00" + "78563412";
}

static bp::sPending pending(const char *sta, const char *bssid, int token, uint8_t channel,
                            int id, clk::time_point t)
{
    bp::sPending p;
    p.sta_mac    = sta;
    p.bssid      = bssid;
    p.token      = token;
    p.channel    = channel;
    p.request_id = id;
    p.time       = t;
    return p;
}

int main()
{
    // ---- REQ_BEACON reply ----
    int token = 0;
    CHECK(parse_req_beacon_reply("12\n", token) && token == 12);
    CHECK(parse_req_beacon_reply("  7 ", token) && token == 7);
    CHECK(!parse_req_beacon_reply("FAIL\n", token));
    CHECK(!parse_req_beacon_reply("", token));
    CHECK(!parse_req_beacon_reply("0", token));
    CHECK(!parse_req_beacon_reply("300", token));
    CHECK(!parse_req_beacon_reply("12 extra", token));

    // ---- report parsing (hardware values: RCPI 207 and 198) ----
    sReport r;
    CHECK(parse_report(report_hex("24", "cf", "020000000001"), r));
    CHECK(r.op_class == 115 && r.channel == 36);
    CHECK(r.start_time == 0x0807060504030201ULL);
    CHECK(r.duration == 100);
    CHECK(r.rcpi == 207 && r.rcpi_valid());
    CHECK(r.bssid[0] == 0x02 && r.bssid[5] == 0x01);
    CHECK(r.parent_tsf == 0x12345678u);
    CHECK(parse_report(report_hex("64", "c6", "020000000002"), r) && r.rcpi == 198 &&
          r.channel == 100);
    CHECK(parse_report(report_hex("24", "ff", "020000000001"), r) && !r.rcpi_valid());
    // subelements after the fixed part are ignored
    CHECK(parse_report(report_hex("24", "cf", "020000000001") + "0201ff", r) && r.rcpi == 207);
    // malformed
    CHECK(!parse_report("7324", r));
    CHECK(!parse_report(report_hex("24", "cf", "020000000001").substr(1), r));
    CHECK(!parse_report("zz" + report_hex("24", "cf", "020000000001").substr(2), r));
    CHECK(!parse_report("", r));
    uint8_t v = 0;
    CHECK(parse_u8("0a", true, v) && v == 10); // report mode is hexadecimal
    CHECK(parse_u8("12", false, v) && v == 12);
    CHECK(!parse_u8("1g", true, v) && !parse_u8("256", false, v) && !parse_u8("", false, v));

    // ---- operating class: primary channel, not the 80 MHz class ----
    CHECK(beacon_request_op_class(36, 128) == 115);
    CHECK(beacon_request_op_class(149, 128) == 124);
    CHECK(beacon_request_op_class(165, 128) == 125);
    CHECK(beacon_request_op_class(52, 128) == 118);
    CHECK(beacon_request_op_class(100, 128) == 121);
    CHECK(beacon_request_op_class(6, 81) == 81);
    CHECK(beacon_request_op_class(200, 99) == 99); // unknown channel: left alone

    // ---- pairing, AP2 case: tokens 10, 11, 12 sent, every report carries token 0 ----
    const auto t0 = clk::now();
    const char *sta = "02:00:00:00:00:aa";
    {
        bp::Table t;
        t.add(pending(sta, "02:00:00:00:00:b1", 10, 36, 1, t0));
        t.add(pending(sta, "02:00:00:00:00:b2", 11, 100, 2, t0));
        t.add(pending(sta, "02:00:00:00:00:b3", 12, 6, 3, t0));
        bp::sPending out;
        bp::sResponse resp;
        resp.sta_mac = sta;
        resp.token   = 0;
        resp.bssid   = "02:00:00:00:00:b2";
        resp.channel = 100;
        CHECK(t.match(resp, t0, out) == bp::eMatch::MATCHED && out.request_id == 2);
        // the same report again: that request is done, it must not match another one
        CHECK(t.match(resp, t0, out) != bp::eMatch::MATCHED);
        // token 0 with a BSSID nobody asked for
        resp.bssid = "02:00:00:00:00:99";
        CHECK(t.match(resp, t0, out) == bp::eMatch::BSSID_MISMATCH);
        // right BSSID, wrong channel
        resp.bssid   = "02:00:00:00:00:b1";
        resp.channel = 40;
        CHECK(t.match(resp, t0, out) == bp::eMatch::CHANNEL_MISMATCH);
        resp.channel = 36;
        CHECK(t.match(resp, t0, out) == bp::eMatch::MATCHED && out.request_id == 1);
        CHECK(t.size() == 1);
    }
    // token 0 and two requests for the same BSSID and channel: ambiguous
    {
        bp::Table t;
        t.add(pending(sta, "02:00:00:00:00:b1", 10, 36, 1, t0));
        t.add(pending(sta, "02:00:00:00:00:b1", 11, 36, 2, t0));
        bp::sPending out;
        bp::sResponse resp{sta, "02:00:00:00:00:b1", 0, 36};
        CHECK(t.match(resp, t0, out) == bp::eMatch::TOKEN_ZERO_NOT_UNIQUE);
        CHECK(t.size() == 2);
    }
    // token 0 is never a wildcard: a request for any BSSID cannot be answered with token 0
    {
        bp::Table t;
        t.add(pending(sta, bp::wildcard_bssid().c_str(), 10, 36, 1, t0));
        bp::sPending out;
        bp::sResponse resp{sta, "02:00:00:00:00:b1", 0, 36};
        CHECK(t.match(resp, t0, out) == bp::eMatch::TOKEN_ZERO_NOT_ALLOWED);
        // ... but its own token works, and any reported BSSID is fine
        resp.token = 10;
        CHECK(t.match(resp, t0, out) == bp::eMatch::MATCHED);
    }

    // ---- pairing, AP1 case: token 12 requested, token 12 reported, RCPI 207 ----
    {
        bp::Table t;
        t.add(pending(sta, "02:00:00:00:00:b1", 12, 36, 7, t0));
        bp::sPending out;
        bp::sResponse resp{sta, "02:00:00:00:00:b1", 12, 36};
        CHECK(t.match(resp, t0, out) == bp::eMatch::MATCHED && out.request_id == 7);
        CHECK(t.match(resp, t0, out) == bp::eMatch::NO_PENDING_REQUEST); // duplicate
    }
    // unrelated and late reports
    {
        bp::Table t(std::chrono::milliseconds(5000));
        t.add(pending(sta, "02:00:00:00:00:b1", 12, 36, 7, t0));
        bp::sPending out;
        bp::sResponse resp{sta, "02:00:00:00:00:b1", 11, 36}; // another request's token
        CHECK(t.match(resp, t0, out) == bp::eMatch::UNKNOWN_TOKEN);
        bp::sResponse other{"02:00:00:00:00:bb", "02:00:00:00:00:b1", 12, 36}; // other station
        CHECK(t.match(other, t0, out) == bp::eMatch::NO_PENDING_REQUEST);
        bp::sResponse late{sta, "02:00:00:00:00:b1", 12, 36};
        CHECK(t.match(late, t0 + std::chrono::seconds(6), out) == bp::eMatch::NO_PENDING_REQUEST);
        CHECK(t.expire(t0 + std::chrono::seconds(6)).size() == 1 && t.size() == 0);
    }
    // wrong BSSID with the right token keeps the request pending
    {
        bp::Table t;
        t.add(pending(sta, "02:00:00:00:00:b1", 12, 36, 7, t0));
        bp::sPending out;
        bp::sResponse resp{sta, "02:00:00:00:00:b9", 12, 36};
        CHECK(t.match(resp, t0, out) == bp::eMatch::BSSID_MISMATCH && t.size() == 1);
    }
    // answers without a report (refused/incapable): token, or the only outstanding request
    {
        bp::Table t;
        t.add(pending(sta, "02:00:00:00:00:b1", 12, 36, 7, t0));
        bp::sPending out;
        bp::sResponse resp{sta, "", 0, 0, false};
        CHECK(t.match(resp, t0, out) == bp::eMatch::MATCHED && out.request_id == 7);
        t.add(pending(sta, "02:00:00:00:00:b1", 12, 36, 8, t0));
        t.add(pending(sta, "02:00:00:00:00:b2", 13, 36, 9, t0));
        CHECK(t.match(resp, t0, out) == bp::eMatch::TOKEN_ZERO_NOT_UNIQUE);
        resp.token = 13;
        CHECK(t.match(resp, t0, out) == bp::eMatch::MATCHED && out.request_id == 9);
    }
    // ---- transmission status ----
    {
        bp::Table t;
        t.add(pending(sta, "02:00:00:00:00:b1", 12, 36, 7, t0));
        bp::sPending removed;
        CHECK(t.on_tx_status(sta, 12, true, removed) && t.size() == 1); // acked: keep waiting
        CHECK(!t.on_tx_status(sta, 99, false, removed) && t.size() == 1); // unknown token
        CHECK(t.on_tx_status(sta, 12, false, removed) && removed.request_id == 7 && t.size() == 0);
        CHECK(!t.on_tx_status(sta, 12, false, removed)); // nothing pending any more
    }

    // ---- controller: answers without a measurement are not usable and not repeated ----
    namespace meas = prplmesh::controller::measurement;
    CHECK(meas::beacon_answer_without_measurement(meas::kBeaconRepModeRequestRefused));
    CHECK(meas::beacon_answer_without_measurement(meas::kBeaconRepModeNotAcknowledged));
    CHECK(meas::beacon_answer_without_measurement(0x04));
    CHECK(!meas::beacon_answer_without_measurement(0));

    if (failures) {
        return 1;
    }
    std::puts("unit tests passed");
    return 0;
}
CPP
g++ -std=c++14 -Wall -Wextra -Werror \
    -I"$src/common/beerocks/bwl/nl80211" -I"$src/agent/src/beerocks/fronthaul_manager/monitor" \
    -I"$src/controller/src/beerocks/master/db" "$work/unit.cpp" -o "$work/unit"
"$work/unit"
echo "OK: beacon 11k tests passed"
