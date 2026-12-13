#!/usr/bin/env bash
# Regression tests for 802.11k beacon measurements and central roaming (patches 210 and 220).
#
#  1. Host tests that compile the real parsing/matching headers from the patched source tree and
#     replay hostapd event lines: REQ_BEACON replies, BEACON-REQ-TX-STATUS, BEACON-RESP-RX.
#  2. Patched-source assertions for both package variants (the places that wire the helpers in).
#
# The AP1/AP2 vectors are raw hostapd event lines captured on the hardware (the requested BSSID and
# channel of each request are taken from the report, the requested primary channel of AP2 from the
# hardware report). The other vectors are synthetic and marked as such.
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
    has "$ctl/tasks/association_handling_task.cpp" "capability unconfirmed" "refused probe"
    if grep -q "refused by hostapd (not supported)" "$ctl/tasks/association_handling_task.cpp"; then
        fail "$variant: a generic hostapd FAIL is treated as a missing capability"
    fi
    has "$ctl/tasks/optimal_path_task.cpp" "get_trusted_beacon_rcpi(" "beacon measurement not used for the target"
    has "$ctl/tasks/optimal_path_task.cpp" "target_measurement_trusted(" "target decision"
    has "$ctl/db/station.cpp" "is_trusted_rcpi(" "beacon RCPI not validated"
    has "$hal/mon_wlan_hal_nl80211.cpp" "build_beacon_request_body(" "request body not built by the tested helper"
    if grep -q "htobe16(req" "$hal/mon_wlan_hal_nl80211.cpp"; then
        fail "$variant: request fields still depend on the host byte order"
    fi
    has "$mon/beacon_pending.h" "report_channel_matches(" "channel matching"
    has "$mon/monitor.cpp" "resp.op_class = hal_report->op_class" "operating class not used for matching"
    has "$mon/monitor.cpp" "pending.bss_width_mhz" "real BSS width not kept with the request"
    has "$mon/monitor.cpp" "superseded by token" "repeated request not replacing the older one"
    has "$ctl/tasks/optimal_path_task.cpp" "beacon_failed_aps.erase(radio_mac)" "AP can be measured and failed at once"
    has "$mon/beacon_pending.h" "close(*it, pending.time)" "replaced request not quarantined"
    has "$ctl/tasks/optimal_path_task.cpp" "already_counted" "duplicate answers are counted twice"
    has "$hal/ap_wlan_hal_nl80211.cpp" "derive_capabilities(" "hostapd client capabilities unused"
    has "$src/common/beerocks/bwl/shared/nl80211_client_impl.cpp" "noise_log_throttle" "survey noise log not limited"
    echo "OK: $variant patched-source assertions"
done

src="$work/agent"
cat >"$work/unit.cpp" <<'CPP'
#include "beacon_pending.h"
#include "beacon_report.h"
#include "hostapd_sta_reply.h"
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
    // a repeated request for the same BSSID and channel replaces the outstanding one, so token 0
    // can never be ambiguous between them; the replaced one counts as ended (quarantine)
    {
        bp::Table t;
        CHECK(t.add(pending(sta, "02:00:00:00:00:b1", 10, 36, 1, t0)).empty());
        const auto old = t.add(pending(sta, "02:00:00:00:00:b1", 11, 36, 2, t0));
        CHECK(old.size() == 1 && old[0].request_id == 1 && t.size() == 1);
        bp::sPending out;
        bp::sResponse resp{sta, "02:00:00:00:00:b1", 0, 36};
        // a token-0 report may be the late answer of the replaced request: not matched
        CHECK(t.match(resp, t0, out) == bp::eMatch::TOKEN_ZERO_RECENTLY_CLOSED && t.size() == 1);
        // the dialog token identifies the new request
        resp.token = 11;
        CHECK(t.match(resp, t0, out) == bp::eMatch::MATCHED && out.request_id == 2);
        // another BSSID of the same station is not replaced
        CHECK(t.add(pending(sta, "02:00:00:00:00:b2", 12, 36, 3, t0)).empty());
        CHECK(t.add(pending(sta, "02:00:00:00:00:b2", 13, 40, 4, t0)).empty() && t.size() == 2);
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
        bp::sResponse resp;
        resp.sta_mac    = sta;
        resp.has_report = false;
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

    // ---- real hardware captures ----
    // AP1: BEACON-REQ-TX-STATUS <sta> 12 ack=1 / BEACON-RESP-RX <sta> 12 00 <report>
    {
        const char *sta1 = "34:42:62:12:9d:4e";
        const std::string rep = "8064d0c8b91f7e214500330000cf0fd41ad11459460000000000";
        sReport hw;
        CHECK(parse_report(rep, hw));
        CHECK(hw.op_class == 128 && hw.channel == 100);
        CHECK(hw.duration == 51 && hw.rcpi == 207 && hw.rcpi_valid() && hw.rsni == 15);
        CHECK(hw.bssid[0] == 0xd4 && hw.bssid[3] == 0x14 && hw.bssid[5] == 0x46);
        CHECK(hw.ant_id == 0 && hw.parent_tsf == 0 && hw.start_time == 0x0045217e1fb9c8d0ULL);
        bp::Table t;
        t.add(pending(sta1, "d4:1a:d1:14:59:46", 12, 100, 1, t0));
        bp::sPending out, removed;
        CHECK(t.on_tx_status(sta1, 12, true, removed) && t.size() == 1);
        bp::sResponse resp;
        resp.sta_mac  = sta1;
        resp.bssid    = "d4:1a:d1:14:59:46";
        resp.token    = 12;
        resp.channel  = hw.channel;
        resp.op_class = hw.op_class;
        CHECK(t.match(resp, t0, out) == bp::eMatch::MATCHED && out.request_id == 1);
    }
    // AP2: token 12 requested, the report carries token 0, class 128, center channel 122 for the
    // primary channel 116
    {
        const char *sta2 = "02:11:5b:60:84:6f";
        const std::string rep = "807a692947d800000000330000c61fd41ad114594a0000000000";
        sReport hw;
        CHECK(parse_report(rep, hw));
        CHECK(hw.op_class == 128 && hw.channel == 122);
        CHECK(hw.duration == 51 && hw.rcpi == 198 && hw.rcpi_valid() && hw.rsni == 31);
        CHECK(hw.bssid[5] == 0x4a);
        bp::Table t;
        t.add(pending(sta2, "d4:1a:d1:14:59:4a", 12, 116, 2, t0));
        bp::sPending out, removed;
        CHECK(t.on_tx_status(sta2, 12, true, removed));
        bp::sResponse resp;
        resp.sta_mac  = sta2;
        resp.bssid    = "d4:1a:d1:14:59:4a";
        resp.token    = 0;
        resp.channel  = hw.channel;
        resp.op_class = hw.op_class;
        // other BSSID or a channel outside the block of the requested primary channel: no match
        bp::sResponse wrong_bssid = resp;
        wrong_bssid.bssid         = "d4:1a:d1:14:59:46";
        CHECK(t.match(wrong_bssid, t0, out) == bp::eMatch::BSSID_MISMATCH);
        bp::sResponse wrong_channel = resp;
        wrong_channel.channel       = 106;
        CHECK(t.match(wrong_channel, t0, out) == bp::eMatch::CHANNEL_MISMATCH);
        CHECK(t.match(resp, t0, out) == bp::eMatch::MATCHED && out.request_id == 2);
    }
    // channel matching by operating class width
    CHECK(bp::report_channel_matches(116, 128, 122) && bp::report_channel_matches(100, 128, 100));
    CHECK(bp::report_channel_matches(36, 128, 42) && bp::report_channel_matches(48, 128, 42));
    CHECK(bp::report_channel_matches(52, 128, 58) && bp::report_channel_matches(149, 128, 155));
    CHECK(bp::report_channel_matches(132, 128, 138) && bp::report_channel_matches(100, 128, 106));
    CHECK(!bp::report_channel_matches(100, 128, 122) && !bp::report_channel_matches(116, 128, 106));
    CHECK(bp::report_channel_matches(36, 129, 50) && bp::report_channel_matches(116, 129, 114));
    CHECK(bp::report_channel_matches(36, 116, 38) && bp::report_channel_matches(40, 116, 38));
    CHECK(!bp::report_channel_matches(44, 116, 38));
    CHECK(!bp::report_channel_matches(116, 121, 122)); // a 20 MHz class names the primary channel
    CHECK(bp::report_channel_matches(6, 83, 8) && bp::report_channel_matches(6, 84, 4));
    CHECK(bp::report_channel_matches(255, 128, 1)); // AP channel report request: any channel
    // ---- token 0: a late or repeated answer of an earlier request must not match a new one ----
    {
        const char *s0 = "02:11:5b:60:84:6f";
        const char *b0 = "d4:1a:d1:14:59:4a";
        bp::sResponse resp;
        resp.sta_mac  = s0;
        resp.bssid    = b0;
        resp.channel  = 122;
        resp.op_class = 128;
        bp::sPending out;

        // R1 answered; its answer arrives again while R2 (same BSS, same channel) is pending
        bp::Table t;
        t.add(pending(s0, b0, 11, 116, 1, t0));
        CHECK(t.match(resp, t0 + std::chrono::seconds(1), out) == bp::eMatch::MATCHED);
        t.add(pending(s0, b0, 12, 116, 2, t0 + std::chrono::seconds(2)));
        CHECK(t.match(resp, t0 + std::chrono::seconds(3), out) ==
              bp::eMatch::TOKEN_ZERO_RECENTLY_CLOSED);
        CHECK(t.size() == 1); // R2 is still waiting for its own answer
        // once the quarantine is over (longer request timeout), an answer belongs to R2
        bp::Table slow(std::chrono::milliseconds(30000), std::chrono::milliseconds(10000));
        slow.add(pending(s0, b0, 11, 116, 1, t0));
        CHECK(slow.match(resp, t0 + std::chrono::seconds(1), out) == bp::eMatch::MATCHED);
        slow.add(pending(s0, b0, 12, 116, 2, t0 + std::chrono::seconds(2)));
        CHECK(slow.match(resp, t0 + std::chrono::seconds(13), out) == bp::eMatch::MATCHED &&
              out.request_id == 2);
    }
    {
        const char *s0 = "02:11:5b:60:84:6f";
        const char *b0 = "d4:1a:d1:14:59:4a";
        bp::sResponse resp;
        resp.sta_mac  = s0;
        resp.bssid    = b0;
        resp.channel  = 122;
        resp.op_class = 128;
        bp::sPending out;

        // R1 expired without answer; its late answer arrives after R2 was sent
        bp::Table t(std::chrono::milliseconds(5000), std::chrono::milliseconds(10000));
        t.add(pending(s0, b0, 11, 116, 1, t0));
        CHECK(t.expire(t0 + std::chrono::seconds(6)).size() == 1);
        t.add(pending(s0, b0, 12, 116, 2, t0 + std::chrono::seconds(7)));
        CHECK(t.match(resp, t0 + std::chrono::seconds(8), out) ==
              bp::eMatch::TOKEN_ZERO_RECENTLY_CLOSED);
        // a request for a different BSS or channel is not affected by the closed one
        t.add(pending(s0, "d4:1a:d1:14:59:46", 13, 100, 3, t0 + std::chrono::seconds(8)));
        bp::sResponse other = resp;
        other.bssid         = "d4:1a:d1:14:59:46";
        other.channel       = 100;
        other.op_class      = 128;
        CHECK(t.match(other, t0 + std::chrono::seconds(9), out) == bp::eMatch::MATCHED &&
              out.request_id == 3);
        // R2 refused by the station's radio (no ack): it also quarantines later token-0 answers
        bp::sPending removed;
        CHECK(t.on_tx_status(s0, 12, false, removed, t0 + std::chrono::seconds(10)));
        t.add(pending(s0, b0, 14, 116, 4, t0 + std::chrono::seconds(10)));
        CHECK(t.match(resp, t0 + std::chrono::seconds(11), out) ==
              bp::eMatch::TOKEN_ZERO_RECENTLY_CLOSED);
    }
    // a non-zero token is not affected by the quarantine: it identifies its own request
    {
        const char *s0 = "34:42:62:12:9d:4e";
        const char *b0 = "d4:1a:d1:14:59:46";
        bp::Table t;
        t.add(pending(s0, b0, 11, 100, 1, t0));
        bp::sResponse resp;
        resp.sta_mac = s0;
        resp.bssid   = b0;
        resp.channel = 100;
        resp.token   = 11;
        bp::sPending out;
        CHECK(t.match(resp, t0, out) == bp::eMatch::MATCHED);
        t.add(pending(s0, b0, 12, 100, 2, t0 + std::chrono::seconds(1)));
        CHECK(t.match(resp, t0 + std::chrono::seconds(2), out) == bp::eMatch::UNKNOWN_TOKEN);
        resp.token = 12;
        CHECK(t.match(resp, t0 + std::chrono::seconds(2), out) == bp::eMatch::MATCHED);
    }

    // ---- r10 hardware capture of AP2: token 15 requested for primary channel 116 of an 80 MHz
    // BSS (radio operating class 128), the client answers token 0, class 121 (20 MHz class)
    // together with channel 122, the center channel of the 80 MHz block ----
    {
        const char *sta2 = "02:11:5b:60:84:6f";
        const char *bss2 = "d4:1a:d1:14:59:4a";
        const std::string rep = "797a304b22b101000000330000c61fd41ad114594a0000000000";
        sReport hw;
        CHECK(parse_report(rep, hw));
        CHECK(hw.op_class == 121 && hw.channel == 122);
        CHECK(hw.rcpi == 198 && hw.rcpi_valid() && hw.rsni == 31);
        CHECK(hw.bssid[0] == 0xd4 && hw.bssid[5] == 0x4a);
        bp::sResponse resp;
        resp.sta_mac  = sta2;
        resp.bssid    = bss2;
        resp.token    = 0;
        resp.channel  = hw.channel;
        resp.op_class = hw.op_class;
        bp::sPending out, removed;

        // the real width of the BSS is known (radio class 128 = 80 MHz): matches
        bp::Table t;
        bp::sPending p = pending(sta2, bss2, 15, 116, 5, t0);
        p.bss_width_mhz = bp::op_class_width_mhz(128);
        CHECK(p.bss_width_mhz == 80);
        t.add(p);
        CHECK(t.on_tx_status(sta2, 15, true, removed, t0));
        CHECK(t.match(resp, t0 + std::chrono::milliseconds(400), out) == bp::eMatch::MATCHED &&
              out.request_id == 5);
        // the same report again is a duplicate of a finished request
        CHECK(t.match(resp, t0 + std::chrono::milliseconds(500), out) ==
              bp::eMatch::NO_PENDING_REQUEST);

        // the general check is not relaxed: without the known BSS width a 20 MHz class does not
        // explain the center channel
        bp::Table unknown;
        unknown.add(pending(sta2, bss2, 15, 116, 5, t0));
        CHECK(unknown.match(resp, t0, out) == bp::eMatch::CHANNEL_MISMATCH);
        // a narrower BSS (40 MHz block centre is 118) or another block does not match either
        bp::Table narrow;
        bp::sPending p40 = pending(sta2, bss2, 15, 116, 5, t0);
        p40.bss_width_mhz = 40;
        narrow.add(p40);
        CHECK(narrow.match(resp, t0, out) == bp::eMatch::CHANNEL_MISMATCH);
        bp::Table wide;
        wide.add(p);
        bp::sResponse other_block = resp;
        other_block.channel       = 106; // center of the 80 MHz block of channel 100
        CHECK(wide.match(other_block, t0, out) == bp::eMatch::CHANNEL_MISMATCH);
        other_block.channel  = 118; // a 40 MHz class naming the 40 MHz block inside the 80 MHz BSS
        other_block.op_class = 116;
        CHECK(wide.match(other_block, t0, out) == bp::eMatch::MATCHED);
    }
    CHECK(bp::report_channel_matches(116, 121, 122, 80));
    CHECK(bp::report_channel_matches(116, 128, 122, 80));
    CHECK(bp::report_channel_matches(116, 121, 116, 80));
    CHECK(!bp::report_channel_matches(116, 121, 122, 0));
    CHECK(!bp::report_channel_matches(116, 121, 122, 40));
    CHECK(!bp::report_channel_matches(116, 128, 122, 40)); // never a block wider than the BSS
    CHECK(!bp::report_channel_matches(116, 121, 106, 80));
    CHECK(!bp::report_channel_matches(116, 121, 120, 80)); // not a center of any block of 116
    CHECK(bp::report_channel_matches(36, 115, 42, 80) && bp::report_channel_matches(149, 125, 155, 80));

    // ---- request lifecycle: the controller asks again after about 3.5 s ----
    {
        const char *s0 = "02:11:5b:60:84:6f";
        const char *b0 = "d4:1a:d1:14:59:4a";
        bp::sResponse resp;
        resp.sta_mac  = s0;
        resp.bssid    = b0;
        resp.channel  = 122;
        resp.op_class = 121;
        bp::sPending out;
        bp::sPending w = pending(s0, b0, 15, 116, 1, t0);
        w.bss_width_mhz = 80;

        // a request that is not answered ends before the controller's repetition
        bp::Table t;
        t.add(w);
        CHECK(t.expire(t0 + std::chrono::milliseconds(2900)).empty());
        CHECK(t.expire(t0 + std::chrono::milliseconds(3000)).size() == 1 && t.size() == 0);

        // the repetition replaces an outstanding older request: a token-0 answer might belong to
        // the replaced one, so it is not taken for the new request (a token would identify it)
        bp::Table r;
        r.add(w);
        bp::sPending w2 = pending(s0, b0, 16, 116, 2, t0 + std::chrono::milliseconds(2500));
        w2.bss_width_mhz = 80;
        CHECK(r.add(w2).size() == 1 && r.size() == 1);
        CHECK(r.match(resp, t0 + std::chrono::milliseconds(2800), out) ==
              bp::eMatch::TOKEN_ZERO_RECENTLY_CLOSED);
        resp.token = 16;
        CHECK(r.match(resp, t0 + std::chrono::milliseconds(2900), out) == bp::eMatch::MATCHED &&
              out.request_id == 2);
        resp.token = 0;
        CHECK(r.match(resp, t0 + std::chrono::milliseconds(3000), out) ==
              bp::eMatch::NO_PENDING_REQUEST);
        // after the quarantine the replaced request cannot be confused with a new one any more
        bp::Table slow(std::chrono::milliseconds(30000), std::chrono::milliseconds(10000));
        slow.add(w);
        slow.add(w2);
        CHECK(slow.match(resp, t0 + std::chrono::seconds(12), out) ==
              bp::eMatch::TOKEN_ZERO_RECENTLY_CLOSED);
        CHECK(slow.match(resp, t0 + std::chrono::milliseconds(12600), out) == bp::eMatch::MATCHED &&
              out.request_id == 2);
        // a late duplicate does not match a third request of the same BSS soon afterwards
        bp::sPending w3 = pending(s0, b0, 17, 116, 3, t0 + std::chrono::milliseconds(3200));
        w3.bss_width_mhz = 80;
        r.add(w3);
        CHECK(r.match(resp, t0 + std::chrono::milliseconds(3400), out) ==
              bp::eMatch::TOKEN_ZERO_RECENTLY_CLOSED);
    }

    // ---- client capabilities that hostapd reports in "STA <mac>" ----
    {
        // synthetic reply of a 2x2 HE client in the 5 GHz band (no association frame needed)
        const std::string reply =
            "02:11:5b:60:84:6f\nflags=[AUTH][ASSOC][AUTHORIZED][WMM][HT][VHT][HE]\naid=1\n"
            "capability=0x1511\nconnected_time=40\n"
            "he_capab=0100000000000400000000000000000000faff" "faff\n"
            "vht_caps_info=0x0f8259b2\nvht_capab=b259820ffaff0000faff0000\n"
            "ht_caps_info=0x00ef\next_capab=0400480000000040\n";
        bwl::nl80211::sHostapdStaReply sta;
        CHECK(bwl::nl80211::parse_hostapd_sta_reply(reply, sta));
        CHECK(sta.ht_caps_info == 0xef && sta.vht_caps_info == 0x0f8259b2LL);
        CHECK(sta.vht_capab.size() == 12 && sta.he_capab.size() == 21);
        const auto c = bwl::nl80211::derive_capabilities(sta);
        CHECK(c.ht && c.vht && c.he);
        CHECK(c.ht_bw == 2 && c.ht_sm_power_save == 3 && c.ht_low_bw_short_gi == 1 &&
              c.ht_high_bw_short_gi == 1);
        CHECK(c.vht_bw == 3 && c.vht_low_bw_short_gi == 1 && c.vht_high_bw_short_gi == 0);
        CHECK(c.vht_su_beamformer == 1 && c.vht_mu_beamformer == 0);
        CHECK(c.vht_ss == 2 && c.vht_mcs == 9);
        CHECK(c.he_bw == 3 && c.he_ss == 2 && c.he_mcs == 11);

        // an HT-only client: bandwidth and guard interval are known, streams are NOT invented
        bwl::nl80211::sHostapdStaReply ht;
        CHECK(bwl::nl80211::parse_hostapd_sta_reply(
            "02:11:5b:60:84:70\nflags=[AUTH][ASSOC][HT]\ncapability=0x0431\nht_caps_info=0x016e\n",
            ht));
        const auto h = bwl::nl80211::derive_capabilities(ht);
        CHECK(h.ht && !h.vht && !h.he && h.ht_bw == 2 && h.vht_ss == 0 && h.he_ss == 0);
        // nothing reported: nothing derived (unknown is not "not supported")
        bwl::nl80211::sHostapdStaReply none;
        CHECK(bwl::nl80211::parse_hostapd_sta_reply("02:11:5b:60:84:71\nflags=[AUTH][ASSOC]\n",
                                                    none));
        const auto n = bwl::nl80211::derive_capabilities(none);
        CHECK(!n.ht && !n.vht && !n.he && n.vht_bw == 0 && n.he_bw == 0 && n.ht_bw == 0);
        // truncated or malformed capability fields are ignored
        bwl::nl80211::sHostapdStaReply bad;
        CHECK(bwl::nl80211::parse_hostapd_sta_reply(
            "02:11:5b:60:84:72\nvht_capab=b25982\nhe_capab=0102\nht_caps_info=zz\n", bad));
        const auto b = bwl::nl80211::derive_capabilities(bad);
        CHECK(!b.ht && !b.vht && !b.he);
        // 160 MHz and the reserved width value of VHT
        bwl::nl80211::sHostapdStaReply w160;
        CHECK(bwl::nl80211::parse_hostapd_sta_reply(
            "02:11:5b:60:84:73\nvht_caps_info=0x00000004\n", w160));
        CHECK(bwl::nl80211::derive_capabilities(w160).vht_bw == 5);
        bwl::nl80211::sHostapdStaReply rsv;
        CHECK(bwl::nl80211::parse_hostapd_sta_reply(
            "02:11:5b:60:84:74\nvht_caps_info=0x0000000c\n", rsv));
        CHECK(bwl::nl80211::derive_capabilities(rsv).vht_bw == 0);
        // 1 stream, MCS 0-8 only
        bwl::nl80211::sHostapdStaReply one;
        CHECK(bwl::nl80211::parse_hostapd_sta_reply(
            "02:11:5b:60:84:75\nvht_capab=00000000fdff0000fdff0000\n", one));
        const auto o = bwl::nl80211::derive_capabilities(one);
        CHECK(o.vht_ss == 1 && o.vht_mcs == 8);
    }

    // ---- request: operating class, little-endian fields, hostapd command body ----
    {
        const uint8_t bssid[6] = {0xd4, 0x1a, 0xd1, 0x14, 0x59, 0x4a};
        const uint8_t oc       = beacon_request_op_class(116, 128); // the 80 MHz class of the BSS
        CHECK(oc == 121);
        CHECK(build_beacon_request_body(oc, 116, 100, 120, 1, bssid, 1) ==
              "79746400780001d41ad114594a020101");
    }

    // ---- the final decision: request -> report -> measurement -> steering ----
    namespace meas = prplmesh::controller::measurement;
    {
        sReport hw;
        CHECK(parse_report("807a692947d800000000330000c61fd41ad114594a0000000000", hw));
        const bool current_uplink_trusted = meas::is_trusted_rssi(-54, 1000); // passive/active
        // the RCPI the client measured is a downlink value: valid RCPI, but never a valid RSSI
        CHECK(meas::is_valid_rcpi(hw.rcpi) && !meas::is_valid_rssi_dbm(hw.rcpi));
        const bool beacon_ok = meas::is_trusted_rcpi(hw.rcpi, 2000);
        CHECK(beacon_ok);
        // no uplink value for the target, but a fresh beacon measurement: steering is allowed
        CHECK(meas::automatic_steering_allowed(false, current_uplink_trusted,
                                               meas::target_measurement_trusted(false, beacon_ok),
                                               true, 0));
        // failed/refused beacon request leaves no measurement: not steered
        CHECK(!meas::automatic_steering_allowed(false, current_uplink_trusted,
                                                meas::target_measurement_trusted(false, false),
                                                true, 0));
        // stale beacon measurement, unavailable RCPI: not trusted
        CHECK(!meas::is_trusted_rcpi(hw.rcpi, meas::kMaxMeasurementAgeMs + 1));
        CHECK(!meas::is_trusted_rcpi(255, 10));
        // without a trusted current measurement even a good target does not steer
        CHECK(!meas::automatic_steering_allowed(false, false,
                                                meas::target_measurement_trusted(false, beacon_ok),
                                                true, 0));
        // an uplink RSSI of the target also counts, on its own validity
        CHECK(meas::automatic_steering_allowed(false, true,
                                               meas::target_measurement_trusted(true, false), true,
                                               0));
    }

    // ---- controller: answers without a measurement are not usable and not repeated ----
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
